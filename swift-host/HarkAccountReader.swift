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

    func response(kind: String, thread: String?, cancellation: QueryCancellation) async throws -> [String: Any] {
        defer { session.invalidateAndCancel() }
        return try await withThrowingTaskGroup(of: [String: Any].self) { group in
            group.addTask { try await read(kind: kind, thread: thread) }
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

    private func read(kind: String, thread: String?) async throws -> [String: Any] {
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
            let main = try await isMain(thread)
            if kind == "verifyHarkThread" { return ["main": main] }
            let manager = UUID().uuidString.lowercased()
            let query = [("conversationId", thread), ("manager", manager), ("v", "2"), ("mode", "in_tab"),
                         ("dial", "initial"), ("first", "1")].map { URLQueryItem(name: $0.0, value: $0.1) }
            let payload = try await read("/sync/poll", items: query)
            return ["names": try Self.artifactNames(payload, thread: thread), "unscoped": 0]
        default: throw SessionError(message: "会话读取操作无效。")
        }
    }

    private func isMain(_ thread: String) async throws -> Bool {
        let raw = try await read("/conversations/main", items: [URLQueryItem(name: "timezone", value: timezone)])
        let row = raw as? [String: Any] ?? [:]
        guard let main = Self.projectID(row) ?? (row["main"] as? [String: Any])?["id"] as? String else {
            throw SessionError(message: "Hark 主会话不可核验")
        }
        if main == thread { return true }
        let projects = try Self.projects(await read("/conversations"))
        guard projects.contains(where: { Self.projectID($0) == thread }) else {
            throw SessionError(message: "该会话不在所选账号的项目列表中")
        }
        return false
    }

    static func artifactNames(_ payload: Any, thread: String) throws -> [String] {
        guard let frames = (payload as? [String: Any])?["frames"] as? [Any] else {
            throw SessionError(message: "Hark 项目未返回可核验的会话记录")
        }
        var sawSnapshot = false
        var known = Set<String>()
        var order: [String] = []
        var artifacts: [String: [String]] = [:]
        func observe(_ id: String, _ fields: [String: Any], patch: Bool) {
            let author = fields["role"] as? String ?? fields["author"] as? String
            guard !id.isEmpty, id.utf8.count <= 256,
                  author.map({ ["assistant", "bot", "hark"].contains($0) }) ?? (patch && known.contains(id)),
                  !["conversationId", "conversation_id"].contains(where: {
                      (fields[$0] as? String).map { $0 != thread } == true
                  }) else { return }
            known.insert(id)
            var names = artifacts[id] ?? []
            for key in ["artifacts", "attachments", "files", "images", "videos"] {
                for item in fields[key] as? [Any] ?? [] where names.count < 32 {
                    let row = item as? [String: Any] ?? [:]
                    let source = ["name", "filename", "path", "filePath"].compactMap { row[$0] as? String }.first ?? item as? String
                    guard let source else { continue }
                    let path = source.split(maxSplits: 1, omittingEmptySubsequences: false) { $0 == "?" || $0 == "#" }.first ?? ""
                    let base = path.split(omittingEmptySubsequences: false) { $0 == "/" || $0 == "\\" }.last ?? ""
                    let name = base.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars
                        .filter { $0.properties.generalCategory != .control }.prefix(160).map(String.init).joined()
                    if !name.isEmpty, !names.contains(name) { names.append(name) }
                }
            }
            if artifacts[id] == nil, !names.isEmpty {
                if order.count >= 64 { artifacts.removeValue(forKey: order.removeFirst()) }
                order.append(id)
            }
            if !names.isEmpty { artifacts[id] = names }
        }
        for case let raw as String in frames {
            guard let frame = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] else {
                throw SessionError(message: "Hark 项目会话记录不完整")
            }
            let data = frame["data"] as? [String: Any]
            if ["conversationId", "conversation_id"].contains(where: { key in
                ((frame[key] as? String) ?? data?[key] as? String).map { $0 != thread } == true
            }) { throw SessionError(message: "Hark 项目会话记录不完整") }
            switch frame["type"] as? String {
            case "snapshot":
                guard let data else { throw SessionError(message: "Hark 项目会话记录不完整") }
                sawSnapshot = true
                if let entries = data["messages"] as? [String: [String: Any]] {
                    for id in entries.keys.sorted() { observe(id, entries[id] ?? [:], patch: false) }
                } else {
                    let rows = (data["messages"] ?? data["items"]) as? [[String: Any]] ?? []
                    for row in rows {
                        if let id = row["id"] as? String ?? row["messageId"] as? String { observe(id, row, patch: false) }
                    }
                }
            case "patches":
                guard let patches = frame["data"] as? [[String: Any]] else {
                    throw SessionError(message: "Hark 项目会话记录不完整")
                }
                for patch in patches {
                    guard let id = patch["id"] as? String ?? patch["messageId"] as? String else { continue }
                    switch patch["op"] as? String {
                    case "entry_add", "message_add":
                        if (patch["entry"] as? String ?? "message") == "message" {
                            observe(id, patch["value"] as? [String: Any] ?? [:], patch: false)
                        }
                    case "message_update":
                        observe(id, patch["fields"] as? [String: Any] ?? [:], patch: true)
                    case "entry_remove", "message_remove", "message_delete":
                        known.remove(id)
                        artifacts.removeValue(forKey: id)
                        order.removeAll { $0 == id }
                    default: break
                    }
                }
            default: break
            }
        }
        guard sawSnapshot else { throw SessionError(message: "Hark 项目会话记录不完整") }
        var seen = Set<String>()
        return Array(order.reversed().flatMap { artifacts[$0] ?? [] }.filter { seen.insert($0).inserted }.prefix(100))
    }

    private func read(_ path: String, items: [URLQueryItem] = []) async throws -> Any {
        guard var components = URLComponents(string: origin + "/api" + path) else {
            throw SessionError(message: "Hark 端点无效")
        }
        if !items.isEmpty { components.queryItems = items }
        guard let url = components.url else { throw SessionError(message: "Hark 端点无效") }
        var request = URLRequest(url: url)
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.setValue(origin + "/", forHTTPHeaderField: "Referer")
        request.setValue(timezone, forHTTPHeaderField: "X-Hark-Timezone")
        do {
            let (body, response) = try await session.bytes(for: request)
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
            return json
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
