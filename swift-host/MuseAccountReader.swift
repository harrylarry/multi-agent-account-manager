import CryptoKit
import CoreFoundation
import Foundation
import Network

struct MuseAccountReader {
    private struct Lease {
        let id: String
        let name: String
        let endpoint: String
    }

    private struct ControlError: Error {
        var status: Int?
        var invalidVmType = false
        var signedOut: Bool { status == 401 || status == 403 }
    }

    private static let origin = "https://muse.ai"
    private static let browser = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/"
    private let session: URLSession
    private let cookie: String
    private let timeout: TimeInterval

    init(cookies: [[String]], proxy: AccountProxyConfig?, uuid: String, timeout: TimeInterval) throws {
        let header = cookies.filter { $0.count == 2 }.map { $0[0] + "=" + $0[1] }.joined(separator: "; ")
        guard !header.isEmpty, header.utf8.allSatisfy({ (32...126).contains($0) }) else {
            throw SessionError(message: "该账号没有可用的 Muse 登录态。")
        }
        self.cookie = header
        self.timeout = timeout
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = min(15, timeout)
        config.timeoutIntervalForResource = timeout
        if let proxy {
            guard let route = AccountProxyApplier.buildConfiguration(cfg: proxy, uuid: uuid).0 else {
                throw SessionError(message: "账号代理配置或凭据不可用，已停止 Muse 查询。")
            }
            config.proxyConfigurations = [route]
        } else { config.connectionProxyDictionary = [:] }
        session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }

    func query(path: String, cancellation: QueryCancellation) async throws -> Data {
        try await perform(cancellation: cancellation) { gateway in
            try await gateway.request(path)
        }
    }

    func unreadCount(cancellation: QueryCancellation) async throws -> NSNumber {
        do {
            let data = try await query(path: "/chat/unread-count", cancellation: cancellation)
            return try Self.parseUnreadCount(data)
        } catch let error as URLError where error.code == .timedOut {
            throw SessionError(message: "未读查询超时。")
        } catch let error as SessionError {
            throw error
        } catch {
            try Task.checkCancellation()
            throw SessionError(message: "Muse 未读查询连接失败。")
        }
    }

    static func parseUnreadCount(_ data: Data) throws -> NSNumber {
        guard let response = try? JSONSerialization.jsonObject(with: data),
              let count = HarkAccountReader.unreadCount(response) else {
            throw SessionError(message: "服务未返回可核验的计数。")
        }
        return count
    }

