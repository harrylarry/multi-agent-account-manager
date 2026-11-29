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

    func response(kind: String, thread: String?, tier: String? = nil, cancellation: QueryCancellation) async throws -> [String: Any] {
        defer { session.invalidateAndCancel() }
        return try await withThrowingTaskGroup(of: [String: Any].self) { group in
            group.addTask { try await read(kind: kind, thread: thread, tier: tier) }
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

    private func read(kind: String, thread: String?, tier: String?) async throws -> [String: Any] {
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

    private func poll(_ thread: String) async throws -> (frames: [String], status: Int) {
        let items = syncItems(thread) + [URLQueryItem(name: "first", value: "1")]
        let (json, status) = try await readJSON("/sync/poll", items: items)
        guard let frames = (json as? [String: Any])?["frames"] as? [String] else {
            throw SessionError(message: "Hark poll 未返回 frames")
        }
        return (frames, status)
    }

    private func observeReplies(tier: String?) async throws -> [String: Any] {
        let thread = try await mainID()
        let captured = ReplyStream(conversation: thread, collectsReplies: tier == nil)
        let streamEnd = await withTaskGroup(of: String.self) { group in
            group.addTask { await streamReplies(thread, collector: captured) }
            group.addTask {
                do { try await Task.sleep(for: .seconds(12)) } catch { return "cancelled" }
                return "observation_window"
            }
            defer { group.cancelAll() }
            return await group.next() ?? "cancelled"
        }
        try Task.checkCancellation()
        var tracker = await captured.tracker
        var output: [String: Any] = ["streamEnd": streamEnd]
        do {
            guard streamEnd != "Hark SSE 登录已失效" else { throw SessionError(message: streamEnd) }
            let result = try await poll(thread)
            output["pollStatus"] = result.status
            for frame in result.frames { tracker.apply(Data(frame.utf8), polling: true) }
        } catch {
            output["error"] = error.localizedDescription
        }
        try Task.checkCancellation()
        if let tier {
            let activity = tracker.taskActivity(partial: output["error"] != nil)
            return ["activity": activity as Any? ?? NSNull(), "completed": tracker.completed,
                    "pending": NSNull(), "tier": tier]
        }
        output["replies"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(tracker.replies))
        return output
    }

    private actor ReplyStream {
        private(set) var tracker: HarkReplyTracker

        init(conversation: String, collectsReplies: Bool) {
            var observed = HarkReplyTracker(conversation: conversation)
            observed.collectsReplies = collectsReplies
            tracker = observed
        }
        func consume(_ frame: Data) { tracker.apply(frame, polling: false) }
    }

    private func streamReplies(_ thread: String, collector: ReplyStream) async -> String {
        do {
            let params = syncItems(thread) + [URLQueryItem(name: "ids", value: "1"), URLQueryItem(name: "beat", value: "5")]
            let (bytes, response) = try await session.bytes(for: request("/sync/conversation", items: params, accept: "text/event-stream"))
            guard let status = (response as? HTTPURLResponse)?.statusCode else { return "Hark SSE 回执无效" }
            if status == 401 || status == 403 { return "Hark SSE 登录已失效" }
            guard (200..<300).contains(status) else { return "Hark SSE HTTP \(status)" }
            var line = Data()
            var frame = Data()
            var skip = false
            var observed = 0
            for try await byte in bytes {
                observed += 1
                guard observed <= 4 * 1024 * 1024 else { return "Hark SSE 响应超出诊断容量" }
                if byte != 10 {
                    if line.count < 1_048_576 { line.append(byte) } else { skip = true }
                    continue
                }
                if line.last == 13 { line.removeLast() }
                if line.isEmpty {
                    if !skip && !frame.isEmpty { await collector.consume(frame) }
                    frame.removeAll(keepingCapacity: true)
                    skip = false
                } else if !skip && line.starts(with: Data("data:".utf8)) {
                    var value = line.dropFirst(5)
                    if value.first == 32 { value = value.dropFirst() }
                    if !frame.isEmpty { frame.append(10) }
                    if frame.count + value.count <= 1_048_576 { frame.append(contentsOf: value) } else { skip = true }
                }
                line.removeAll(keepingCapacity: true)
            }
            return "closed"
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

    private func readJSON(_ path: String, items: [URLQueryItem]) async throws -> (value: Any, status: Int) {
        do {
            let (body, response) = try await session.bytes(for: request(path, items: items, accept: "application/json"))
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

    private static func validID(_ id: String) -> Bool {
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
