import UIKit
import WebKit

extension ManagerSessions {
    func credentials(_ command: String, args: [String: Any]) async throws -> Any {
        var request = args
        switch command {
        case "preview_account_cookies":
            request["kind"] = "preview_cookies"
            return try ManagerSnapshot.session(request, file: accountFile)
        case "inspect_account_cookies", "transfer_account_cookies":
            return try await transferCookies(command, request: args)
        case "muse_native_get_account_proxy":
            request["kind"] = "get_proxy"
            return try ManagerSnapshot.session(request, file: accountFile)["view"] ?? NSNull()
        case "muse_native_set_account_proxy", "muse_native_clear_account_proxy", "apply_proxy_pool_entry":
            return try changeProxy(command, request: args)
        case "manage_proxy_pool":
            request["kind"] = "manage_pool"
            let result = try await runQuery(request, cookies: [])
            if let missing = result["missing"] as? Int, missing > 0 {
                proxyPoolChanged(missing: missing)
            }
            return result["view"] ?? NSNull()
        case "proxy_pool_entry_credentials":
            request["kind"] = "pool_credentials"
            let result = try await runQuery(request, cookies: [])
            if args["copy"] as? Bool == true {
                guard let text = result["clipboardText"] as? String else {
                    throw SessionError(message: "无法读取代理池条目。")
                }
                UIPasteboard.general.setItems([["public.utf8-plain-text": text]], options: [
                    .localOnly: true, .expirationDate: Date().addingTimeInterval(60),
                ])
                return NSNull()
            }
            return result
        case "measure_proxy_pool_entry":
            request["kind"] = "measure_entry"
            return try await runQuery(request, cookies: [])
        case "measure_account_proxy":
            request["kind"] = "measure_account"
            guard let uuid = args["uuid"] as? String else { throw SessionError(message: "账号 UUID 无效。") }
            try requireIdleProfile(uuid.lowercased())
            return try await runQuery(request, cookies: [], uuid: uuid)
        default:
            throw SessionError(message: "无效的代理或 Cookie 操作。")
        }
    }

    private func changeProxy(_ command: String, request: [String: Any]) throws -> Any {
        var action = request
        action.removeValue(forKey: "validateOnly")
        action["kind"] = "cookie_profile"
        let account = try ManagerSnapshot.session(action, file: accountFile)
        guard let uuid = account["uuid"] as? String, let identifier = UUID(uuidString: uuid) else {
            throw SessionError(message: "账号 UUID 无效。")
        }
        try requireIdleProfile(uuid)
        action["kind"] = switch command {
        case "muse_native_set_account_proxy": "set_proxy"
        case "muse_native_clear_account_proxy": "clear_proxy"
        default: "apply_pool"
        }
        var validate = action
        validate["validateOnly"] = true
        _ = try ManagerSnapshot.session(validate, file: accountFile)
        let coordinator = AccountSessionCoordinator.shared
        let quarantine = coordinator.quarantine(
            uuid: uuid, reason: "代理配置正在变更，当前会话已停止出站（请重新打开该账号）"
        )
        guard quarantine.engaged else {
            throw SessionError(message: "无法隔离当前 WebView 出站，已拒绝修改代理。")
        }
        cancelAccountWork(uuid)
        let result = try ManagerSnapshot.session(action, file: accountFile)
        let config = try (result["config"] as? [String: Any]).map { row in
            try JSONDecoder().decode(AccountProxyConfig.self, from: JSONSerialization.data(withJSONObject: row))
        }
        _ = coordinator.setAccountProxy(uuid: uuid, config: config)
        let store = WKWebsiteDataStore(forIdentifier: identifier)
        let failure = AccountProxyResolver.apply(uuid: uuid, to: store)
        if let failure { _ = coordinator.quarantine(uuid: uuid, reason: failure) }
        let response: [String: Any] = [
            "applied": failure == nil, "sessionOpen": quarantine.sessionOpen,
            "quarantined": failure != nil, "reason": failure as Any? ?? NSNull(),
        ]
        publishAccountChanges()
        guard var view = result["view"] as? [String: Any] else { return response }
        view["webview"] = response
        return view
    }

    func parsedCookies(provider: String, raw: String) throws -> [[String: Any]] {
        let parsed = try ManagerSnapshot.session(["kind": "parse_cookies", "providerId": provider, "raw": raw], file: accountFile)
        guard let cookies = parsed["cookies"] as? [[String: Any]], !cookies.isEmpty else {
            throw SessionError(message: "没有可导入的 Cookie。")
        }
        return cookies
    }

    func cookieProfile(_ args: [String: Any]) async throws -> [String: Any] {
        let data = try JSONSerialization.data(withJSONObject: args)
        let input = try JSONDecoder().decode(TransferProfileCookiesArgs.self, from: data)
        return try await AccountCookieTransfer.run(input)
    }

    private func transferCookies(_ command: String, request: [String: Any]) async throws -> [String: Any] {
        guard let provider = request["providerId"] as? String else { throw SessionError(message: "服务标识无效。") }
        var check = request
        check.removeValue(forKey: "raw")
        check["kind"] = "cookie_profile"
        let account = try ManagerSnapshot.session(check, file: accountFile)
        guard let uuid = account["uuid"] as? String else { throw SessionError(message: "账号 UUID 无效。") }
        let inspect = command == "inspect_account_cookies"
        let seconds = request["clipboardSeconds"] as? Int ?? 60
        guard [30, 60, 300].contains(seconds) else { throw SessionError(message: "不支持的剪贴板保留时间") }
        try beginProfileWork(uuid)
        defer { endProfileWork(uuid) }
        var input: [String: Any] = ["uuid": uuid, "provider": provider, "inspect": inspect]
        if let raw = request["raw"] as? String, !inspect {
            input["cookies"] = try parsedCookies(provider: provider, raw: raw)
            cancelAccountWork(uuid)
        }
        var response = try await cookieProfile(input)
        if inspect { return response }
        if input["cookies"] != nil {
            response["skipped"] = 0
            return response
        }
        guard let raw = response["cookieExportJson"] as? String else {
            throw SessionError(message: "无法读取 Cookie 导出数据")
        }
        let prepared = try ManagerSnapshot.session(["kind": "prepare_cookie_export", "providerId": provider, "raw": raw], file: accountFile)
        guard let text = prepared["clipboardText"] as? String, let count = prepared["count"] as? Int else {
            throw SessionError(message: "无法读取 Cookie 导出格式")
        }
        _ = try await cookieProfile([
            "uuid": uuid, "provider": provider, "clipboardText": text, "clipboardCount": count,
            "clipboardSeconds": seconds,
        ])
        return ["count": count, "skipped": prepared["skipped"] ?? 0]
    }
}
