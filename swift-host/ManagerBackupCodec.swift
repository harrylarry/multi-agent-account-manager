import Foundation
import CommonCrypto
import CryptoKit
import Security

struct ManagerBackup: Codable {
    struct Profile: Codable {
        let providerId: String
        let uuid: String
        let alias: String
        let group: String?
        let timezone: String?
        let language: String?
        let lastMuseThread: String?
        let createdAtMs: UInt64
        let proxyEndpoint: String?
        let proxyRequiresAuth: Bool
        let proxyEnabled: Bool?
        let proxyPoolEntryId: String?
    }

    struct ProxyProfile: Codable, Equatable {
        let entryId: String?
        let endpoint: String
        let requiresAuth: Bool

        var id: String {
            if let entryId { return entryId.lowercased() }
            let source = "restored-proxy|\(endpoint)|\(requiresAuth)"
            let bytes = Array(SHA256.hash(data: Data(source.utf8)).prefix(16))
            return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                               bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
                .uuidString.lowercased()
        }
    }

    struct ProxySecret: Codable {
        let username: String
        let password: String
    }

    struct Credential: Codable {
        let uuid: String
        var cookies: [ManagerCookieCodec.Entry]
        let proxy: ProxySecret?
    }

    var accounts: [Profile]
    let includesGroups: Bool
    let includesProxyEndpoints: Bool
    var proxyPool: [ProxyProfile]?
    let expiresAtMs: UInt64?
    var credentials: [Credential]?

    func validated(now: Date, hasCredentialHeader: Bool) throws -> Self {
        if let expiresAtMs, Double(expiresAtMs) <= now.timeIntervalSince1970 * 1000 {
            throw SessionError(message: "这份加密备份已超过设定的恢复期限")
        }
        let pool = proxyPool ?? []
        guard pool.count <= 256, includesProxyEndpoints || pool.isEmpty else {
            throw SessionError(message: "备份内的代理池范围无效")
        }
        for entry in pool {
            try Self.checkEndpoint(entry.endpoint)
            if let id = entry.entryId, UUID(uuidString: id) == nil {
                throw SessionError(message: "备份代理池标识无效")
            }
        }
        var seen = Set<String>()
        var bindings = Set<String>()
        for profile in accounts {
            guard UUID(uuidString: profile.uuid)?.uuidString.lowercased() == profile.uuid,
                  seen.insert(profile.uuid).inserted, ["muse", "hark"].contains(profile.providerId),
                  !profile.alias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  profile.alias.unicodeScalars.count <= 160,
                  profile.lastMuseThread.map({ profile.providerId == "muse" && UUID(uuidString: $0) != nil }) != false else {
                throw SessionError(message: "备份含无效账号或重复标识")
            }
            if let value = profile.group { _ = try ManagerAccountFile.cleanGroup(value) }
            if let value = profile.timezone { _ = try ManagerAccountFile.cleanTimezone(value) }
            if let value = profile.language { _ = try ManagerAccountFile.cleanLanguage(value) }
            if let endpoint = profile.proxyEndpoint { try Self.checkEndpoint(endpoint) }
            if let id = profile.proxyPoolEntryId?.lowercased() {
                guard bindings.insert(id).inserted,
                      pool.contains(where: { $0.id == id && $0.endpoint == profile.proxyEndpoint && $0.requiresAuth == profile.proxyRequiresAuth }) else {
                    throw SessionError(message: "备份含无效或重复的账号代理引用")
                }
            }
        }

        var updated = self
        let credentials = credentials ?? []
        guard credentials.isEmpty || hasCredentialHeader else { throw SessionError(message: "备份凭据版本不匹配") }
        let profiles = Dictionary(uniqueKeysWithValues: accounts.map { ($0.uuid, $0) })
        seen.removeAll()
        updated.credentials = try credentials.map { original in
            guard let profile = profiles[original.uuid], seen.insert(original.uuid).inserted else {
                throw SessionError(message: "备份凭据缺少账号归属或重复")
            }
            if let proxy = original.proxy {
                guard includesProxyEndpoints, profile.proxyEndpoint != nil, profile.proxyRequiresAuth,
                      !proxy.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      !proxy.password.isEmpty,
                      !Self.containsControl(proxy.username), !Self.containsControl(proxy.password) else {
                    throw SessionError(message: "备份代理凭据无效")
                }
            }
            var entry = original
            entry.cookies = entry.cookies.filter { $0.expirationDate.map { $0 > now.timeIntervalSince1970 } ?? true }
            if !entry.cookies.isEmpty {
                let raw = String(decoding: try JSONEncoder().encode(entry.cookies), as: UTF8.self)
                do { entry.cookies = try ManagerCookieCodec.parse(raw, provider: profile.providerId, now: now) }
                catch { throw SessionError(message: "备份 Cookie 格式或账号域名无效") }
            }
            return entry
        }
        return updated
    }

