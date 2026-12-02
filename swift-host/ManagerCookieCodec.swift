import Foundation

enum ManagerCookieCodec {
    struct Entry: Codable {
        let name: String
        let value: String
        var domain: String
        let path: String
        var secure = false
        var httpOnly = false
        var expirationDate: Double?
        var sameSite: String?

        enum CodingKeys: String, CodingKey {
            case name, value, domain, path, secure, httpOnly, expirationDate, sameSite
        }

        init(name: String, value: String, domain: String, path: String, secure: Bool,
             httpOnly: Bool, expirationDate: Double? = nil) {
            self.name = name
            self.value = value
            self.domain = domain
            self.path = path
            self.secure = secure
            self.httpOnly = httpOnly
            self.expirationDate = expirationDate
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            name = try fields.decode(String.self, forKey: .name)
            value = try fields.decode(String.self, forKey: .value)
            domain = try fields.decode(String.self, forKey: .domain)
            path = try fields.decode(String.self, forKey: .path)
            secure = try fields.decodeIfPresent(Bool.self, forKey: .secure) ?? false
            httpOnly = try fields.decodeIfPresent(Bool.self, forKey: .httpOnly) ?? false
            expirationDate = try fields.decodeIfPresent(Double.self, forKey: .expirationDate)
            sameSite = try fields.decodeIfPresent(String.self, forKey: .sameSite)
        }

        var host: String { domain.hasPrefix(".") ? String(domain.dropFirst()) : domain }
        var key: [String] { [name, host, path] }
    }

    private struct SessionToken: Decodable {
        let provider: String
        let cookieName: String
        let domain: String
        let token: String
        let expirationDate: Double?
    }

    private static let invalid = SessionError(message: "Cookie 格式或属性无效")

