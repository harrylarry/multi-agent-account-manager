import UIKit

enum ManagerPlatform {
    static var isSpike: Bool { Bundle.main.bundleIdentifier == "com.ldjx.accountmanager.spike" }
    static var allowsHarkIsolationVerification: Bool {
        #if DIEHAO_DIAGNOSTICS
        return isolationVerificationAllowed(bundleID: Bundle.main.bundleIdentifier, diagnosticsEnabled: true)
        #else
        return isolationVerificationAllowed(bundleID: Bundle.main.bundleIdentifier, diagnosticsEnabled: false)
        #endif
    }

    static func isolationVerificationAllowed(bundleID: String?, diagnosticsEnabled: Bool) -> Bool {
        bundleID == "com.ldjx.accountmanager.spike" ||
            (diagnosticsEnabled && bundleID == "com.ldjx.accountmanager.migration-preview")
    }

    private static let releases = "https://github.com/harrylarry/multi-agent-account-manager/releases"
    private static let manifest = releases + "/latest/download/latest.json"
    private static let api = "https://api.github.com/repos/harrylarry/multi-agent-account-manager/releases/latest"

    struct Update: Codable {
        let currentVersion: String
        let latestVersion: String
        let hasUpdate: Bool
        let releaseNotes: String
        let pubDate: String?
        let downloadUrl: String?
        let sha256: String?
        let filename: String?
        let size: UInt64?
        let releasePageUrl: String
    }

    struct Manifest: Decodable {
        struct Asset: Decodable {
            let url: String
            let sha256: String?
            let filename: String?
            let size: UInt64?
        }
        let version: String
        let notes: String?
        let pubDate: String?
        let releasePageUrl: String?
        let platforms: [String: Asset]?
    }

    struct Release: Decodable {
        struct Asset: Decodable {
            let name: String
            let browserDownloadUrl: String
            let size: UInt64?
            let digest: String?
        }
        let tagName: String
        let body: String?
        let publishedAt: String?
        let htmlUrl: String?
        let assets: [Asset]?
    }

    @MainActor
    static func openExternal(_ address: String) async throws {
        guard let url = httpsURL(address) else { throw SessionError(message: "仅支持打开 HTTPS 链接") }
        guard await UIApplication.shared.open(url) else { throw SessionError(message: "无法打开链接") }
    }

    static func httpsURL(_ address: String) -> URL? {
        guard let parts = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil else { return nil }
        return parts.url
    }

    static func updateURL(_ address: String) -> URL? {
        guard let url = httpsURL(address), let host = url.host?.lowercased(),
              ["github.com", "githubusercontent.com"].contains(where: { host == $0 || host.hasSuffix("." + $0) }) else {
            return nil
        }
        return url
    }

    static func checkUpdate() async throws -> Update {
        let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        func result(version: String, notes: String, date: String?, url: String?, digest: String?,
                    filename: String?, size: UInt64?, page: String?) -> Update {
            let version = cleanVersion(version)
            let address = url.flatMap { updateURL($0)?.absoluteString }
            let releasePage = page.flatMap { updateURL($0)?.absoluteString } ?? releases
            return Update(currentVersion: current, latestVersion: version.isEmpty ? current : version,
                hasUpdate: isNewer(version, than: current), releaseNotes: notes, pubDate: date,
                downloadUrl: address, sha256: sha256(digest), filename: filename, size: size, releasePageUrl: releasePage)
        }
        if let (bytes, status) = try? await fetch(manifest, accept: "application/json", current: current),
           (200..<300).contains(status), let details = try? decoder.decode(Manifest.self, from: bytes) {
            let asset = details.platforms?["ios"]
            return result(version: details.version, notes: details.notes ?? "", date: details.pubDate, url: asset?.url,
                          digest: asset?.sha256, filename: asset?.filename, size: asset?.size, page: details.releasePageUrl)
        }
        let (bytes, status) = try await fetch(api, accept: "application/vnd.github+json", current: current)
        if status == 404 {
            return result(version: current, notes: "当前仓库尚未发布任何 GitHub Release 版本。", date: nil, url: nil,
                          digest: nil, filename: nil, size: nil, page: nil)
        }
        guard (200..<300).contains(status) else { throw SessionError(message: "检查更新失败（GitHub API HTTP \(status)）") }
        let info = try decoder.decode(Release.self, from: bytes)
        let asset = info.assets?.first { $0.name == "diehao-swift-upgrade-unsigned.ipa" }
            ?? info.assets?.first { $0.name.lowercased().hasSuffix(".ipa") }
        return result(version: info.tagName, notes: info.body ?? "", date: info.publishedAt, url: asset?.browserDownloadUrl,
                      digest: asset?.digest, filename: asset?.name, size: asset?.size, page: info.htmlUrl)
    }