    func diagnostic(cancellation: QueryCancellation, probe: DiagnosticProbe? = nil) async throws -> [String: Any] {
        try await perform(cancellation: cancellation, probe: probe) { gateway in
            let start = ProcessInfo.processInfo.systemUptime
            let headers = [("Content-Type", "application/json"), ("x-request-id", UUID().uuidString.lowercased()),
                           ("x-app-id", "hatch-web"), ("Accept-Language", "en-US")]
            let response: (status: Int, body: Data) = try await DiagnosticProbe.step(
                probe, .gatewayPing, validates: { (200..<300).contains($0.status) }) {
                try await gateway.requestRaw("/api/ping", verb: "POST", headers: headers,
                    body: Data(#"{"presence":"visible"}"#.utf8))
            }
            return ["status": response.status, "milliseconds": Int((ProcessInfo.processInfo.systemUptime - start) * 1_000),
                    "noise": true]
        }
    }

    struct SentMessage {
        let conversation: String
        let id: String
        var liveFingerprintText: String? = nil
    }

    func sendConversation(_ text: String, cancellation: QueryCancellation, captureFingerprint: Bool = false,
                          beforeAllocation: @escaping @MainActor () throws -> Void,
                          beforeWrite: @escaping @MainActor (String) throws -> Void) async throws -> SentMessage? {
        try await perform(cancellation: cancellation) { gateway in
            let target = try await allocateConversation(gateway, beforeAllocation: beforeAllocation)
            let params: [String: Any] = ["items": [["type": "text", "text": text]], "node_id": "", "session_id": target,
                "capabilities": ["hotel_results", "chat_cancel", "delta_stream", "custom_reactions", "custom_reactions_facebook_thumbs_up_v1"]]
            let encoded = try JSONSerialization.data(withJSONObject: params)
            try Task.checkCancellation()
            try await beforeWrite(target)
            try Task.checkCancellation()
            guard !cancellation.isCancelled else { throw CancellationError() }
            return try await gateway.sendChat(encoded, headers: Self.headers(json: true), conversation: target,
                                              captureFingerprint: captureFingerprint)
        }
    }

    private func allocateConversation(_ gateway: Gateway,
                                      beforeAllocation: @MainActor () throws -> Void) async throws -> String {
        let before = try await gateway.requestRaw("/api/session/list", headers: Self.headers(json: false))
        let existing = try Self.conversationIDs(before.status, before.body)
        let data = Data(#"{"method":"/api/session/start","params":{"origin":"fresh","lifecycle":"persistent"}}"#.utf8)
        try await beforeAllocation()
        try Task.checkCancellation()
        let (status, response) = try await gateway.requestRaw("/session/start", verb: "POST", headers: Self.headers(json: true), body: data)
        let raw = try Self.successfulObject(status, response)
        let payload = (raw["result"] ?? raw["data"]) as? [String: Any] ?? raw
        let fields = ["session_id", "sessionId", "thread_id", "threadId", "id"]
        let nested = (payload["session"] ?? payload["thread"]) as? [String: Any] ?? [:]
        guard let id = (Self.field(nested, fields) ?? Self.field(payload, fields)).flatMap(UUID.init(uuidString:)), !existing.contains(id) else {
            throw SessionError(message: "Muse 未确认新建的是独立会话")
        }
        let after = try await gateway.requestRaw("/api/session/list", headers: Self.headers(json: false))
        guard try Self.conversationIDs(after.status, after.body).contains(id) else {
            throw SessionError(message: "Muse 会话列表没有确认新会话，尚未发送")
        }
        return id.uuidString.lowercased()
    }

    private static func headers(json: Bool) -> [(String, String)] {
        let fields = [("x-request-id", UUID().uuidString.lowercased()), ("x-app-id", "hatch-web"),
                      ("Accept-Language", "en-US")]
        return json ? [("Content-Type", "application/json")] + fields : fields
    }

    func fingerprintReply(_ message: SentMessage, cancellation: QueryCancellation) async throws -> String? {
        guard UUID(uuidString: message.conversation) != nil else { return nil }
        return try await perform(cancellation: cancellation) { gateway in
            let path = "/chat/history?limit=30&transcript_mode=messages&session_id=" + message.conversation
            while !Task.isCancelled && !cancellation.isCancelled {
                let data = try await gateway.request(path)
                if let text = Self.fingerprintText(data, message: message) { return text }
                try await Task.sleep(for: .seconds(2))
            }
            return nil
        }
    }

    static func fingerprintText(_ data: Data, message: SentMessage) -> String? {
        guard let object = try? successfulObject(200, data) else { return nil }
        let body = object["result"] as? [String: Any] ?? object
        let scopes = [object["session_id"], body["session_id"]].compactMap { $0 }
        guard object["has_more"] as? Bool != true, body["has_more"] as? Bool != true,
              scopes.allSatisfy({ ($0 as? String) == message.conversation }),
              let rows = body["chat_events"] as? [[String: Any]] else { return nil }
        var requestSequence: UInt64?
        var completion: (id: String, text: String)?
        for row in rows.sorted(by: { (uint($0["seq"]) ?? 0) < (uint($1["seq"]) ?? 0) }) {
            guard let event = row["event_name"] as? String,
                  ["message.user", "message.assistant"].contains(event) else { continue }
            let fields = row["payload"] as? [String: Any] ?? [:]
            let rowScopes = scopes + [row["session_id"], fields["session_id"]].compactMap { $0 }
            guard !rowScopes.isEmpty, rowScopes.allSatisfy({ ($0 as? String) == message.conversation }),
                  let sequence = uint(row["seq"]), sequence > 0 else { return nil }
            if event == "message.user" {
                guard row["message_id"] as? String == message.id,
                      requestSequence == nil || requestSequence == sequence else { return nil }
                requestSequence = sequence
                continue
            }
            guard row["visibility"] as? String == "public" else { continue }
            let terminal = ["complete", "completed", "done", "finished"]
            let statuses = [row["status"], fields["status"]].compactMap { $0 }
            guard let requestSequence, sequence > requestSequence, !statuses.isEmpty,
                  statuses.allSatisfy({ terminal.contains($0 as? String ?? "") }) else { return nil }
            let parents = [row["reply_to_message_id"], fields["reply_to_message_id"]].compactMap { $0 }
            guard parents.allSatisfy({ ($0 as? String) == message.id }) else { return nil }
            guard let id = row["message_id"] as? String, !id.isEmpty, id != message.id,
                  let text = MuseFingerprintLiveReply.completeText(fields), !text.isEmpty,
                  text.utf8.count <= 64 * 1024 else { return nil }
            if let completion, completion.id != id || completion.text != text { return nil }
            completion = (id, text)
        }
        return completion?.text
    }

    func reconcile(conversation: String, digest: String, cancellation: QueryCancellation) async throws -> Bool {
        guard let id = UUID(uuidString: conversation) else { return false }
        let data = try await query(path: "/chat/history?limit=30&transcript_mode=messages&session_id=" +
            id.uuidString.lowercased(), cancellation: cancellation)
        return Self.matchesFirstMessage(data, conversation: id, digest: digest)
    }

    static func matchesFirstMessage(_ data: Data, conversation: UUID, digest: String) -> Bool {
        guard let row = try? successfulObject(200, data) else { return false }
        let payload = row["result"] as? [String: Any] ?? row
        guard row["has_more"] as? Bool != true, payload["has_more"] as? Bool != true,
              let events = (payload["chat_events"] ?? payload["messages"]) as? [[String: Any]] else { return false }
        let scope = payload["session_id"] as? String
        if let scope, UUID(uuidString: scope) != conversation { return false }
        var matched: String?
        for event in events {
            let body = event["payload"] as? [String: Any] ?? event
            guard event["event_name"] as? String == "message.user" || body["role"] as? String == "user" else { continue }
            guard let owner = (body["session_id"] as? String) ?? scope, UUID(uuidString: owner) == conversation,
                  let id = (event["message_id"] as? String) ?? (body["id"] as? String), !id.isEmpty,
                  matched == nil || matched == id else { return false }
            var text = body["text"] as? String ?? body["content"] as? String
            if text == nil, let parts = body["content"] as? [[String: Any]], !parts.isEmpty {
                let pieces = parts.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                if parts.count == pieces.count { text = pieces.joined() }
            }
            guard let text, ManagerSendLedger.digest(text) == digest else { return false }
            matched = id
        }
        return matched != nil
    }

    private static func successfulObject(_ status: Int, _ data: Data) throws -> [String: Any] {
        guard (200..<300).contains(status), let row = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              row["ok"] as? Bool != false, row["success"] as? Bool != false,
              row["error"] == nil || row["error"] is NSNull else {
            throw SessionError(message: "Muse 会话回执无法核验")
        }
        return row
    }

    private static func conversationIDs(_ status: Int, _ data: Data) throws -> Set<UUID> {
        guard (200..<300).contains(status) else { throw SessionError(message: "Muse 会话列表无法读取") }
        let json = try JSONSerialization.jsonObject(with: data)
        let rows: [[String: Any]]?
        if let array = json as? [[String: Any]] { rows = array } else {
            let object = try successfulObject(status, data)
            let root = object["result"] ?? object["data"] ?? object
            rows = root as? [[String: Any]] ?? ["sessions", "items", "results"].compactMap {
                (root as? [String: Any])?[$0] as? [[String: Any]]
            }.first
        }
        guard let rows else { throw SessionError(message: "Muse 会话列表无法核验") }
        var ids = Set<UUID>()
        for row in rows {
            guard let id = field(row, ["session_id", "sessionId", "thread_id", "threadId", "id"]) else {
                throw SessionError(message: "Muse 会话列表包含无标识条目")
            }
            if let uuid = UUID(uuidString: id) { ids.insert(uuid) }
        }
        return ids
    }

    func quota(cancellation: QueryCancellation) async throws -> [String: Any] {
        do {
            return try await bounded(cancellation: cancellation) {
                try await MuseQuota(session: session, cookie: cookie).result()
            }
        } catch let error as URLError where error.code == .timedOut {
            return ["ok": false, "quota": NSNull(), "diag": [String](), "error": "额度查询超时。"]
        }
    }

    func approvals(cancellation: QueryCancellation) async throws -> [String: Any] {
        do {
            return try await perform(cancellation: cancellation) { gateway in
                let headers = [("x-request-id", UUID().uuidString.lowercased()), ("x-app-id", "hatch-web"), ("Accept-Language", "en-US")]
                let response: (status: Int, body: Data)
                do { response = try await gateway.requestRaw("/approvals", service: 1, headers: headers) }
                catch {
                    try Task.checkCancellation()
                    return Self.approvalFailure("request", error: "审批读取未完成。")
                }
                guard (200..<300).contains(response.status) else {
                    return Self.approvalFailure("http", status: response.status, error: "egress.approvals HTTP \(response.status)")
                }
                guard let raw = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any] else {
                    return Self.approvalFailure("parse", status: response.status, error: "审批响应不是 JSON。")
                }
                guard let items = MuseApprovals.pending(raw) else {
                    return Self.approvalFailure("schema", status: response.status, error: "无法确认审批列表格式。")
                }
                let exported = try JSONSerialization.jsonObject(with: JSONEncoder().encode(items))
                let now = Int64(Date.now.timeIntervalSince1970 * 1_000)
                let active = items.filter { $0.status == "pending" && ($0.expiresAtMs == 0 || $0.expiresAtMs > now) }.count
                return ["count": active, "result": ["ok": true, "phase": "ready", "status": response.status,
                    "count": items.count, "items": exported, "error": NSNull()]]
            }
        } catch {
            try Task.checkCancellation()
            guard !cancellation.isCancelled else { throw error }
            return Self.approvalFailure("connect", error: "无法连接审批服务。")
        }
    }

    func watch(seconds: Int, cancellation: QueryCancellation) async throws -> (String?, [String]) {
        do {
            return try await perform(cancellation: cancellation) { gateway in
                let (monitor, reachedWindow) = await observeWatch(gateway, seconds: seconds)
                try Task.checkCancellation()
                return await monitor.result(reachedWindow: reachedWindow)
            }
        } catch {
            try Task.checkCancellation()
            guard !cancellation.isCancelled else { throw error }
            return (nil, [])
        }
    }

    private func observeWatch(_ gateway: Gateway, seconds: Int, stopOnCompletion: Bool = false,
                              probe: DiagnosticProbe? = nil) async -> (WatchStream, Bool) {
        let monitor = WatchStream(probe: probe)
        let reachedWindow = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                try? await gateway.subscribe(monitor, stopOnCompletion: stopOnCompletion)
                return false
            }
            group.addTask {
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return false }
                return true
            }
            let elapsed = await group.next() ?? false
            group.cancelAll()
            if elapsed || !stopOnCompletion { gateway.close() }
            return elapsed
        }
        return (monitor, reachedWindow)
    }

    private actor WatchStream {
        private var tracker = MuseWatchTracker()
        private var status = 0
        private let probe: DiagnosticProbe?
        init(probe: DiagnosticProbe? = nil) { self.probe = probe }
        @discardableResult func observe(_ data: Data) -> Bool {
            tracker.observe(data)
            return !tracker.completed.isEmpty
        }
        func response(_ status: Int) {
            if self.status == 0 && (200..<300).contains(status) { probe?.record(.museListening, .succeeded) }
            self.status = status
        }
        func evidence() -> (accepted: Bool, completions: Set<String>) {
            ((200..<300).contains(status), tracker.completed)
        }
        func result(reachedWindow: Bool) -> (String?, [String]) {
            guard (200..<300).contains(status) else { return (nil, []) }
            return (reachedWindow ? tracker.activity : nil, tracker.completed.sorted())
        }
    }

    static func approvalFailure(_ phase: String, status: Int? = nil, error: String) -> [String: Any] {
        ["count": NSNull(), "result": ["ok": false, "phase": phase, "status": status as Any? ?? NSNull(),
            "count": 0, "items": [[String: Any]](), "error": error]]
    }

    func decide(_ request: MuseApprovals.Decision, cancellation: QueryCancellation,
                record: @escaping @MainActor (Bool) throws -> Void) async throws {
        try request.validate()
        let reservation = ApprovalProgress()
        let checkDeadline = ContinuousClock.now + .seconds(max(0, timeout - 20))
        do {
            try await perform(cancellation: cancellation) { gateway in
                let path = "/approvals/" + request.approvalId
                let (status, body) = try await gateway.requestRaw(path, service: 1, headers: [("x-app-id", "hatch-web")])
                let payload = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
                guard (200..<300).contains(status),
                      request.stillMatches(payload, now: Int64(Date.now.timeIntervalSince1970 * 1_000)) else {
                    throw SessionError(message: "审批状态、会话、期限或授权范围已变化，请刷新核对")
                }
                let bytes = try JSONSerialization.data(withJSONObject: request.payload)
                try Task.checkCancellation()
                guard !cancellation.isCancelled, Int64(Date.now.timeIntervalSince1970 * 1_000) < request.expiresAtMs else {
                    throw SessionError(message: "审批已停止或过期，尚未提交")
                }
                try await MainActor.run {
                    try Task.checkCancellation()
                    guard ContinuousClock.now < checkDeadline else {
                        throw SessionError(message: "审批复查超时，尚未提交")
                    }
                    guard !cancellation.isCancelled, Int64(Date.now.timeIntervalSince1970 * 1_000) < request.expiresAtMs else {
                        throw SessionError(message: "审批已停止或过期，尚未提交")
                    }
                    try record(false)
                    reservation.markReserved()
                }
                try Task.checkCancellation()
                guard !cancellation.isCancelled else { throw SessionError(message: "审批结果未知，请打开会话核对") }
                let (ack, response) = try await gateway.requestRaw(path + "/decide", verb: "POST", service: 1,
                    headers: [("Content-Type", "application/json"), ("x-app-id", "hatch-web")], body: bytes)
                guard (200..<300).contains(ack), let raw = try JSONSerialization.jsonObject(with: response) as? [String: Any],
                      request.acknowledges(raw) else {
                    throw SessionError(message: "审批结果未知，请打开会话核对")
                }
                try await record(true)
            }
        } catch {
            if reservation.reserved { throw SessionError(message: "审批结果未知，请打开会话核对") }
            if (error as? URLError)?.code == .timedOut {
                throw SessionError(message: "审批复查超时，尚未提交")
            }
            throw error
        }
    }

    private final class ApprovalProgress {
        private let lock = NSLock()
        private var value = false
        var reserved: Bool { lock.withLock { value } }
        func markReserved() { lock.withLock { value = true } }
    }

    func foregroundHistory(thread: UUID?, primary: Bool, parkedAt: UInt64, cancellation: QueryCancellation) async throws -> [String: Any] {
        do {
            return try await perform(cancellation: cancellation) { gateway in
                try await readForegroundHistory(gateway, thread: thread, primary: primary, parkedAt: parkedAt)
            }
        } catch let error as URLError where error.code == .timedOut {
            return ["state": "timeout"]
        } catch {
            try Task.checkCancellation()
            guard !cancellation.isCancelled else { throw error }
            return ["state": "network_or_protocol"]
        }
    }

    private func readForegroundHistory(_ gateway: Gateway, thread: UUID?, primary: Bool, parkedAt: UInt64,
                                       collectCompletions: Bool = false) async throws -> [String: Any] {
        let hasTarget = thread != nil || primary
        var state = hasTarget ? "history_unavailable" : "no_thread"
        if hasTarget {
            var path = "/chat/history?limit=30&transcript_mode=messages"
            if let thread { path += "&session_id=\(thread.uuidString.lowercased())" }
            if let data = try? await gateway.request(path),
               let history = Self.historyEvidence(data, thread: thread, after: parkedAt) {
                let completed = history.latest
                if collectCompletions {
                    return ["state": completed == nil ? "history_no_completion" : "history_completed",
                            "completionIDs": history.completed]
                }
                if let completed { return ["completed": completed, "state": "history_completed"] }
                state = "history_no_completion"
            }
        }
        try Task.checkCancellation()
        do {
            let payload = try await gateway.request("/api/session/list?include_peer_sidechats=true")
            let rows = try Self.sessions(payload, includeUnread: true)
            var counts: [String: UInt64] = [:]
            for row in rows {
                if let id = row["id"] as? String, let unread = row["unreadCount"] as? UInt64 {
                    counts[id] = unread
                }
            }
            var report: [String: Any] = ["state": state]
            if !counts.isEmpty { report["counts"] = counts }
            return report
        } catch {
            try Task.checkCancellation()
            guard hasTarget else { throw error }
            return ["state": state]
        }
    }

    func syncAcceptance(thread: UUID?, parkedAt: UInt64, cancellation: QueryCancellation,
                        probe: DiagnosticProbe?) async throws -> [String: Any] {
        try await perform(cancellation: cancellation, probe: probe) { gateway in
            let history = try await DiagnosticProbe.step(probe, .museHistory, validates: {
                Self.historyObserved($0)
            }) {
                try await readForegroundHistory(gateway, thread: thread, primary: thread == nil, parkedAt: parkedAt,
                                                collectCompletions: true)
            }
            let unread = try await DiagnosticProbe.step(probe, .museUnreadRead) {
                let response = try await gateway.request("/chat/unread-count")
                return try Self.parseUnreadCount(response)
            }
            probe?.record(.museSubscription, .started)
            let (monitor, _) = await observeWatch(gateway, seconds: 60, stopOnCompletion: true, probe: probe)
            try Task.checkCancellation()
            let evidence = await monitor.evidence()
            probe?.record(.museSubscription, evidence.accepted ? .succeeded : .failed,
                          code: evidence.accepted ? nil : .observationRejected)
            let live = !evidence.completions.isEmpty
            probe?.record(.museLiveEvent, live ? .succeeded : .observed)
            var observedHistory = history
            if live {
                observedHistory = try await DiagnosticProbe.step(probe, .museHistory, validates: { Self.historyObserved($0) }) {
                    try await readForegroundHistory(gateway, thread: thread, primary: thread == nil, parkedAt: parkedAt,
                                                    collectCompletions: true)
                }
            }
            let recovered = Self.newHistoryCompletions(before: history["completionIDs"] as? Set<String>,
                                                       after: observedHistory["completionIDs"] as? Set<String>)
            let matched = recovered.map { !$0.isDisjoint(with: evidence.completions) } == true
            if Self.historyObserved(observedHistory) {
                probe?.record(.museHistoryCompletion, recovered?.isEmpty == false ? .succeeded : .observed)
                if live { probe?.record(.museHistorySameCompletion, matched ? .succeeded : .observed) }
            }
            return ["historyObserved": Self.historyObserved(observedHistory), "unread": unread,
                    "subscriptionAccepted": evidence.accepted, "liveObserved": live, "historyMatchedLive": matched]
        }
    }

    static func historyObserved(_ result: [String: Any]) -> Bool {
        let state = result["state"] as? String
        return state == "history_completed" || state == "history_no_completion"
    }

    private func perform<T>(cancellation: QueryCancellation, probe: DiagnosticProbe? = nil,
                            operation: @escaping (Gateway) async throws -> T) async throws -> T {
        try await bounded(cancellation: cancellation) {
            let connection = try await connect(probe: probe)
            defer { connection.close() }
            return try await operation(connection)
        }
    }

    private func bounded<T>(cancellation: QueryCancellation, operation: @escaping () async throws -> T) async throws -> T {
        defer { session.invalidateAndCancel() }
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout))
                session.invalidateAndCancel()
                throw URLError(.timedOut)
            }
            group.addTask {
                while !cancellation.isCancelled { try await Task.sleep(for: .milliseconds(100)) }
                session.invalidateAndCancel()
                throw SessionError(message: "账号设置已变化，Muse 查询已停止。")
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw CancellationError() }
            try Task.checkCancellation()
            return result
        }
    }

    static func sessions(_ data: Data, includeUnread: Bool = false) throws -> [[String: Any]] {
        let payload = try JSONSerialization.jsonObject(with: data)
        let envelope = payload as? [String: Any] ?? [:]
        guard envelope["ok"] as? Bool != false, envelope["success"] as? Bool != false,
              envelope["error"] == nil || envelope["error"] is NSNull else {
            throw SessionError(message: "服务未返回会话列表")
        }
        let root = envelope["result"] ?? payload
        guard let rows = root as? [[String: Any]] ?? ["sessions", "items", "results"].compactMap({
            (root as? [String: Any])?[$0] as? [[String: Any]]
        }).first else { throw SessionError(message: "无法识别会话列表格式") }
        var seen = Set<UUID>()
        var result: [(row: [String: Any], archived: Bool, pinned: Bool, timestamp: UInt64, index: Int)] = []
        for (index, row) in rows.enumerated() {
            guard let uuid = field(row, ["id", "session_id", "sessionId"]).flatMap(UUID.init(uuidString:)) else {
                throw SessionError(message: "列表含有无法核对的会话标识")
            }
            guard seen.insert(uuid).inserted else { continue }
            let title = safeText(field(row, ["title", "name", "display_title", "displayTitle"]) ?? "无标题会话")
            let raw = ["updated_at_ms", "updatedAtMs", "updated_at", "updatedAt"].compactMap { key -> UInt64? in
                guard let number = row[key] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
                return UInt64(number.stringValue)
            }.first ?? 0
            let millis = raw < 1_000_000_000_000 ? raw * 1_000 : raw
            let timestamp = millis < 253_402_300_800_000 ? millis : 0
            let pinned = ["pinned", "is_pinned", "isPinned"].contains { isTrue(row[$0]) } ||
                field(row, ["pin_state", "pinState"])?.lowercased() == "pinned"
            let archived = ["archived", "is_archived", "isArchived"].contains { isTrue(row[$0]) } ||
                field(row, ["status", "state"])?.lowercased() == "archived"
            var entry: [String: Any] = ["id": uuid.uuidString.lowercased(), "title": title, "pinned": pinned, "archived": archived,
                                        "updatedAtMs": timestamp == 0 ? NSNull() as Any : timestamp]
            if includeUnread { entry["unreadCount"] = Self.uint(row["unread_count"]) }
            result.append((entry, archived, pinned, timestamp, index))
        }
        return result.sorted {
            if $0.archived != $1.archived { return !$0.archived }
            if $0.pinned != $1.pinned { return $0.pinned }
            return $0.timestamp == $1.timestamp ? $0.index < $1.index : $0.timestamp > $1.timestamp
        }.map { $0.row }
    }

    static func artifacts(_ data: Data, thread: UUID) throws -> [String: Any] {
        let payload = try JSONSerialization.jsonObject(with: data)
        let envelope = payload as? [String: Any] ?? [:]
        guard envelope["ok"] as? Bool != false, envelope["error"] == nil || envelope["error"] is NSNull else {
            throw SessionError(message: "服务未返回产物列表")
        }
        let root = envelope["result"] ?? payload
        guard let rows = root as? [[String: Any]] ?? ["artifacts", "items", "files", "results"].compactMap({
            (root as? [String: Any])?[$0] as? [[String: Any]]
        }).first else { throw SessionError(message: "无法核验产物列表结构") }
        var output: [String] = []
        var seen = Set<String>()
        var unscoped = 0
        for row in rows {
            let rawScopes = ["session_id", "thread_id"].compactMap { row[$0] as? String }
            let scopes = rawScopes.compactMap(UUID.init(uuidString:))
            guard !scopes.isEmpty, scopes.count == rawScopes.count else { unscoped += 1; continue }
            guard scopes.allSatisfy({ $0 == thread }) else { continue }
            guard let id = field(row, ["artifact_id", "id", "file_id"]) else { unscoped += 1; continue }
            guard seen.insert(id).inserted else { continue }
            guard let label = field(row, ["name", "title", "filename", "display_name"]),
                  !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { unscoped += 1; continue }
            let location = label.split(maxSplits: 1, omittingEmptySubsequences: false) { $0 == "?" || $0 == "#" }.first ?? ""
            let base = location.split(separator: "/", omittingEmptySubsequences: false).last ?? ""
            let name = safeText(base.trimmingCharacters(in: .whitespacesAndNewlines))
            if !name.isEmpty { output.append(name) }
            if output.count == 100 { break }
        }
        return ["names": output, "unscoped": unscoped]
    }

    private static func field(_ row: [String: Any], _ keys: [String]) -> String? {
        keys.lazy.compactMap { row[$0] as? String }.first { !$0.isEmpty }
    }

    static func newHistoryCompletions(before: Set<String>?, after: Set<String>?) -> Set<String>? {
        guard let before, let after else { return nil }
        return after.subtracting(before)
    }

    static func historyEvidence(_ data: Data, thread: UUID?, after parkedAt: UInt64) -> (latest: String?, completed: Set<String>)? {
        guard let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              raw["ok"] as? Bool != false, raw["error"] == nil || raw["error"] is NSNull,
              let payload = (raw["result"] ?? raw) as? [String: Any],
              let events = payload["chat_events"] as? [[String: Any]] else { return nil }
        let envelope = (payload["session_id"] as? String).flatMap(UUID.init(uuidString:))
        if let thread, let envelope, thread != envelope { return nil }
        var expected = thread ?? envelope
        var user: String?
        var completion: String?
        var completed = Set<String>()
        for row in events.sorted(by: { (Self.uint($0["seq"]) ?? 0) < (Self.uint($1["seq"]) ?? 0) }) {
            guard let kind = row["event_name"] as? String, ["message.user", "message.assistant"].contains(kind) else { continue }
            let body = row["payload"] as? [String: Any] ?? [:]
            guard let observed = (body["session_id"] as? String).flatMap(UUID.init(uuidString:)) ?? envelope,
                  expected == nil || expected == observed, let id = row["message_id"] as? String,
                  !id.isEmpty, id.utf8.count <= 128 else { return nil }
            expected = observed
            if kind == "message.user" {
                user = id
                completion = nil
                continue
            }
            guard let user, user != id, row["visibility"] as? String == "public" else { continue }
            let parent = field(row, ["reply_to_message_id"]) ?? field(body, ["reply_to_message_id"])
            if let parent, parent != user { continue }
            let status = (body["status"] as? String) ?? (row["status"] as? String) ?? ""
            if ["completed", "complete", "done", "finished"].contains(status),
               let time = uint(row["occurred_at_ms"]), time >= parkedAt {
                completion = id
                completed.insert(id)
            }
        }
        return (completion, completed)
    }

    private static func uint(_ value: Any?) -> UInt64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return UInt64(number.stringValue)
    }

    private static func safeText(_ input: String) -> String {
        let scalars = input.unicodeScalars.filter { $0.properties.generalCategory != .control }
        return String(String.UnicodeScalarView(scalars.prefix(160)))
    }

    private static func isTrue(_ raw: Any?) -> Bool {
        guard let value = raw as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return false }
        return value.boolValue
    }

    private func connect(probe: DiagnosticProbe? = nil) async throws -> Gateway {
        let socket: URLSessionWebSocketTask
        do {
            let lease = try await DiagnosticProbe.step(probe, .vmLease) {
                try await assignVM(singleAttempt: probe?.context != nil)
            }
            let (token, auth) = try await DiagnosticProbe.step(probe, .gatewayToken) {
                let token = try await control("/api/hatch/token", body: ["vmAddress": lease.endpoint, "vmName": lease.name])
                guard let auth = token["token"] as? String, !auth.isEmpty else { throw ControlError() }
                return (token, auth)
            }
            var notary = token["notary_token"] as? String
            if notary?.isEmpty != false, let result = try? await control("/api/hatch/noise-notary-token", body: ["vmName": lease.name]) {
                notary = (result["notaryToken"] as? String ?? result["notary_token"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            var components = URLComponents()
            components.scheme = "wss"
            components.host = "hatch.metaaivm.com"
            components.path = "/v1/noise"
            var params = [("vm_id", lease.id), ("auth_token", auth)]
            if let notary, !notary.isEmpty, !notary.hasPrefix("delegation.") { params.append(("notary_token", notary)) }
            params += [("app_id", "hatch-web"), ("request_id", UUID().uuidString.lowercased())]
            components.percentEncodedQuery = try params.map { name, value in
                let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
                guard let escaped = value.addingPercentEncoding(withAllowedCharacters: allowed) else { throw ControlError() }
                return name + "=" + escaped
            }.joined(separator: "&")
            guard let url = components.url else { throw ControlError() }
            var request = URLRequest(url: url, timeoutInterval: 10)
            request.setValue(Self.origin, forHTTPHeaderField: "Origin")
            request.setValue(Self.browser + "156.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
            socket = session.webSocketTask(with: request)
            socket.maximumMessageSize = 65_535
            socket.resume()
        } catch let error as ControlError where error.signedOut {
            throw SessionError(message: "Muse 登录已失效。")
        } catch {
            try Task.checkCancellation()
            throw SessionError(message: "无法连接 Muse 会话网关。")
        }
        do {
            let transport = try await DiagnosticProbe.step(probe, .noiseHandshake) { try await establishNoise(socket, probe: probe) }
            return Gateway(socket: socket, transport: transport)
        } catch {
            socket.cancel(with: .goingAway, reason: nil)
            try Task.checkCancellation()
            throw error
        }
    }

    private final class Gateway {
        private let socket: URLSessionWebSocketTask
        private var transport: MuseTransport

        init(socket: URLSessionWebSocketTask, transport: MuseTransport) {
            self.socket = socket
            self.transport = transport
        }

        func close() { socket.cancel(with: .goingAway, reason: nil) }

        func sendChat(_ data: Data, headers: [(String, String)], conversation: String,
                      captureFingerprint: Bool) async throws -> SentMessage? {
            let (stream, packets) = try transport.request(path: "/chat/stream", verb: "POST", headers: headers, body: data)
            for packet in packets {
                try Task.checkCancellation()
                try await socket.send(.data(packet))
            }
            var line = Data()
            var status: Int?
            var total = 0
            var acknowledgement: String?
            var terminalLines: [Data] = []
            var completeCapture = captureFingerprint
            var settle: Task<Void, Never>?
            defer { settle?.cancel() }
            func receipt(_ line: Data, _ status: Int?) -> String?? {
                guard let raw = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                      raw["type"] as? String != "event" else { return nil }
                if let status, (300..<600).contains(status) { return .some(nil) }
                if raw["type"] as? String == "error" { return .some(nil) }
                if let error = raw["error"], !(error is NSNull), (error as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) != "",
                   (error as? [String: Any])?.isEmpty != true, (error as? [Any])?.isEmpty != true { return .some(nil) }
                if let code = raw["code"] as? String,
                   !["", "0", "200", "ok"].contains(code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) { return .some(nil) }
                if let code = raw["code"] as? NSNumber, CFGetTypeID(code) != CFBooleanGetTypeID(),
                   !["0", "200"].contains(code.stringValue) { return .some(nil) }
                if let status = raw["status"] as? String, ["error", "failed", "failure", "denied", "rejected", "cancelled", "canceled"].contains(status.lowercased()) { return .some(nil) }
                if let status = raw["status"] as? NSNumber, CFGetTypeID(status) != CFBooleanGetTypeID(),
                   !(200..<300).contains(status.intValue) { return .some(nil) }
                let row = raw["result"] as? [String: Any] ?? raw
                guard let id = Self.nonempty(row["message_id"]) ?? Self.nonempty(row["user_message_id"]) else { return nil }
                return .some(Self.nonempty(row["session_id"]) == conversation ? id : nil)
            }
            func result(streamEnded: Bool = false) -> SentMessage? {
                guard let id = acknowledgement else { return nil }
                let text = streamEnded && completeCapture
                    ? MuseFingerprintLiveReply.text(from: terminalLines, conversation: conversation, requestID: id) : nil
                return SentMessage(conversation: conversation, id: id, liveFingerprintText: text)
            }
            func stopAfterLine(_ data: Data) -> Bool {
                if let outcome = receipt(data, status) {
                    guard let id = outcome, acknowledgement == nil || acknowledgement == id else {
                        acknowledgement = nil
                        return true
                    }
                    acknowledgement = id
                    guard completeCapture else { return true }
                    if settle == nil {
                        settle = Task { [socket] in
                            do { try await Task.sleep(for: .seconds(8)) } catch { return }
                            guard !Task.isCancelled else { return }
                            socket.cancel(with: .goingAway, reason: nil)
                        }
                    }
                } else if completeCapture && MuseFingerprintLiveReply.isTerminal(data) {
                    guard terminalLines.count < 16 else {
                        completeCapture = false
                        terminalLines.removeAll()
                        return acknowledgement != nil
                    }
                    terminalLines.append(data)
                }
                return false
            }
            do {
                while !Task.isCancelled {
                    guard case .data(let message) = try await socket.receive(),
                          let reply = try transport.response(message), reply.stream == stream else { continue }
                    if let value = reply.status {
                        status = value
                        if (300..<600).contains(value) { return nil }
                    }
                    total += reply.body.count
                    guard total <= 2 * 1024 * 1024 else { return result() }
                    for byte in reply.body {
                        if byte == 10 {
                            if stopAfterLine(line) { return result() }
                            line.removeAll(keepingCapacity: true)
                        } else if line.count < 256 * 1024 { line.append(byte) }
                        else { return result() }
                    }
                    if reply.end {
                        if !line.isEmpty, stopAfterLine(line) { return result() }
                        return result(streamEnded: true)
                    }
                }
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                if let acknowledged = result() { return acknowledged }
                throw error
            }
        }

        private static func nonempty(_ value: Any?) -> String? {
            guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return text
        }

        func subscribe(_ monitor: WatchStream, stopOnCompletion: Bool = false) async throws {
            let body = try JSONSerialization.data(withJSONObject: ["capabilities": ["hotel_results", "chat_cancel",
                "delta_stream", "custom_reactions", "custom_reactions_facebook_thumbs_up_v1"]])
            let headers = [("Content-Type", "application/json"), ("x-request-id", UUID().uuidString.lowercased()),
                           ("x-app-id", "hatch-web"), ("Accept-Language", "en-US")]
            let (stream, packets) = try transport.request(path: "/chat/subscribe", verb: "POST", headers: headers, body: body)
            for packet in packets { try await socket.send(.data(packet)) }
            var line = Data()
            var total = 0
            while !Task.isCancelled {
                guard case .data(let message) = try await socket.receive(),
                      let reply = try transport.response(message), reply.stream == stream else { continue }
                if let status = reply.status {
                    await monitor.response(status)
                    guard (200..<300).contains(status) else { return }
                }
                total += reply.body.count
                guard total <= 4 * 1024 * 1024 else { return }
                for byte in reply.body {
                    if byte == 10 {
                        if !line.isEmpty {
                            let completed = await monitor.observe(line)
                            if completed && stopOnCompletion { return }
                        }
                        line.removeAll(keepingCapacity: true)
                    } else if line.count < 1_048_576 {
                        line.append(byte)
                    } else { return }
                }
                if reply.end {
                    if !line.isEmpty { await monitor.observe(line) }
                    return
                }
            }
        }

        func request(_ path: String) async throws -> Data {
            let (status, body) = try await requestRaw(path)
            guard (200..<300).contains(status) else { throw SessionError(message: "Muse 请求失败（HTTP \(status)）") }
            return body
        }

        func requestRaw(_ path: String, verb: String = "GET", service: UInt64 = 0,
                        headers: [(String, String)] = [], body data: Data = Data()) async throws -> (status: Int, body: Data) {
            do {
                let (stream, packets) = try transport.request(path: path, verb: verb, service: service, headers: headers, body: data)
                for packet in packets { try await socket.send(.data(packet)) }
                var status = 0
                var body = Data()
                while !Task.isCancelled {
                    guard case .data(let message) = try await socket.receive(),
                          let reply = try transport.response(message), reply.stream == stream else { continue }
                    if let value = reply.status { status = value }
                    guard body.count + reply.body.count <= 2 * 1024 * 1024 else {
                        throw SessionError(message: "Muse 响应过大。")
                    }
                    body.append(reply.body)
                    if reply.end {
                        return (status, body)
                    }
                }
                throw CancellationError()
            } catch let error as SessionError { throw error }
            catch {
                try Task.checkCancellation()
                throw SessionError(message: "Muse 查询未完成。")
            }
        }
    }

    private func establishNoise(_ socket: URLSessionWebSocketTask, probe: DiagnosticProbe?) async throws -> MuseTransport {
        var noise = MuseNoiseInitiator()
        let nonce = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let first = try MuseWire.encode([.init(number: 1, value: .bytes(nonce))])
        try await DiagnosticProbe.step(probe, .noiseClientHello) {
            try await socket.send(.data(noise.message1(first)))
        }
        let attestation = try await DiagnosticProbe.step(probe, .noiseServerHello) {
            guard case .data(let frame) = try await socket.receive() else { throw MuseNoiseError.truncated }
            return try noise.readMessage2(frame)
        }
        if let fields = try? MuseWire.decode(attestation), fields.bytes(1) != nil,
           let mode = fields.integer(2), [1, 2].contains(mode), fields.bytes(3)?.count == 32 {
            throw SessionError(message: "Muse 账号需要 CVM 网关凭据。")
        }
        return try await DiagnosticProbe.step(probe, .noiseClientFinish) {
            try await socket.send(.data(noise.message3(Data())))
            let keys = try noise.split()
            return MuseTransport(send: keys.send, receive: keys.receive)
        }
    }

    private func assignVM(singleAttempt: Bool = false) async throws -> Lease {
        try Task.checkCancellation()
        if !singleAttempt {
            _ = try? await control("/api/hatch/vm/wake", body: ["vm_id": NSNull(), "retry_count": 0])
        }
        var last = ControlError()
        let types = singleAttempt ? ["standard"] : ["standard", "hatch_vm"]
        for type in types {
            try Task.checkCancellation()
            do {
                let value = try await control("/api/hatch/lease-vm", body: ["vmType": type])
                guard value["status"] as? String == "assigned", let endpoint = value["gatewayUrl"] as? String,
                      !endpoint.isEmpty else { last = ControlError(); continue }
                let name = value["vmName"] as? String ?? ""
                let address = URLComponents(string: endpoint)
                let derived = address?.scheme == "wss" ? Self.vmName(address?.host) : nil
                let id = [value["vmId"] as? String, derived, name].compactMap { $0 }.first { !$0.isEmpty } ?? ""
                guard !id.isEmpty else { last = ControlError(); continue }
                return Lease(id: id, name: name.isEmpty ? id : name, endpoint: endpoint)
            } catch let error as ControlError {
                if error.signedOut { throw error }
                last = error
            }
        }
        guard !singleAttempt, last.invalidVmType else { throw last }
        let current = try await control("/api/session?vm_state=live", body: nil)
        guard let id = current["vm_id"] as? String, !id.isEmpty, id.utf8.count <= 128,
              let endpoint = current["endpoint_url"] as? String, let address = URLComponents(string: endpoint),
              ["wss", "https"].contains(address.scheme ?? ""), address.user == nil, address.password == nil,
              address.query == nil, address.fragment == nil, address.port == nil || address.port == 443,
              Self.vmName(address.host, min: 1, max: 128) != nil,
              id.utf8.allSatisfy({ Self.isLabel($0) || $0 == 95 }) else { throw ControlError() }
        if (current["vm_state"] as? String)?.lowercased() != "running" {
            _ = try? await control("/api/hatch/vm/wake", body: ["vm_id": id, "retry_count": 1])
        }
        return Lease(id: id, name: id, endpoint: endpoint)
    }

    private static func vmName(_ host: String?, min: Int = 8, max: Int = 64) -> String? {
        let suffix = ".metaaivm.com"
        guard let host = host?.lowercased(), host.hasSuffix(suffix) else { return nil }
        let name = host.dropLast(suffix.count)
        guard (min...max).contains(name.utf8.count), name.utf8.allSatisfy(isLabel) else { return nil }
        return String(name)
    }

    private static func isLabel(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 45
    }

    private func control(_ path: String, body: [String: Any]?) async throws -> [String: Any] {
        guard let url = URL(string: Self.origin + path) else { throw ControlError() }
        var request = URLRequest(url: url)
        if let body {
            request.httpMethod = "POST"
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let fields = ["Content-Type": "application/json", "Accept": "application/json",
                      "Accept-Language": "en-US,en;q=0.9,zh-CN;q=0.8", "Cookie": cookie,
                      "Origin": Self.origin, "Referer": Self.origin + "/",
                      "User-Agent": Self.browser + "136.0.0.0 Safari/537.36",
                      "Sec-Ch-Ua": "\"Chromium\";v=\"136\", \"Google Chrome\";v=\"136\", \"Not.A/Brand\";v=\"99\"",
                      "Sec-Ch-Ua-Mobile": "?0", "Sec-Ch-Ua-Platform": "\"macOS\"",
                      "Sec-Fetch-Site": "same-origin", "Sec-Fetch-Mode": "cors", "Sec-Fetch-Dest": "empty"]
        for (name, value) in fields { request.setValue(value, forHTTPHeaderField: name) }
        let attempts = body == nil ? 1 : 3
        for attempt in 0..<attempts {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(300 * attempt)) }
            do {
                let (bytes, response) = try await session.bytes(for: request)
                guard let status = (response as? HTTPURLResponse)?.statusCode else { throw ControlError() }
                if status == 401 || status == 403 { throw ControlError(status: status) }
                if [429, 502, 503, 504].contains(status), attempt + 1 < attempts { continue }
                var buffer = Data()
                for try await byte in bytes {
                    guard buffer.count < 2 * 1024 * 1024 else { throw ControlError(status: status) }
                    buffer.append(byte)
                }
                let values = (try? JSONSerialization.jsonObject(with: buffer)) as? [String: Any] ?? [:]
                guard (200..<300).contains(status) else {
                    throw ControlError(status: status, invalidVmType: status == 400 && (values["error"] as? String) == "Invalid vmType")
                }
                return values
            } catch let error as ControlError { throw error }
            catch {
                try Task.checkCancellation()
                if attempt + 1 == attempts { throw ControlError() }
            }
        }
        throw ControlError()
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
