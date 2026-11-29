#if DEBUG && targetEnvironment(simulator) && DIEHAO_SESSION_TESTS
import UIKit
import WebKit

@MainActor
enum ManagerCredentialsFixture {
    static func run(_ mode: String, sessions: ManagerSessions) async throws -> String {
        let snapshot = try ManagerSnapshot.load(from: sessions.accountFile).payload
        let accounts = snapshot["accounts"] as? [[String: Any]] ?? []
        func account(_ alias: String, provider: String) throws -> [String: Any] {
            guard let uuid = accounts.first(where: { $0["alias"] as? String == alias })?["uuid"] as? String else {
                throw SessionError(message: "模拟账号缺失")
            }
            return ["providerId": provider, "uuid": uuid]
        }
        let muse = try account("Muse A", provider: "muse")
        let other = try account("Muse B", provider: "muse")
        let hark = try account("Hark A", provider: "hark")
        func command(_ name: String, _ args: [String: Any]) async throws -> [String: Any] {
            try await sessions.credentials(name, args: args) as? [String: Any] ?? [:]
        }
        func count(_ target: [String: Any]) async throws -> Int {
            try await command("inspect_account_cookies", target)["count"] as? Int ?? -1
        }
        func verify(_ condition: Bool, _ step: String) throws {
            if !condition { throw SessionError(message: step) }
        }
        func reject(_ name: String, _ args: [String: Any], _ expected: String) async throws {
            do { _ = try await sessions.credentials(name, args: args) }
            catch {
                try verify(error.localizedDescription.contains(expected), "失败回执不匹配 · " + name)
                return
            }
            throw SessionError(message: "预期失败但已放行 · " + name)
        }

        func onDiskCookieBytes() -> Int {
            guard let uuid = muse["uuid"] as? String else { return 0 }
            let root = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appending(path: "Library/WebKit/WebsiteDataStore", directoryHint: .isDirectory)
            let directories = (try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil)) ?? []
            guard let directory = directories.first(where: { $0.lastPathComponent.lowercased() == uuid }) else { return 0 }
            let file = directory.appending(path: "Cookies/Cookies.binarycookies", directoryHint: .notDirectory)
            return (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        }

        if mode == "read" {
            var saved = try await count(muse)
            let timeout = ContinuousClock.now.advanced(by: .seconds(8))
            while saved == 0 && ContinuousClock.now < timeout {
                try await Task.sleep(for: .milliseconds(300))
                saved = try await count(muse)
            }
            let untouched = try await count(other)
            try verify(saved == 2 && untouched == 0, "重启后 Cookie 隔离（\(saved)/\(untouched)，落盘 \(onDiskCookieBytes()) 字节）")
            let setting = try await command("muse_native_get_account_proxy", muse)
            try verify(setting["credentialAvailable"] as? Bool == true, "重启后 Keychain 凭据")
            try await reject("measure_account_proxy", muse, "代理 HTTPS")
            _ = try await command("muse_native_clear_account_proxy", muse)
            return "代理与双域 Cookie 重启复验通过"
        }

        let expiry = Int(Date().addingTimeInterval(86_400).timeIntervalSince1970)
        let fixtureUUID = muse["uuid"] as? String ?? ""
        let raw = """
        [{"name":"diehao_fixture_session","value":"\(fixtureUUID)","domain":"muse.ai","path":"/","secure":true,"expirationDate":\(expiry)},
         {"name":"fixture_meta","value":"sample","domain":".meta.com","path":"/","secure":true,"expirationDate":\(expiry)}]
        """
        let preview = try await command("preview_account_cookies", ["providerId": "muse", "raw": raw])
        try verify(Set(preview["domains"] as? [String] ?? []) == ["muse.ai", "meta.com"], "Muse 双域预览")
        try await reject("preview_account_cookies", ["providerId": "hark", "raw": raw], "域")
        let imported = try await command("transfer_account_cookies", muse.merging(["raw": raw]) { _, new in new })
        try verify(imported["count"] as? Int == 2, "Muse 双域写入")
        let countMuse = try await count(muse)
        let countOther = try await count(other)
        let countHark = try await count(hark)
        try verify(countMuse == 2 && countOther == 0 && countHark == 0, "Cookie 账号隔离（\(countMuse)/\(countOther)/\(countHark)）")
        let exported = try await command("transfer_account_cookies", muse.merging(["clipboardSeconds": 30]) { _, new in new })
        try verify(exported["count"] as? Int == 2 && exported.count == 2, "导出只回传计数")
        guard let clipboard = UIPasteboard.general.string else { throw SessionError(message: "导出剪贴板为空") }
        defer { UIPasteboard.general.items = [] }
        let reimportPreview = try await command("preview_account_cookies", ["providerId": "muse", "raw": clipboard])
        try verify(Set(reimportPreview["domains"] as? [String] ?? []) == ["muse.ai", "meta.com"], "剪贴板可重新导入双域")
        let reimported = try await command("transfer_account_cookies", muse.merging(["raw": clipboard]) { _, new in new })
        try verify(reimported["count"] as? Int == 2, "双域 Cookie 回读再导入")

        let suffix = UUID().uuidString.lowercased()
        let endpoint = "http://fixture-\(suffix).invalid:8080"
        let pool = try await command("manage_proxy_pool", ["action": "import", "input": endpoint])
        guard let entry = (pool["entries"] as? [[String: Any]])?.first(where: { $0["endpoint"] as? String == endpoint }),
              let entryId = entry["id"] as? String else { throw SessionError(message: "代理池导入未找到条目") }
        let bound = try await command("apply_proxy_pool_entry", muse.merging(["entryId": entryId]) { _, new in new })
        try verify(bound["poolEntryId"] as? String == entryId, "代理池绑定")
        try await reject("apply_proxy_pool_entry", other.merging(["entryId": entryId]) { _, new in new }, "已绑定")
        _ = try await command("manage_proxy_pool", ["action": "remove", "entryId": entryId])
        let retained = try await command("muse_native_get_account_proxy", muse)
        try verify(retained["poolEntryId"] as? String == entryId, "删除池条目后账号保留出口")

        guard let rawUUID = muse["uuid"] as? String, let identifier = UUID(uuidString: rawUUID),
              let otherUUID = other["uuid"] as? String, let otherIdentifier = UUID(uuidString: otherUUID) else {
            throw SessionError(message: "模拟账号 UUID 缺失")
        }
        let store = DataStoreRegistry.store(for: identifier)
        let otherStore = DataStoreRegistry.store(for: otherIdentifier)
        for scheme in ["http", "https", "socks5"] {
            let target = muse.merging(["uri": "\(scheme)://127.0.0.1:1", "enabled": true]) { _, new in new }
            let result = try await command("muse_native_set_account_proxy", target)
            try verify(result["scheme"] as? String == scheme && (result["webview"] as? [String: Any])?["applied"] as? Bool == true,
                       "WebKit 代理安装 · " + scheme)
            // Use the same resolver used when creating a session or background page.
            try verify(AccountProxyResolver.apply(uuid: rawUUID, to: store) == nil &&
                       store.proxyConfigurations.count == 1 && store.proxyConfigurations.first?.allowFailover == false &&
                       otherStore.proxyConfigurations.isEmpty, "WebKit 代理禁止回退及账号隔离 · " + scheme)
            try await reject("measure_account_proxy", muse, "代理 HTTPS")
        }
        let authenticated = muse.merging([
            "uri": "socks5://127.0.0.1:1", "enabled": true,
            "username": "fixture-proxy", "password": "fixture-test-value",
        ]) { _, new in new }
        let saved = try await command("muse_native_set_account_proxy", authenticated)
        try verify(saved["credentialAvailable"] as? Bool == true && saved["password"] == nil, "Keychain 与脱敏回执")
        let persisted = try String(contentsOf: sessions.accountFile, encoding: .utf8)
        try verify(!persisted.contains("fixture-test-value"), "账号资料含明文口令")
        let timeout = ContinuousClock.now.advanced(by: .seconds(55))
        while onDiskCookieBytes() <= 64 && ContinuousClock.now < timeout {
            try await Task.sleep(for: .milliseconds(500))
        }
        try verify(onDiskCookieBytes() > 64, "WebKit Cookie 文件未写入（\(onDiskCookieBytes()) 字节）")
        return "代理与双域 Cookie 验证通过"
    }
}
#endif