    private static func fetch(_ raw: String, accept: String, current: String) async throws -> (Data, Int) {
        guard let url = updateURL(raw) else { throw SessionError(message: "更新源无效") }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("multi-agent-account-manager/\(current)", forHTTPHeaderField: "User-Agent")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration, delegate: ReleaseRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (body, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse else { throw SessionError(message: "更新响应无效") }
        var data = Data()
        for try await byte in body {
            guard data.count < 4 * 1024 * 1024 else { throw SessionError(message: "更新响应过大") }
            data.append(byte)
        }
        return (data, response.statusCode)
    }

    private final class ReleaseRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(request.url.flatMap { ManagerPlatform.updateURL($0.absoluteString) } == nil ? nil : request)
        }
    }

    private static func cleanVersion(_ raw: String) -> String {
        let version = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if version.hasPrefix("ios-v") { return String(version.dropFirst("ios-v".count)) }
        return version.hasPrefix("v") ? String(version.dropFirst()) : version
    }

    static func isNewer(_ candidate: String, than current: String) -> Bool {
        func pieces(_ raw: String) -> ([Int], Bool)? {
            let value = cleanVersion(raw).split(separator: "+", maxSplits: 1)[safe: 0] ?? ""
            let parts = value.split(separator: "-", maxSplits: 1)
            guard let core = parts.first else { return nil }
            let fields = core.split(separator: ".", omittingEmptySubsequences: false)
            let numbers = fields.compactMap { Int($0) }
            guard !numbers.isEmpty, fields.count == numbers.count, numbers.allSatisfy({ $0 >= 0 }) else { return nil }
            return (numbers, parts.count > 1)
        }
        guard let (left, leftPre) = pieces(candidate), let (right, rightPre) = pieces(current) else { return false }
        for index in 0..<max(left.count, right.count) {
            let x = left[safe: index] ?? 0
            let y = right[safe: index] ?? 0
            if x != y { return x > y }
        }
        return !leftPre && rightPre
    }

    private static func sha256(_ input: String?) -> String? {
        guard let input else { return nil }
        let lower = input.lowercased()
        let digest = lower.hasPrefix("sha256:") ? String(lower.dropFirst(7)) : lower
        return digest.utf8.count == 64 && digest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } ? digest : nil
    }

    static func removeRetiredRoomData(beside accountFile: URL, temporaryDirectory: URL = FileManager.default.temporaryDirectory) throws {
        let manager = FileManager.default
        let directory = accountFile.deletingLastPathComponent()
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
        let roomFiles: Set<String> = ["rooms-v1.json", "backup-restore-v1.json", "send-ledger.json.tmp"]
        let stored: [URL]
        do {
            stored = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
        } catch let error as CocoaError where [.fileNoSuchFile, .fileReadNoSuchFile].contains(error.code) {
            stored = []
        }
        for file in stored where roomFiles.contains(file.lastPathComponent) {
            let type = try file.resourceValues(forKeys: keys)
            guard type.isRegularFile == true, type.isSymbolicLink != true else { continue }
            try manager.removeItem(at: file)
        }

        let prefix = "diehao-"
        let temp = temporaryDirectory.resolvingSymlinksInPath()
        let shares = try manager.contentsOfDirectory(at: temp, includingPropertiesForKeys: Array(keys))
        for folder in shares {
            let name = folder.lastPathComponent
            // The retired attachment exporter used a UUID directory. Backup exports are separate files.
            guard name.hasPrefix(prefix), UUID(uuidString: String(name.dropFirst(prefix.count))) != nil else { continue }
            let type = try folder.resourceValues(forKeys: keys)
            guard type.isDirectory == true, type.isSymbolicLink != true else { continue }
            try manager.removeItem(at: folder)
        }
    }

    static func protectAccountFiles(_ file: URL) throws -> [String: Any] {
        let targets = [("目录", file.deletingLastPathComponent()), ("accounts.json", file),
            ("send-ledger.json", file.deletingLastPathComponent().appending(path: "send-ledger.json")),
            ("sessions-cache-v2.json", file.deletingLastPathComponent().appending(path: "sessions-cache-v2.json"))]
        let manager = FileManager.default
        let protection = FileProtectionType.completeUntilFirstUserAuthentication
        let directory = file.deletingLastPathComponent()
        let root = URL.applicationSupportDirectory.resolvingSymlinksInPath()
        guard directory.resolvingSymlinksInPath().deletingLastPathComponent().path == root.path,
              directory.lastPathComponent == "com.ldjx.accountmanager" else {
            throw SessionError(message: "本机资料目录归属无法核验")
        }
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let report = try targets.map { name, url -> [String: String] in
            guard manager.fileExists(atPath: url.path) else { return ["file": name, "status": "尚未创建"] }
            let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey])
            guard values.isSymbolicLink != true, name == "目录" ? values.isDirectory == true : values.isRegularFile == true else {
                return ["file": name, "status": "无法核验文件类型"]
            }
            let mode = name == "目录" ? 0o700 : 0o600
            try manager.setAttributes([.protectionKey: protection, .posixPermissions: mode], ofItemAtPath: url.path)
            let attrs = try manager.attributesOfItem(atPath: url.path)
            let observed = (attrs[.protectionKey] as? FileProtectionType)?.rawValue ?? attrs[.protectionKey] as? String
            let verified = observed == protection.rawValue && (attrs[.posixPermissions] as? NSNumber)?.intValue == mode
            return ["file": name, "status": verified ? "已核验" : "保护属性无法核验"]
        }
        return ["files": report]
    }
}

private extension Collection {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