    static func parse(_ raw: String, provider: String, now: Date = .now,
                      stage: ((DiagnosticStage) -> Void)? = nil,
                      rejection: ((DiagnosticCode) -> Void)? = nil) throws -> [Entry] {
        stage?(.readInput)
        let scope = try scope(for: provider)
        guard raw.utf8.count <= 256 * 1024 else { throw SessionError(message: "Cookie 输入过大") }
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \r\n"))
        let input = trimmed.first == "\u{feff}" ? String(trimmed.dropFirst()) : trimmed
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SessionError(message: "请先粘贴要预览的 Cookie。下方预览只检查输入框里的内容。")
        }
        stage?(.decodeInput)
        let entries: [Entry]
        if input.hasPrefix("[") || input.hasPrefix("{") {
            entries = try parseJSON(input, provider: provider)
        } else if input.contains("\t") {
            entries = try parseNetscape(input)
        } else {
            entries = try parseHeader(input, host: scope[0])
        }
        stage?(.validateInput)
        guard (1...256).contains(entries.count) else { throw invalid }
        var seen = Set<[String]>()
        return try entries.map { entry in
            let normalized = try validate(entry, scope: scope, now: now, rejection: rejection)
            guard seen.insert(normalized.key).inserted else { throw invalid }
            return normalized
        }
    }

    static func preview(_ raw: String, provider: String) throws -> [String: Any] {
        try preview(raw, provider: provider, stage: nil)
    }

    @MainActor
    static func observedPreview(_ raw: String, provider: String, accountID: UUID? = nil,
                                recorder: DiagnosticRecorder = .shared, acceptance: AcceptanceContext? = nil) throws -> [String: Any] {
        let trace = DiagnosticTrace(recorder: recorder, accountID: accountID, acceptance: acceptance)
        trace.observed(.previewTapped)
        var code = DiagnosticCode.inputRejected
        do {
            let result = try preview(raw, provider: provider, stage: { trace.start($0) }, rejection: { code = $0 })
            trace.finish(.succeeded)
            return result
        } catch {
            trace.finish(.failed, code: code)
            throw error
        }
    }

    private static func preview(_ raw: String, provider: String,
                                stage: ((DiagnosticStage) -> Void)?,
                                rejection: ((DiagnosticCode) -> Void)? = nil) throws -> [String: Any] {
        let entries = try parse(raw, provider: provider, stage: stage, rejection: rejection)
        return ["count": entries.count, "domains": Set(entries.map(\.host)).sorted(),
                "nextExpiry": entries.compactMap(\.expirationDate).min() as Any? ?? NSNull()]
    }

    static func rows(_ entries: [Entry]) throws -> [[String: Any]] {
        guard let rows = try JSONSerialization.jsonObject(with: JSONEncoder().encode(entries)) as? [[String: Any]] else {
            throw invalid
        }
        return rows
    }

    static func prepareExport(_ raw: String, provider: String, now: Date = .now) throws -> (String, Int, Int) {
        let scope = try scope(for: provider)
        guard let entries = try? JSONDecoder().decode([Entry].self, from: Data(raw.utf8)) else {
            throw SessionError(message: "无法读取 Cookie 导出格式")
        }
        var seen = Set<[String]>()
        let supported = entries.compactMap { original -> Entry? in
            var entry = original
            if let site = entry.sameSite?.lowercased(), site == "default" || site.isEmpty {
                entry.sameSite = nil
            }
            guard let valid = try? validate(entry, scope: scope, now: now),
                  seen.insert(valid.key).inserted else { return nil }
            return valid
        }
        guard !supported.isEmpty else {
            throw SessionError(message: "没有可安全导出并重新导入的 Cookie，请打开账号检查登录")
        }
        let text = String(decoding: try JSONEncoder().encode(supported), as: UTF8.self)
        do { _ = try parse(text, provider: provider, now: now) }
        catch { throw SessionError(message: "Cookie 导出未复制：\(error.localizedDescription)") }
        return (text, supported.count, entries.count - supported.count)
    }

    private static func scope(for provider: String) throws -> [String] {
        switch provider {
        case "muse": return ["muse.ai", "meta.com"]
        case "hark": return ["app.hark.com", "hark.com"]
        default: throw invalid
        }
    }

    private static func parseJSON(_ input: String, provider: String) throws -> [Entry] {
        let data = Data(input.utf8)
        guard let document = try? JSONSerialization.jsonObject(with: data) else { throw invalid }
        let decoder = JSONDecoder()
        if let object = document as? [String: Any] {
            if object["type"] as? String == "session-cookie-token" {
                let keys = Set(["type", "provider", "cookieName", "domain", "token", "expirationDate"])
                guard Set(object.keys).isSubset(of: keys),
                      let token = try? decoder.decode(SessionToken.self, from: data) else {
                    throw SessionError(message: "会话 Token 缺少服务、Cookie 名称或来源域名")
                }
                guard token.provider == provider, !token.token.isEmpty else {
                    throw SessionError(message: "会话 Token 必须属于所选服务")
                }
                return [Entry(name: token.cookieName, value: token.token, domain: token.domain, path: "/",
                              secure: true, httpOnly: true, expirationDate: token.expirationDate)]
            }
            guard let wrapped = object["cookies"] as? [Any],
                  let bytes = try? JSONSerialization.data(withJSONObject: wrapped),
                  let entries = try? decoder.decode([Entry].self, from: bytes) else { throw invalid }
            return entries
        }
        guard let entries = try? decoder.decode([Entry].self, from: data) else { throw invalid }
        return entries
    }

    private static func parseNetscape(_ input: String) throws -> [Entry] {
        try input.components(separatedBy: "\n").compactMap { rawLine in
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
            let httpOnly = line.hasPrefix("#HttpOnly_")
            if line.trimmingCharacters(in: .whitespaces).isEmpty || (line.hasPrefix("#") && !httpOnly) {
                return nil
            }
            let source = httpOnly ? String(line.dropFirst("#HttpOnly_".count)) : line
            let fields = source.components(separatedBy: "\t")
            guard fields.count == 7, let subdomains = flag(fields[1]), let secure = flag(fields[3]),
                  let expiry = Int64(fields[4]), expiry >= 0 else { throw invalid }
            let host = fields[0].drop(while: { $0 == "." })
            return Entry(name: fields[5], value: fields[6], domain: (subdomains ? "." : "") + String(host),
                         path: fields[2], secure: secure, httpOnly: httpOnly,
                         expirationDate: expiry == 0 ? nil : Double(expiry))
        }
    }

    private static func parseHeader(_ input: String, host: String) throws -> [Entry] {
        guard !input.contains("\r"), !input.contains("\n") else { throw invalid }
        let header = input.prefix(7).lowercased() == "cookie:" ? input.dropFirst(7) : input[...]
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = String(trimmed.reversed().drop(while: { $0 == ";" }).reversed())
        return try body.components(separatedBy: ";").map { pair in
            let fields = pair.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1,
                                                                         omittingEmptySubsequences: false)
            guard fields.count == 2 else { throw invalid }
            return Entry(name: String(fields[0]), value: String(fields[1]), domain: host,
                         path: "/", secure: true, httpOnly: true)
        }
    }

    private static func flag(_ raw: String) -> Bool? {
        switch raw.lowercased() {
        case "true": return true
        case "false": return false
        default: return nil
        }
    }

    private static func validate(_ original: Entry, scope: [String], now: Date,
                                 rejection: ((DiagnosticCode) -> Void)? = nil) throws -> Entry {
        var entry = original
        entry.domain = entry.domain.lowercased()
        let host = entry.host
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard scope.contains(where: { host == $0 || host.hasSuffix("." + $0) }),
              labels.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { isAlphanumeric($0) || $0 == 45 } }) else {
            rejection?(.domainOutsideProvider)
            throw SessionError(message: "Cookie 包含当前服务范围之外的域名")
        }
        let punctuation = "!#$%&'*+-.^_`|~".utf8
        guard !(entry.name.hasPrefix("__Secure-") && !entry.secure),
              !(entry.name.hasPrefix("__Host-") && (!entry.secure || entry.domain.hasPrefix(".") || entry.path != "/")),
              !entry.name.isEmpty, entry.name.utf8.count + entry.value.utf8.count <= 4096,
              entry.name.utf8.allSatisfy({ isAlphanumeric($0) || punctuation.contains($0) }),
              entry.value.utf8.allSatisfy({ (33...126).contains($0) && ![34, 44, 59, 92].contains($0) }),
              entry.path.hasPrefix("/"), !entry.path.contains(";"),
              !entry.path.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
            throw invalid
        }
        if let expiry = entry.expirationDate {
            guard expiry > now.timeIntervalSince1970 else {
                throw SessionError(message: "输入含已过期的 Cookie，请重新导出后再试")
            }
            guard expiry.isFinite, expiry <= 253402300799 else {
                throw SessionError(message: "Cookie 到期时间无效，JSON 和 Netscape 应使用 Unix 秒")
            }
        }
        if let policy = entry.sameSite {
            switch policy.lowercased() {
            case "strict": entry.sameSite = "Strict"
            case "lax": entry.sameSite = "Lax"
            case "none", "no_restriction":
                guard entry.secure else { throw invalid }
                entry.sameSite = "None"
            case "unspecified": entry.sameSite = nil
            default: throw invalid
            }
        }
        return entry
    }

    private static func isAlphanumeric(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
    }
}
