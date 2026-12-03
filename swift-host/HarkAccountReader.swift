import Foundation
import CoreFoundation
import Network

struct HarkAccountReader {
    private let origin = "https://app.hark.com"
    private let timezone: String
    private let cookie: String
    private let session: URLSession
    private let timeout: TimeInterval

    init(timezone: String, cookies: [[String]], proxy: AccountProxyConfig?, uuid: String, timeout: TimeInterval) throws {
        guard !timezone.isEmpty, timezone.utf8.count <= 96, timezone.utf8.allSatisfy({
            Self.isIdentifierByte($0) || [47, 43].contains($0)
        }) else { throw SessionError(message: "时区格式无效。") }
        let header = cookies.compactMap { entry -> String? in
            guard entry.count == 2 else { return nil }
            return entry[0] + "=" + entry[1]
        }.joined(separator: "; ")
        guard !header.isEmpty, header.utf8.allSatisfy({ (32...126).contains($0) }) else {
            throw SessionError(message: "Hark 登录态格式无效。")
        }
        self.timezone = timezone
        self.timeout = timeout
        cookie = header
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = min(18, timeout)
        configuration.timeoutIntervalForResource = timeout
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.waitsForConnectivity = false
        if let proxy {
            let (route, _) = AccountProxyApplier.buildConfiguration(cfg: proxy, uuid: uuid)
            guard let route else {
                throw SessionError(message: "账号代理配置或凭据不可用，已停止会话读取。")
            }
            configuration.proxyConfigurations = [route]
        } else {
            configuration.connectionProxyDictionary = [:]
        }
        session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
    }