    static func safeEndpoint(_ uri: String) -> String? {
        guard let delimiter = uri.range(of: "://") else { return nil }
        let scheme = uri[..<delimiter.lowerBound].lowercased()
        let ports = ["http": 80, "https": 443, "socks5": 1080, "socks5h": 1080]
        guard let defaultPort = ports[scheme],
              let authority = uri[delimiter.upperBound...].split(separator: "/", maxSplits: 1).first,
              let components = URLComponents(string: scheme + "://" + String(authority)),
              let rawHost = components.host, !rawHost.isEmpty,
              components.query == nil, components.fragment == nil else { return nil }
        let port = components.port ?? defaultPort
        guard (1...65535).contains(port) else { return nil }
        let host = rawHost.lowercased()
        let canonical = scheme == "socks5h" ? "socks5" : scheme
        let address = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        return "\(canonical)://\(address):\(port)"
    }

    private static func checkEndpoint(_ endpoint: String) throws {
        guard safeEndpoint(endpoint) == endpoint else {
            throw SessionError(message: "备份含不可用的代理元数据")
        }
    }

    private static func containsControl(_ value: String) -> Bool {
        value.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }
}

enum ManagerBackupCodec {
    private static let metadataMagic = Data("MAAMBAK1".utf8)
    private static let credentialMagic = Data("MAAMBAK2".utf8)
    private static let headerLength = 36
    private static let maximumBytes = 2 * 1024 * 1024

    static func encrypt(_ backup: ManagerBackup, password: String) throws -> String {
        let magic = (backup.credentials ?? []).isEmpty ? metadataMagic : credentialMagic
        let salt = try random(16)
        let nonceBytes = try random(12)
        let header = magic + salt + nonceBytes
        let nonce = try AES.GCM.Nonce(data: nonceBytes)
        var body = try JSONEncoder().encode(backup)
        defer { body.resetBytes(in: body.startIndex..<body.endIndex) }
        guard body.count <= maximumBytes - headerLength - 16 else {
            throw SessionError(message: "备份数据过大")
        }
        let sealed = try AES.GCM.seal(body, using: key(password, salt: salt), nonce: nonce, authenticating: header)
        return (header + sealed.ciphertext + sealed.tag).base64EncodedString()
    }

    static func decrypt(_ encoded: String, password: String, now: Date = .now) throws -> ManagerBackup {
        let encoded = encoded.trimmingCharacters(in: .whitespacesAndNewlines)
        guard encoded.utf8.count <= ((maximumBytes + 2) / 3) * 4 else {
            throw SessionError(message: "备份文件过大")
        }
        guard let data = Data(base64Encoded: encoded), ((headerLength + 16)...maximumBytes).contains(data.count),
              data.starts(with: metadataMagic) || data.starts(with: credentialMagic) else {
            throw SessionError(message: "备份版本或格式无法识别")
        }
        let header = data.prefix(headerLength)
        let cipher = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: header.suffix(12)),
                                         ciphertext: data.dropFirst(headerLength).dropLast(16), tag: data.suffix(16))
        let secret = try key(password, salt: Data(header[8..<24]))
        guard var plaintext = try? AES.GCM.open(cipher, using: secret, authenticating: header) else {
            throw SessionError(message: "口令错误或备份已损坏")
        }
        defer { plaintext.resetBytes(in: plaintext.startIndex..<plaintext.endIndex) }
        guard let backup = try? JSONDecoder().decode(ManagerBackup.self, from: plaintext) else {
            throw SessionError(message: "备份数据无效")
        }
        return try backup.validated(now: now, hasCredentialHeader: data.starts(with: credentialMagic))
    }

    private static func random(_ count: Int) throws -> Data {
        var bytes = Data(count: count)
        let code = bytes.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, count, base)
        }
        guard code == errSecSuccess else { throw SessionError(message: "无法生成随机数") }
        return bytes
    }

    private static func key(_ password: String, salt: Data) throws -> SymmetricKey {
        guard (8...1024).contains(password.unicodeScalars.count) else {
            throw SessionError(message: "备份口令长度须为 8 至 1024 个字符")
        }
        let passwordLength = password.utf8.count
        var derived = Data(count: 32)
        defer { derived.resetBytes(in: derived.startIndex..<derived.endIndex) }
        let result = password.withCString { secret in
            salt.withUnsafeBytes { source in
                derived.withUnsafeMutableBytes { destination in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), secret, passwordLength,
                        source.bindMemory(to: UInt8.self).baseAddress, salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000,
                        destination.bindMemory(to: UInt8.self).baseAddress, destination.count)
                }
            }
        }
        guard result == kCCSuccess else { throw SessionError(message: "无法初始化备份加密") }
        return SymmetricKey(data: derived)
    }
}
