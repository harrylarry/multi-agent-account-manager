import CoreFoundation
import Foundation

struct MuseQuota {
    private static let origin = "https://muse.ai"
    private static let marker = "fetchSubscriptionAction"
    private static let cache = ActionCache()
    private let session: URLSession
    private let cookie: String

    private actor ActionCache {
        var action: String?
        func update(_ value: String?) { action = value }
    }

    private struct QuotaFailure: LocalizedError {
        let errorDescription: String?
        var signedOut = false
        init(_ message: String, signedOut: Bool = false) {
            errorDescription = message
            self.signedOut = signedOut
        }
    }

    init(session: URLSession, cookie: String) {
        self.session = session
        self.cookie = cookie
    }

    func result() async throws -> [String: Any] {
        var diagnostics: [String] = []
        do {
            if let cached = await Self.cache.action {
                diagnostics.append("使用缓存 action " + String(cached.prefix(8)))
                if let quota = try await post(cached) {
                    return ["ok": true, "quota": quota, "diag": diagnostics, "error": NSNull()]
                }
                diagnostics.append("缓存 action 失效，重新发现")
            } else { diagnostics.append("无缓存 action，执行冷发现") }
            guard let discovered = try await discover(diagnostics: &diagnostics) else {
                throw QuotaFailure("未在部署脚本中找到订阅接口引用（已按上限扫描）")
            }
            guard let quota = try await post(discovered) else { throw QuotaFailure("发现的额度 action 已失效") }
            await Self.cache.update(discovered)
            return ["ok": true, "quota": quota, "diag": diagnostics, "error": NSNull()]
        } catch {
            try Task.checkCancellation()
            if (error as? QuotaFailure)?.signedOut == true { await Self.cache.update(nil) }
            let detail = (error as? QuotaFailure)?.errorDescription ?? "额度查询连接失败。"
            return ["ok": false, "quota": NSNull(), "diag": diagnostics, "error": detail]
        }
    }

