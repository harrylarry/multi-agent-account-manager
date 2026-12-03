import Foundation
import Security
import UIKit

enum ManagerKeychain {
    static func get(_ account: String) throws -> String? {
        var request = query(account)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data, let value = String(data: data, encoding: .utf8) else {
            throw SessionError(message: "读取 Keychain 失败")
        }
        return value
    }

    static func set(_ account: String, _ value: String) throws {
        let selector = query(account)
        var item = selector
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let added = SecItemAdd(item as CFDictionary, nil)
        if added == errSecDuplicateItem {
            let data = [kSecValueData as String: Data(value.utf8)]
            guard SecItemUpdate(selector as CFDictionary, data as CFDictionary) == errSecSuccess else {
                throw SessionError(message: "写入 Keychain 失败")
            }
        } else if added != errSecSuccess {
            throw SessionError(message: "写入 Keychain 失败")
        }
    }

    static func delete(_ account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SessionError(message: "删除 Keychain 条目失败")
        }
    }

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: AccountProxyKeychain.service,
         kSecAttrAccount as String: account]
    }
}

struct ManagerProxyEndpoint {
    let address: String
    let username: String?
    let password: String?
    let normalized: String

    init(_ uri: String, requirePassword: Bool = true) throws {
        guard let address = ManagerBackup.safeEndpoint(uri), let input = URLComponents(string: uri),
              var canonical = URLComponents(string: address) else {
            throw SessionError(message: "代理地址无效")
        }
        let user = input.user
        let pass = input.password
        if let user {
            guard !user.isEmpty, user.utf8.count <= 255, user.utf8.allSatisfy({ $0 >= 32 && $0 != 127 }),
                  !requirePassword || (pass?.isEmpty == false) else {
                throw SessionError(message: "代理用户名或密码无效")
            }
        }
        if let pass {
            guard user != nil, !pass.isEmpty, pass.utf8.count <= 255, pass.utf8.allSatisfy({ $0 >= 32 && $0 != 127 }) else {
                throw SessionError(message: "代理用户名或密码无效")
            }
        }
        canonical.user = user
        canonical.password = pass
        guard let normalized = canonical.string else { throw SessionError(message: "代理地址无效") }
        self.address = address
        username = user
        password = pass
        self.normalized = normalized
    }
}

struct ManagerProxyPool: Codable {
    struct Entry: Codable {
        var id: String
        var uri: String
        var source: String?
    }

    struct Source: Codable {
        var id: String
        var url: String
        var refreshedAt: UInt64
        enum CodingKeys: String, CodingKey {
            case id, url
            case refreshedAt = "refreshed_at"
        }
    }

    struct Edit: Decodable {
        let endpoint: String
        let username: String
        let password: String
    }

    static let key = "proxy-pool-v1"
    private(set) var entries: [Entry] = []
    private(set) var sources: [Source] = []

    static func load() throws -> Self {
        guard let value = try ManagerKeychain.get(key) else { return Self() }
        guard let result = try? JSONDecoder().decode(Self.self, from: Data(value.utf8)) else {
            throw SessionError(message: "代理池数据无法读取")
        }
        return result
    }

    func save() throws {
        try ManagerKeychain.set(Self.key, String(decoding: JSONEncoder().encode(self), as: UTF8.self))
    }

    func backupProfiles(matching ids: Set<String>) throws -> [ManagerBackup.ProxyProfile] {
        try entries.filter { ids.contains($0.id) }.sorted { $0.id < $1.id }.map { entry in
            let route = try ManagerProxyEndpoint(entry.uri)
            return .init(entryId: entry.id, endpoint: route.address, requiresAuth: route.username != nil)
        }
    }