    func response(kind: String, thread: String?, tier: String? = nil, cancellation: QueryCancellation,
                  probe: DiagnosticProbe? = nil) async throws -> [String: Any] {
        defer { session.invalidateAndCancel() }
        return try await withThrowingTaskGroup(of: [String: Any].self) { group in
            group.addTask { try await read(kind: kind, thread: thread, tier: tier, probe: probe) }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout))
                throw SessionError(message: "会话读取超时。")
            }
            group.addTask {
                while !cancellation.isCancelled { try await Task.sleep(for: .milliseconds(150)) }
                throw SessionError(message: "会话读取已停止。")
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw SessionError(message: "会话读取已停止。") }
            return result
        }
    }

    private func read(kind: String, thread: String?, tier: String?, probe: DiagnosticProbe?) async throws -> [String: Any] {
        switch kind {
        case "list":
            let rows = try Self.projects(await read("/conversations"))
            let items = try rows.map { row -> [String: Any] in
                guard let id = Self.projectID(row) else {
                    throw SessionError(message: "Hark 会话列表含无法核验的标识")
                }
                let source = row["conversation"] as? [String: Any] ?? row
                let title = source["title"] as? String ?? ""
                let updated = (source["updatedAtMs"] ?? source["updated_at_ms"]) as? NSNumber
                let milliseconds = updated?.int64Value ?? -1
                return ["id": id, "title": title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "未命名会话" :
                    title.unicodeScalars.prefix(500).map(String.init).joined(),
                    "updatedAtMs": (0...8_640_000_000_000_000).contains(milliseconds) ? milliseconds as Any : NSNull(),
                    "pinned": source["pinned"] as? Bool == true, "archived": source["archived"] as? Bool == true]
            }
            return ["items": items]
        case "unreadCount":
            guard let count = Self.unreadCount(try await read("/conversations/unread-count")) else {
                throw SessionError(message: "服务未返回可核验的计数")
            }
            return ["count": count]
        case "verifyHarkThread", "harkArtifacts":
            guard let thread, Self.validID(thread) else { throw SessionError(message: "Hark 项目标识无效") }
            let main = try await mainID()
            if main != thread {
                let projects = try Self.projects(await read("/conversations"))
                guard projects.contains(where: { Self.projectID($0) == thread }) else {
                    throw SessionError(message: "该会话不在所选账号的项目列表中")
                }
            }
            if kind == "verifyHarkThread" { return ["main": main == thread] }
            let frames = try await poll(thread).frames
            var tracker = HarkReplyTracker(conversation: thread)
            for frame in frames { tracker.apply(Data(frame.utf8), polling: true) }
            guard tracker.sawSnapshot, !tracker.rejectedFrame else {
                throw SessionError(message: "Hark 项目会话记录不完整")
            }
            return ["names": tracker.artifactNames, "unscoped": 0]
        case "harkRecovery":
            return try await observeReplies(tier: nil)
        case "harkDiagnostic":
            return try await observeReplies(tier: nil, diagnostic: true, probe: probe)
        case "harkLiveAcceptance":
            return try await observeReplies(tier: nil, diagnostic: true, probe: probe, verifyLive: true)
        case "harkOutageAcceptance":
            return try await observeReplies(tier: nil, diagnostic: true, probe: probe, verifyOutage: true)
        case "observeTasks":
            let tier = tier ?? "watch"
            guard ["idle", "watch", "live"].contains(tier) else { throw SessionError(message: "任务监听档位无效") }
            do { return try await observeReplies(tier: tier) }
            catch is CancellationError { throw CancellationError() }
            catch { return ["activity": NSNull(), "completed": [String](), "pending": NSNull(), "tier": tier] }
        default: throw SessionError(message: "会话读取操作无效。")
        }
    }

    private func mainID() async throws -> String {
        let raw = try await read("/conversations/main", items: [URLQueryItem(name: "timezone", value: timezone)])
        let row = raw as? [String: Any] ?? [:]
        guard let main = Self.projectID(row) ?? ((row["main"] as? [String: Any])?["id"] as? String),
              Self.validID(main) else {
            throw SessionError(message: "Hark 主会话不可核验")
        }
        return main
    }

    private func syncItems(_ thread: String) -> [URLQueryItem] {
        let manager = UUID().uuidString.lowercased()
        return [("conversationId", thread), ("manager", manager), ("v", "2"), ("mode", "in_tab"),
                ("dial", "initial")].map { URLQueryItem(name: $0.0, value: $0.1) }
    }

    private func poll(_ thread: String, recoverySession: URLSession? = nil) async throws -> (frames: [String], status: Int) {
        let items = syncItems(thread) + [URLQueryItem(name: "first", value: "1")]
        let (json, status) = try await readJSON("/sync/poll", items: items, recoverySession: recoverySession)
        guard let frames = (json as? [String: Any])?["frames"] as? [String] else {
            throw SessionError(message: "Hark poll 未返回 frames")
        }
        return (frames, status)
    }

    private func observeReplies(tier: String?, diagnostic: Bool = false, probe: DiagnosticProbe? = nil,
                                verifyLive: Bool = false, verifyOutage: Bool = false) async throws -> [String: Any] {
        let thread = try await DiagnosticProbe.step(probe, .harkMain) { try await mainID() }
        let interruption = verifyOutage ? NetworkInterruption(probe: probe) : nil
        defer { interruption?.stop() }
        let captured = ReplyStream(conversation: thread, collectsReplies: tier == nil && !diagnostic,
                                   probe: verifyLive || verifyOutage ? probe : nil, interruption: interruption)
        let stream = try await DiagnosticProbe.step(probe, .harkSSE, validates: { (value: (String, Int?)) in
            value.1.map { (200..<300).contains($0) } == true
        }) {
            let end = await observeStream(thread, collector: captured, seconds: verifyLive || verifyOutage ? 60 : 12)
            return (end, await captured.status)
        }
        let streamEnd = stream.0
        try Task.checkCancellation()
        if let interruption { try await interruption.waitUntilRestored(waitForDrop: streamEnd == "network_interruption") }
        var tracker = await captured.tracker
        let liveCompletions = Set(tracker.completed)
        var duplicates = Set<String>()
        var output: [String: Any] = ["streamEnd": streamEnd]
        if diagnostic {
            output["restStatus"] = 200
            output["sseStatus"] = await captured.status as Any? ?? NSNull()
            output["sseFrames"] = await captured.frames
        }
        // A satisfied device path does not prove that the old SSE connection or the service route is usable.
        // Copy this account's configuration, including its proxy policy, to avoid reusing the interrupted pool.
        let interrupted = interruption?.restored == true && streamEnd == "network_interruption"
        if verifyOutage {
            output["interrupted"] = interrupted
            probe?.record(.harkTransportInterrupted, interrupted ? .succeeded : .observed)
            guard interrupted else { return output }
        }
        let recoverySession: URLSession?
        if interrupted || (!verifyOutage && ["network_interruption", "transient_transport_failure"].contains(streamEnd)) {
            let configuration = session.configuration
            configuration.timeoutIntervalForRequest = 8
            configuration.timeoutIntervalForResource = 10
            recoverySession = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
        } else { recoverySession = nil }
        defer { recoverySession?.invalidateAndCancel() }
        do {
            guard streamEnd != "Hark SSE 登录已失效" else { throw SessionError(message: streamEnd) }
            let recoverablePoll = {
                if let recoverySession {
                    return try await HarkRecoveryRead.poll { try await poll(thread, recoverySession: recoverySession) }
                }
                return try await poll(thread)
            }
            let readPoll = {
                let pollResult = try await recoverablePoll()
                var pollTracker = HarkReplyTracker(conversation: thread)
                pollTracker.collectsReplies = false
                if probe != nil {
                    for frame in pollResult.frames { pollTracker.apply(Data(frame.utf8), polling: true) }
                }
                return (frames: pollResult.frames, status: pollResult.status,
                        snapshot: pollTracker.sawMessageSnapshot && !pollTracker.rejectedFrame,
                        completed: pollTracker.terminalCompletions)
            }
            let result = if let probe {
                try await probe.step(.harkPoll, validates: { $0.snapshot }, failureCode: { error in
                    guard HarkRecoveryRead.isTransient(error), (error as? URLError)?.code != .timedOut else { return nil }
                    return .transportUnavailable
                }, operation: readPoll)
            } else {
                try await readPoll()
            }
            output["pollStatus"] = result.status
            if diagnostic {
                output["pollFrames"] = result.frames.count
                if probe != nil { output["pollSnapshot"] = result.snapshot }
            }
            for frame in result.frames { tracker.apply(Data(frame.utf8), polling: true) }
            duplicates = liveCompletions.intersection(result.completed)
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            output["error"] = error.localizedDescription
        }
        try Task.checkCancellation()
        if verifyLive {
            let deduplicated = duplicates.allSatisfy { id in tracker.completed.filter { $0 == id }.count == 1 }
            let validFrames = !tracker.rejectedFrame
            probe?.record(.harkLiveEvent, validFrames ? (liveCompletions.isEmpty ? .observed : .succeeded) : .failed,
                          code: validFrames ? nil : .observationRejected)
            probe?.record(.harkDedup, validFrames && deduplicated ? (duplicates.isEmpty ? .observed : .succeeded) : .failed,
                          code: validFrames && deduplicated ? nil : .observationRejected)
            output["liveObserved"] = !liveCompletions.isEmpty
            output["overlapObserved"] = !duplicates.isEmpty
            output["mergedValid"] = validFrames && deduplicated
        }
        if verifyOutage {
            let initialOK = stream.1.map { (200..<300).contains($0) } == true
            if initialOK, let recoverySession {
                let reconnected = ReplyStream(conversation: thread, collectsReplies: false)
                probe?.record(.harkReconnect, .started)
                _ = await observeStream(thread, collector: reconnected, seconds: 6, using: recoverySession)
                if Task.isCancelled {
                    probe?.record(.harkReconnect, .cancelled)
                    throw CancellationError()
                }
                let state = await reconnected.tracker
                let status = await reconnected.status
                let badResponse = state.rejectedFrame || status.map { !(200..<300).contains($0) } == true
                let resumed = status != nil && state.sawMessageSnapshot && !badResponse
                probe?.record(.harkReconnect, badResponse ? .failed : (resumed ? .succeeded : .observed),
                              code: badResponse ? .observationRejected : nil)
                if resumed || badResponse { output["reconnected"] = resumed }
            }
        }
        if let tier {
            let activity = tracker.taskActivity(partial: output["error"] != nil)
            return ["activity": activity as Any? ?? NSNull(), "completed": tracker.completed,
                    "pending": NSNull(), "tier": tier]
        }
        if diagnostic {
            output["completed"] = tracker.completed.count
            output["activity"] = tracker.taskActivity(partial: output["error"] != nil) as Any? ?? NSNull()
            return output
        }
        output["replies"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(tracker.replies))
        return output
    }

    private final class NetworkInterruption: @unchecked Sendable {
        private let monitor = NWPathMonitor()
        private let lock = NSLock()
        private let probe: DiagnosticProbe?
        private var connected = false
        private var receivedResponse = false
        private var armed = false
        private var sawDrop = false
        private var sawRestoration = false

        init(probe: DiagnosticProbe?) {
            self.probe = probe
            monitor.pathUpdateHandler = { [weak self] path in self?.update(connected: path.status == .satisfied) }
            monitor.start(queue: DispatchQueue(label: "com.ldjx.hark.acceptance-network"))
        }

        func arm() {
            lock.withLock {
                receivedResponse = true
                armed = connected
            }
        }
        var restored: Bool { lock.withLock { sawRestoration } }
        func stop() { monitor.cancel() }

        private func update(connected: Bool) {
            lock.withLock {
                self.connected = connected
                if receivedResponse, connected, !sawDrop { armed = true }
                guard armed, !sawRestoration else { return }
                if !connected && !sawDrop {
                    sawDrop = true
                    probe?.record(.harkNetworkDown, .succeeded)
                } else if connected && sawDrop {
                    sawRestoration = true
                    probe?.record(.harkNetworkRestored, .succeeded)
                }
            }
        }

        func waitUntilRestored(waitForDrop: Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(25)
            while lock.withLock({ (sawDrop || waitForDrop) && !sawRestoration }) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    private func observeStream(_ thread: String, collector: ReplyStream, seconds: Int, using transport: URLSession? = nil) async -> String {
        await withTaskGroup(of: String.self) { group in
            group.addTask { await streamReplies(thread, collector: collector, using: transport ?? session) }
            group.addTask {
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return "cancelled" }
                return "observation_window"
            }
            defer { group.cancelAll() }
            return await group.next() ?? "cancelled"
        }
    }

    private actor ReplyStream {
        private(set) var tracker: HarkReplyTracker
        private(set) var status: Int?
        private(set) var frames = 0
        private let probe: DiagnosticProbe?
        private let interruption: NetworkInterruption?

        init(conversation: String, collectsReplies: Bool, requiresScopedCompletion: Bool = false,
             probe: DiagnosticProbe? = nil, interruption: NetworkInterruption? = nil) {
            var observed = HarkReplyTracker(conversation: conversation, requiresScopedCompletion: requiresScopedCompletion)
            observed.collectsReplies = collectsReplies
            tracker = observed
            self.probe = probe
            self.interruption = interruption
        }
        func response(_ status: Int) {
            self.status = status
            if (200..<300).contains(status) {
                interruption?.arm()
                probe?.record(.harkListening, .succeeded)
            }
        }
        func consume(_ frame: Data) {
            let hadCompletion = !tracker.completed.isEmpty
            tracker.apply(frame, polling: false)
            frames += 1
            if !hadCompletion && !tracker.completed.isEmpty {
                probe?.record(.harkCompletionSeen, .succeeded)
            }
        }
    }

    private func streamReplies(_ thread: String, collector: ReplyStream, using transport: URLSession) async -> String {
        do {
            let params = syncItems(thread) + [URLQueryItem(name: "ids", value: "1"), URLQueryItem(name: "beat", value: "5")]
            let (bytes, response) = try await transport.bytes(for: request("/sync/conversation", items: params, accept: "text/event-stream"))
            guard let status = (response as? HTTPURLResponse)?.statusCode else { return "Hark SSE 回执无效" }
            await collector.response(status)
            if status == 401 || status == 403 { return "Hark SSE 登录已失效" }
            guard (200..<300).contains(status) else { return "Hark SSE HTTP \(status)" }
            var frames = HarkSSEFrames()
            var observed = 0
            for try await byte in bytes {
                observed += 1
                guard observed <= 4 * 1024 * 1024 else { return "Hark SSE 响应超出诊断容量" }
                if let frame = try frames.consume(byte), !frame.isEmpty { await collector.consume(frame) }
            }
            return "closed"
        } catch is HarkSSEFrames.LimitExceeded {
            return "Hark SSE 响应超出诊断容量"
        } catch let error as URLError where [.networkConnectionLost, .notConnectedToInternet, .dataNotAllowed].contains(error.code) {
            return "network_interruption"
        } catch where HarkRecoveryRead.isTransient(error) {
            return "transient_transport_failure"
        } catch {
            return "Hark SSE 连接已停止"
        }
    }

    private func request(_ path: String, items: [URLQueryItem], accept: String) throws -> URLRequest {
        guard var components = URLComponents(string: origin + "/api" + path) else {
            throw SessionError(message: "Hark 端点无效")
        }
        if !items.isEmpty { components.queryItems = items }
        guard let url = components.url else { throw SessionError(message: "Hark 端点无效") }
        var request = URLRequest(url: url)
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.setValue(origin + "/", forHTTPHeaderField: "Referer")
        request.setValue(timezone, forHTTPHeaderField: "X-Hark-Timezone")
        return request
    }

    private func read(_ path: String, items: [URLQueryItem] = []) async throws -> Any {
        try await readJSON(path, items: items).value
    }

    func allocateConversation(beforeAllocation: @MainActor () throws -> Void) async throws -> String {
        let previous = try Self.projects(await read("/conversations"))
        let main = try await mainID()
        let title = "新对话 " + UUID().uuidString.prefix(8).lowercased()
        try await beforeAllocation()
        try Task.checkCancellation()
        let payload = try await readJSON("/conversations", items: [], body: ["title": title, "timezone": timezone, "autoTitle": false])
        guard let row = payload.value as? [String: Any], let id = Self.projectID(row), id != main,
              !previous.contains(where: { Self.projectID($0) == id }) else {
            throw SessionError(message: "Hark 未证实新建的是独立会话")
        }
        for _ in 0..<3 {
            let rows = try Self.projects(await read("/conversations"))
            if rows.contains(where: { Self.projectID($0) == id && $0["title"] as? String == title }) { return id }
            try await Task.sleep(for: .milliseconds(500))
        }
        throw SessionError(message: "无法在账号列表核验新建隔离会话，尚未发送")
    }

    static func responseID(_ sendID: String) -> String? {
        guard let id = UUID(uuidString: sendID) else { return nil }
        var bytes = id.uuid
        bytes.15 ^= 1
        return UUID(uuid: bytes).uuidString.lowercased()
    }

    func sendMessage(_ text: String, conversation: String, sendID: String) async throws -> Bool {
        guard Self.validID(conversation), let reply = Self.responseID(sendID) else { return false }
        let response = try await readJSON("/messages/send", items: [.init(name: "cid", value: conversation)],
            body: ["timezone": timezone, "conversationId": conversation, "message": text,
                   "idempotencyKey": sendID, "responseMessageId": reply])
        guard let row = response.value as? [String: Any] else { return false }
        return Self.matchesSendReceipt(row, conversation: conversation, sendID: sendID, responseID: reply)
    }

    static func matchesSendReceipt(_ row: [String: Any], conversation: String, sendID: String, responseID: String) -> Bool {
        guard row["ok"] as? Bool != false, row["success"] as? Bool != false,
              row["error"] == nil || row["error"] is NSNull else { return false }
        let scopes = [row["conversationId"], row["conversation_id"]].compactMap { $0 }
        let replies = [row["responseMessageId"], row["response_message_id"]].compactMap { $0 }
        let sends = [row["idempotencyKey"], row["idempotency_key"]].compactMap { $0 }
        guard scopes.allSatisfy({ ($0 as? String) == conversation }),
              replies.allSatisfy({ ($0 as? String) == responseID }),
              sends.allSatisfy({ ($0 as? String) == sendID }) else { return false }
        return !replies.isEmpty || !sends.isEmpty
    }

    func reconcile(conversation: String, sendID: String) async throws -> Bool {
        guard Self.validID(conversation), let id = Self.responseID(sendID) else { return false }
        return try await replyTracker(conversation, requiresScopedCompletion: true).sawOwnedReply(id)
    }

    func fingerprintReply(conversation: String, sendID: String, cancellation: QueryCancellation, seconds: Int = 90) async throws -> String? {
        guard Self.validID(conversation), let id = Self.responseID(sendID) else { return nil }
        return try await sendStage(seconds: seconds, cancellation: cancellation) {
            while !Task.isCancelled && !cancellation.isCancelled {
                if let observation = try? await self.replyTracker(conversation, requiresScopedCompletion: true) {
                    guard !observation.rejectedFrame else { return nil }
                    if let text = observation.completedText(id) { return text }
                }
                try await Task.sleep(for: .seconds(2))
            }
            return nil
        }
    }

    func fingerprintSample(conversation: String, sendID: String,
                           cancellation: QueryCancellation, seconds: Int = 90) async throws -> HarkReplyTracker.FingerprintSample? {
        guard Self.validID(conversation), let responseID = Self.responseID(sendID), !cancellation.isCancelled else { return nil }
        try Task.checkCancellation()
        let live = ReplyStream(conversation: conversation, collectsReplies: true, requiresScopedCompletion: true)
        async let window = observeStream(conversation, collector: live, seconds: 8)
        let polled = try await fingerprintReply(conversation: conversation, sendID: sendID,
                                                cancellation: cancellation, seconds: seconds)
        _ = await window
        try Task.checkCancellation()
        guard !cancellation.isCancelled else { throw CancellationError() }
        let tracker = await live.tracker
        return tracker.fingerprintSample(polled: polled, responseID: responseID)
    }

    private func replyTracker(_ conversation: String, requiresScopedCompletion: Bool = false) async throws -> HarkReplyTracker {
        let frames = try await poll(conversation).frames
        var tracker = HarkReplyTracker(conversation: conversation, requiresScopedCompletion: requiresScopedCompletion)
        for frame in frames { tracker.apply(Data(frame.utf8), polling: true) }
        return tracker
    }

    func close() { session.invalidateAndCancel() }

    func sendStage<T>(seconds: Int, cancellation: QueryCancellation, operation: @escaping () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw URLError(.timedOut)
            }
            group.addTask {
                while !cancellation.isCancelled { try await Task.sleep(for: .milliseconds(100)) }
                throw CancellationError()
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw CancellationError() }
            try Task.checkCancellation()
            return result
        }
    }

    private func readJSON(_ path: String, items: [URLQueryItem], body document: [String: Any]? = nil,
                          recoverySession: URLSession? = nil) async throws -> (value: Any, status: Int) {
        do {
            var request = try request(path, items: items, accept: "application/json")
            if let document {
                request.httpMethod = "POST"
                request.httpBody = try JSONSerialization.data(withJSONObject: document)
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            let (body, response) = try await (recoverySession ?? session).bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw SessionError(message: "Hark 回执无效") }
            guard (200..<300).contains(http.statusCode) else { throw SessionError(message: "Hark HTTP \(http.statusCode)") }
            var data = Data()
            for try await byte in body {
                guard data.count < 4 * 1024 * 1024 else { throw SessionError(message: "Hark 响应超出诊断容量") }
                data.append(byte)
            }
            guard let json = try? JSONSerialization.jsonObject(with: data) else {
                throw SessionError(message: "Hark JSON 响应无法解析")
            }
            return (json, http.statusCode)
        } catch let error as SessionError {
            throw error
        } catch {
            try Task.checkCancellation()
            if recoverySession != nil, HarkRecoveryRead.isTransient(error) { throw error }
            throw SessionError(message: "Hark 隔离会话：\((error as? URLError)?.code == .timedOut ? "timeout" : "request")")
        }
    }

    static func unreadCount(_ input: Any) -> NSNumber? {
        guard let row = input as? [String: Any], row["ok"] as? Bool != false,
              row["error"] == nil || row["error"] is NSNull else { return nil }
        let source = (row["result"] ?? row) as? [String: Any] ?? [:]
        for key in ["count", "unread_count", "unreadCount"] {
            if let value = source[key] as? NSNumber,
               CFGetTypeID(value) != CFBooleanGetTypeID(),
               let count = UInt64(value.stringValue) {
                return NSNumber(value: count)
            }
        }
        return nil
    }

    static func projects(_ input: Any) throws -> [[String: Any]] {
        guard let rows = input as? [[String: Any]] ?? (input as? [String: Any])?["conversations"] as? [[String: Any]] else {
            throw SessionError(message: "Hark 会话列表格式无法核验")
        }
        return rows
    }

    static func projectID(_ row: [String: Any]) -> String? {
        let id = row["conversationId"] as? String ?? row["conversation_id"] as? String ??
            (row["conversation"] as? [String: Any])?["id"] as? String ?? row["id"] as? String
        return id.flatMap { validID($0) ? $0 : nil }
    }

    static func validID(_ id: String) -> Bool {
        (1...128).contains(id.utf8.count) && id.utf8.allSatisfy(isIdentifierByte)
    }

    private static func isIdentifierByte(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 95 || byte == 45
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