    private func discover(diagnostics: inout [String]) async throws -> String? {
        var queue: [String] = []
        var seen = Set<String>()
        for page in ["/", "/settings", "/subscriptions"] {
            let (status, _, text) = try await fetch(page, accept: "text/html", includeLogin: true)
            if [401, 403, 302, 307].contains(status) || status == 200 && Self.signInPage(text) {
                throw QuotaFailure("Muse 登录已失效。", signedOut: true)
            }
            diagnostics.append(status == 200 ? "GET \(page) · \(text.utf8.count) B" : "GET \(page) · HTTP \(status)")
            guard status == 200 else { continue }
            if let id = Self.action(text) { return id }
            for path in Self.chunkPaths(text) where seen.count < 512 && seen.insert(path).inserted { queue.append(path) }
            if queue.count >= 96 { break }
        }
        var scanned = 0
        var accumulated = 0
        var bundleText = ""
        while !queue.isEmpty && scanned < 96 {
            try Task.checkCancellation()
            let batch = Array(queue.prefix(min(8, 96 - scanned)))
            queue.removeFirst(batch.count)
            scanned += batch.count
            for text in await chunks(batch) {
                accumulated += text.utf8.count
                guard accumulated <= 8 * 1024 * 1024 else { throw QuotaFailure("累计文本超限") }
                if let id = Self.action(text) { return id }
                bundleText += text + "\n"
                for path in Self.chunkPaths(text) where seen.count < 512 && seen.insert(path).inserted { queue.append(path) }
            }
        }
        if let module = Self.matches(#"\.A\((\d+)\)\.then\(\(\{[^}]*Settings"#, in: bundleText, group: 1).first,
           let index = bundleText.range(of: module + ","),
           let start = bundleText[index.lowerBound...].range(of: "Promise.all(["),
           let limit = bundleText[start.upperBound...].firstIndex(of: "]") {
            let paths = Array(Self.chunkPaths(String(bundleText[start.upperBound..<limit])).prefix(32))
            let settings = await chunks(paths)
            for text in settings {
                accumulated += text.utf8.count
                guard accumulated <= 8 * 1024 * 1024 else { throw QuotaFailure("累计文本超限") }
                if let id = Self.action(text) { return id }
            }
        }
        while !queue.isEmpty && accumulated < 8 * 1024 * 1024 {
            try Task.checkCancellation()
            let batch = Array(queue.prefix(8))
            queue.removeFirst(batch.count)
            for text in await chunks(batch) {
                accumulated += text.utf8.count
                guard accumulated <= 8 * 1024 * 1024 else { throw QuotaFailure("累计文本超限") }
                if let id = Self.action(text) { return id }
                for path in Self.chunkPaths(text) where seen.count < 512 && seen.insert(path).inserted { queue.append(path) }
            }
        }
        diagnostics.append("扫描 \(scanned) 个页面脚本与 \(seen.count) 个引用")
        return nil
    }

    private func chunks(_ paths: [String]) async -> [String] {
        var result: [String] = []
        for first in stride(from: 0, to: paths.count, by: 8) {
            let output = await withTaskGroup(of: (Int, String?).self) { group in
                for index in first..<min(first + 8, paths.count) {
                    let path = paths[index]
                    group.addTask {
                        guard let response = try? await fetch(path, accept: "*/*"), (200..<300).contains(response.0) else {
                            return (index, nil)
                        }
                        return (index, response.2)
                    }
                }
                var ordered: [(Int, String)] = []
                for await (index, text) in group { if let text { ordered.append((index, text)) } }
                return ordered.sorted { $0.0 < $1.0 }.map { $0.1 }
            }
            result += output
        }
        return result
    }

    private func post(_ action: String) async throws -> [String: Any]? {
        let (status, type, body) = try await fetch("/", accept: "text/x-component", includeLogin: true, action: action)
        if [400, 404, 409].contains(status) { return nil }
        if status == 200, type.contains("text/x-component"), var quota = Self.flight(body) {
            quota["actionId"] = action
            return quota
        }
        if [401, 403].contains(status) || status == 200 && Self.signInPage(body) {
            throw QuotaFailure("Muse 登录已失效。", signedOut: true)
        }
        throw QuotaFailure("额度 HTTP \(status) · 响应无法核验")
    }

    private func fetch(_ path: String, accept: String, includeLogin: Bool = false,
                       action: String? = nil) async throws -> (Int, String, String) {
        guard path == "/" || ["/settings", "/subscriptions"].contains(path) ||
                path.range(of: #"^/_next/static/(immutable/)?chunks/[A-Za-z0-9~._-]+\.js$"#, options: .regularExpression) != nil,
              let url = URL(string: Self.origin + path), url.host == "muse.ai",
              action == nil || path == "/" else { throw QuotaFailure("额度端点无效。") }
        var request = URLRequest(url: url)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36",
                         forHTTPHeaderField: "User-Agent")
        if includeLogin && !path.hasPrefix("/_next/") { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
        if let action {
            request.httpMethod = "POST"
            request.httpBody = Data(#"[{"includeAgreement":true}]"#.utf8)
            for (name, value) in ["Content-Type": "text/plain;charset=UTF-8", "Next-Action": action, "Origin": Self.origin,
                                  "Referer": Self.origin + "/", "Accept-Language": "zh-CN,zh;q=0.9,en;q=0.8",
                                  "Sec-Fetch-Site": "same-origin", "Sec-Fetch-Mode": "cors", "Sec-Fetch-Dest": "empty"] {
                request.setValue(value, forHTTPHeaderField: name)
            }
        }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw QuotaFailure("额度网络回执无效。") }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 2 * 1024 * 1024 else { throw QuotaFailure("额度响应超限。") }
            data.append(byte)
        }
        return (http.statusCode, http.value(forHTTPHeaderField: "Content-Type") ?? "", String(decoding: data, as: UTF8.self))
    }

    static func chunkPaths(_ source: String) -> [String] {
        var seen = Set<String>()
        return matches(#"static/(?:immutable/)?chunks/[A-Za-z0-9~._-]+\.js"#, in: source)
            .filter { seen.insert($0).inserted }.map { "/_next/" + $0 }
    }

    static func action(_ source: String) -> String? {
        let hex = #"(?<![0-9A-Fa-f])[0-9A-Fa-f]{40,44}(?![0-9A-Fa-f])"#
        let ids = matches(#"createServerReference\(([^)]*)\)"#, in: source, group: 1).flatMap { matches(hex, in: $0) }
        func window(_ term: String, before: Int, after: Int) -> String? {
            guard let match = source.range(of: term) else { return nil }
            let start = source.index(match.lowerBound, offsetBy: -before, limitedBy: source.startIndex) ?? source.startIndex
            let end = source.index(match.upperBound, offsetBy: after, limitedBy: source.endIndex) ?? source.endIndex
            return String(source[start..<end])
        }
        if let near = window(marker, before: 600, after: 120) {
            if let exact = ids.first(where: { near.contains($0) }) { return exact }
            if let next = matches(hex, in: near).first { return next }
        }
        let related = ids.filter { id in
            let text = window(id, before: 200, after: 200)?.lowercased() ?? ""
            return text.contains("subscription") || text.contains("quota")
        }
        return related.count == 1 ? related.first : nil
    }

    static func flight(_ text: String) -> [String: Any]? {
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            var body = trimmed[...]
            if let marker = body.firstIndex(of: ":"), body[..<marker].utf8.allSatisfy({
                (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
            }) { body = body.dropFirst(body.distance(from: body.startIndex, to: marker) + 1) }
            guard let row = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any],
                  let success = row["success"] as? NSNumber, CFGetTypeID(success) == CFBooleanGetTypeID(), success.boolValue else { continue }
            let result = row["result"] as? [String: Any] ?? row
            let sub = result["subscription"] as? [String: Any] ?? result
            let tier = sub["tier"] as? [String: Any] ?? [:]
            let usage = sub["usage"] as? [String: Any] ?? [:]
            let label = string(tier, ["name", "tierId", "tier_id", "tierCode", "tier_code"])
            let percent = number(usage, ["percentUsed", "percent_used"]) ?? -1
            let state = string(usage, ["state", "quotaStatus", "quota_status"])
            guard !label.isEmpty || percent >= 0 || !state.isEmpty else { continue }
            let reset = number(usage, ["resetsAt", "resets_at"]) ?? 0
            let period = string(usage, ["period", "window"])
            return ["tier": label, "percentUsed": max(0, min(100, percent)), "usageObserved": percent >= 0,
                    "state": state, "resetsAtMs": reset > 0 && reset < 1_000_000_000_000 ? 1000 * reset : reset,
                    "source": "action", "window": period.isEmpty || period.utf8.count > 60 ? NSNull() as Any : period]
        }
        return nil
    }

    private static func signInPage(_ text: String) -> Bool {
        let head = text.prefix(8192).lowercased()
        return ["sign in", "log in", "login", "登录", "signin"].contains(where: head.contains)
    }

    private static func string(_ row: [String: Any], _ keys: [String]) -> String {
        keys.lazy.compactMap { (row[$0] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? ""
    }

    private static func number(_ row: [String: Any], _ keys: [String]) -> Int64? {
        keys.lazy.compactMap { key -> Int64? in
            guard let value = row[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
            return Int64(value.stringValue) ?? Int64(exactly: value.doubleValue.rounded())
        }.first
    }

    private static func matches(_ pattern: String, in text: String, group: Int = 0) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            guard let range = Range($0.range(at: group), in: text) else { return nil }
            return String(text[range])
        }
    }
}