    func view(restored: [ManagerBackup.ProxyProfile]) throws -> [String: Any] {
        var rows = try entries.map { entry -> [String: Any] in
            let route = try ManagerProxyEndpoint(entry.uri)
            return ["id": entry.id, "endpoint": route.address, "requiresAuth": route.username != nil,
                    "missingCredentials": false, "sourceId": entry.source as Any? ?? NSNull()]
        }
        for item in restored {
            guard !rows.contains(where: { row in
                row["id"] as? String == item.id || (item.entryId == nil &&
                    row["endpoint"] as? String == item.endpoint && row["requiresAuth"] as? Bool == item.requiresAuth)
            }) else { continue }
            rows.append(["id": item.id, "endpoint": item.endpoint, "requiresAuth": item.requiresAuth,
                         "missingCredentials": item.requiresAuth, "sourceId": NSNull()])
        }
        let feeds: [[String: Any]] = sources.map { source in
            ["id": source.id, "host": URLComponents(string: source.url)?.host ?? "", "refreshedAt": source.refreshedAt]
        }
        return ["entries": rows, "sources": feeds]
    }

    func selected(_ id: String, restored: [ManagerBackup.ProxyProfile]) throws -> ManagerProxyEndpoint {
        if let entry = entries.first(where: { $0.id == id }) { return try ManagerProxyEndpoint(entry.uri) }
        guard let entry = restored.first(where: { $0.id == id }) else { throw SessionError(message: "代理条目不存在") }
        guard !entry.requiresAuth else { throw SessionError(message: "导入完整的代理认证信息后才能使用") }
        return try ManagerProxyEndpoint(entry.endpoint)
    }

    mutating func importEntries(_ raw: String) throws {
        try replaceEntries(source: nil, incoming: Self.parseLines(raw))
    }

    mutating func edit(_ id: String, input: String) throws {
        guard let edit = try? JSONDecoder().decode(Edit.self, from: Data(input.utf8)) else {
            throw SessionError(message: "代理编辑资料无效")
        }
        let candidates = try Self.parseLines(edit.endpoint)
        guard candidates.count == 1, let endpoint = candidates.first, !endpoint.contains("@") else {
            throw SessionError(message: "请输入一条代理地址，账号和密码请填写在认证栏")
        }
        guard let index = entries.firstIndex(where: { $0.id == id && $0.source == nil }) else {
            throw SessionError(message: "只能编辑手动添加的代理")
        }
        let previous = try ManagerProxyEndpoint(entries[index].uri)
        if edit.username.isEmpty && edit.password.isEmpty && endpoint == previous.address { return }
        guard !edit.username.isEmpty, !edit.password.isEmpty,
              var route = URLComponents(string: endpoint) else {
            throw SessionError(message: "代理用户名和密码需要同时提供")
        }
        route.user = edit.username
        route.password = edit.password
        guard let uri = route.string else { throw SessionError(message: "代理地址无效") }
        let checked = try ManagerProxyEndpoint(uri).normalized
        guard !entries.contains(where: { $0.id != id && $0.uri == checked }) else {
            throw SessionError(message: "代理池里已有相同配置")
        }
        entries[index].uri = checked
    }

    mutating func remove(_ id: String) {
        sources.removeAll { $0.id == id }
        entries.removeAll { $0.id == id || $0.source == id }
    }

    mutating func subscribe(_ address: String) async throws {
        guard let url = ManagerPlatform.httpsURL(address), url.fragment == nil else {
            throw SessionError(message: "订阅需要有效的 HTTPS 地址")
        }
        let canonical = url.absoluteString
        let previous = sources.firstIndex { $0.url == canonical }
        guard previous != nil || sources.count < 16 else { throw SessionError(message: "订阅数量已达上限") }
        let incoming = try await Self.fetch(url)
        let id = previous.map { sources[$0].id } ?? UUID().uuidString.lowercased()
        try replaceEntries(source: id, incoming: incoming)
        let now = UInt64(Date.now.timeIntervalSince1970)
        if let previous { sources[previous].refreshedAt = now }
        else { sources.append(Source(id: id, url: canonical, refreshedAt: now)) }
    }

    mutating func refresh(_ id: String?) async throws -> Bool {
        let now = UInt64(Date.now.timeIntervalSince1970)
        let due = id.map { id in sources.filter { $0.id == id } } ?? dueSources(now: now)
        if due.isEmpty, id != nil { throw SessionError(message: "订阅不存在") }
        for source in due { try await subscribe(source.url) }
        return !due.isEmpty
    }

    private func dueSources(now: UInt64) -> [Source] {
        sources.filter { now >= $0.refreshedAt && now - $0.refreshedAt >= 6 * 60 * 60 }
    }

    mutating func refreshDue(now: UInt64, fetch: (URL) async throws -> [String] = ManagerProxyPool.fetch)
        async throws -> (updated: Int, failed: Int) {
        var result = (updated: 0, failed: 0)
        for source in dueSources(now: now) {
            try Task.checkCancellation()
            do {
                guard let url = ManagerPlatform.httpsURL(source.url), url.fragment == nil else {
                    throw SessionError(message: "订阅需要有效的 HTTPS 地址")
                }
                let incoming = try await fetch(url)
                try Task.checkCancellation()
                try replaceEntries(source: source.id, incoming: incoming)
                if let index = sources.firstIndex(where: { $0.id == source.id }) { sources[index].refreshedAt = now }
                result.updated += 1
            } catch {
                if error is CancellationError { throw error }
                try Task.checkCancellation()
                result.failed += 1
            }
        }
        return result
    }

    private mutating func replaceEntries(source: String?, incoming: [String]) throws {
        let previous = source.map { id in entries.filter { $0.source == id } } ?? []
        var keep = entries.filter { source == nil || $0.source != source }
        var known = Set(keep.map(\.uri))
        for uri in incoming where known.insert(uri).inserted {
            let id = previous.first { $0.uri == uri }?.id ?? UUID().uuidString.lowercased()
            keep.append(Entry(id: id, uri: uri, source: source))
        }
        guard keep.count <= 128 else { throw SessionError(message: "代理池超过容量，保留原有配置") }
        entries = keep
    }

    static func parseLines(_ raw: String) throws -> [String] {
        guard raw.utf8.count <= 32 * 1024 else { throw SessionError(message: "代理列表过大") }
        let expression = #"[;；]\s*(?=https?://|socks5h?://)"#
        var seen = Set<String>()
        var result: [String] = []
        var number = 0
        for rawLine in raw.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let entries = line.replacingOccurrences(of: expression, with: "\n", options: .regularExpression).split(separator: "\n")
            for entry in entries {
                number += 1
                let input = entry.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let separator = input.range(of: "://"),
                      !input[separator.upperBound...].contains(where: { $0 == "/" || $0 == "?" || $0 == "#" }),
                      let route = try? ManagerProxyEndpoint(input) else {
                    throw SessionError(message: "第 \(number) 条代理格式无效")
                }
                if seen.insert(route.normalized).inserted { result.append(route.normalized) }
            }
        }
        guard (1...128).contains(result.count) else { throw SessionError(message: "代理列表为空或超过容量") }
        return result
    }

    static func validateSubscriptionResponse(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              http.statusCode != 206, http.value(forHTTPHeaderField: "Content-Range") == nil else {
            throw SessionError(message: "订阅响应不完整或异常，保留旧数据")
        }
    }

    private static func fetch(_ url: URL) async throws -> [String] {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 12
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        let session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (body, response) = try await session.bytes(from: url)
        try validateSubscriptionResponse(response)
        var data = Data()
        for try await byte in body {
            guard data.count < 32 * 1024 else { throw SessionError(message: "订阅过大，保留旧数据") }
            data.append(byte)
        }
        guard let content = String(data: data, encoding: .utf8) else { throw SessionError(message: "订阅内容格式无效") }
        return try parseLines(content)
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
