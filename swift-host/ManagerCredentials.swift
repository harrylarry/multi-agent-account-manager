import UIKit
import WebKit
import Network

extension ManagerSessions {
    func credentials(_ command: String, args: [String: Any]) async throws -> Any {
        switch command {
        case "preview_account_cookies":
            guard let raw = args["raw"] as? String, let provider = args["providerId"] as? String else {
                throw SessionError(message: "Cookie 格式或属性无效")
            }
            return try ManagerCookieCodec.preview(raw, provider: provider)
        case "inspect_account_cookies", "transfer_account_cookies":
            return try await transferCookies(command, request: args)
        case "muse_native_get_account_proxy":
            let file = try ManagerAccountFile.load(accountFile)
            let key = try accountKey(args, in: file)
            return proxyView(file.accounts[key.index]["proxy"] as? [String: Any]) as Any? ?? NSNull()
        case "muse_native_set_account_proxy", "muse_native_clear_account_proxy", "apply_proxy_pool_entry":
            return try changeProxy(command, request: args)
        case "manage_proxy_pool":
            return try await manageProxyPool(args)
        case "proxy_pool_entry_credentials":
            guard let raw = args["entryId"] as? String, let id = UUID(uuidString: raw)?.uuidString.lowercased() else {
                throw SessionError(message: "代理标识无效")
            }
            let file = try ManagerAccountFile.load(accountFile)
            let entry = try ManagerProxyPool.load().selected(id, restored: file.storedProxyPool)
            if args["copy"] as? Bool == true {
                UIPasteboard.general.setItems([["public.utf8-plain-text": entry.normalized]], options: [
                    .localOnly: true, .expirationDate: Date().addingTimeInterval(60),
                ])
                return NSNull()
            }
            return ["username": entry.username as Any? ?? NSNull(), "password": entry.password as Any? ?? NSNull()]
        case "measure_proxy_pool_entry":
            guard let raw = args["entryId"] as? String, let id = UUID(uuidString: raw)?.uuidString.lowercased(),
                  let provider = args["providerId"] as? String else {
                throw SessionError(message: "代理或服务标识无效")
            }
            let file = try ManagerAccountFile.load(accountFile)
            let entry = try ManagerProxyPool.load().selected(id, restored: file.storedProxyPool)
            guard let endpoint = URLComponents(string: entry.address), let scheme = endpoint.scheme,
                  let host = endpoint.host, let port = endpoint.port.flatMap(UInt16.init(exactly:)) else {
                throw SessionError(message: "代理格式或认证信息无效")
            }
            let proxy = AccountProxyConfig(scheme: scheme, host: host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")),
                port: port, username: entry.username, enabled: true)
            guard let route = AccountProxyApplier.buildConfiguration(cfg: proxy, password: entry.password).0 else {
                throw SessionError(message: "代理格式或认证信息无效")
            }
            return try await ManagerProxyMeasurement.run(route: route, provider: provider,
                inspect: args["inspectExit"] as? Bool == true, cancellation: QueryCancellation())
        case "measure_account_proxy":
            let file = try ManagerAccountFile.load(accountFile)
            let account = try accountKey(args, in: file)
            try requireIdleProfile(account.uuid)
            let spec = try file.openSession(provider: account.provider, id: account.uuid)
            guard let binding = spec["proxy"] as? [String: Any] else { throw SessionError(message: "该账号尚未启用代理") }
            let proxy = try JSONDecoder().decode(AccountProxyConfig.self, from: JSONSerialization.data(withJSONObject: binding))
            guard let route = AccountProxyApplier.buildConfiguration(cfg: proxy, uuid: account.uuid).0 else {
                throw SessionError(message: "账号代理配置或凭据不可用，已阻止直连")
            }
            return try await measureAccountProxy(route, provider: account.provider, uuid: account.uuid)
        default:
            throw SessionError(message: "无效的代理或 Cookie 操作。")
        }
    }

    private func accountKey(_ args: [String: Any], in file: ManagerAccountFile) throws -> (index: Int, uuid: String, provider: String) {
        try file.requireConsistentAccounts()
        guard let provider = args["providerId"] as? String, let raw = args["uuid"] as? String,
              let uuid = UUID(uuidString: raw)?.uuidString.lowercased() else {
            throw SessionError(message: "账号或服务标识无效。")
        }
        return (try file.index(provider: provider, id: uuid), uuid, provider)
    }

    private func manageProxyPool(_ args: [String: Any]) async throws -> [String: Any] {
        let action = args["action"] as? String
        let id = (args["entryId"] as? String).flatMap(UUID.init(uuidString:))?.uuidString.lowercased()
        let input = args["input"] as? String ?? ""
        var file = try ManagerAccountFile.load(accountFile)
        var pool = try ManagerProxyPool.load()
        if action == "list" { return try pool.view(restored: file.storedProxyPool) }
        guard !proxyPoolUpdating else { throw SessionError(message: "代理池正在更新，请稍后再试") }
        proxyPoolUpdating = true
        defer { proxyPoolUpdating = false }
        let bound = Set(file.accounts.compactMap { ($0["proxy"] as? [String: Any])?["poolEntryId"] as? String })
        let removed = Set(pool.entries.map(\.id)).intersection(bound)
        var changed = true
        switch action {
        case "import": try pool.importEntries(input)
        case "edit":
            guard let id else { throw SessionError(message: "缺少代理标识") }
            try pool.edit(id, input: input)
        case "subscribe": try await pool.subscribe(input)
        case "refresh": changed = try await pool.refresh(id)
        case "remove":
            guard let id else { throw SessionError(message: "缺少代理标识") }
            if file.storedProxyPool.contains(where: { $0.id == id }) {
                try ManagerSnapshot.editFile(accountFile) { current in
                    let restored = current.storedProxyPool.filter { $0.id != id }
                    current.document["restoredProxyPool"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(restored))
                }
                changed = false
            } else {
                pool.remove(id)
            }
        default: throw SessionError(message: "未知代理池操作")
        }
        if changed { try pool.save() }
        file = try ManagerAccountFile.load(accountFile)
        let missing = removed.subtracting(pool.entries.map(\.id)).count
        if missing > 0 { proxyPoolChanged(missing: missing) }
        return try pool.view(restored: file.storedProxyPool)
    }

    func refreshForegroundProxySubscriptions() async -> Bool {
        guard !proxyPoolUpdating, !Task.isCancelled else { return false }
        proxyPoolUpdating = true
        defer { proxyPoolUpdating = false }
        let trace = UUID()
        let recorder = DiagnosticRecorder.shared
        do {
            var pool = try ManagerProxyPool.load()
            let originalIDs = Set(pool.entries.map(\.id))
            let result = try await pool.refreshDue(now: UInt64(Date.now.timeIntervalSince1970))
            try Task.checkCancellation()
            if result.updated > 0 {
                let removed = originalIDs.subtracting(pool.entries.map(\.id))
                var missing = 0
                if !removed.isEmpty {
                    let latest = try ManagerAccountFile.load(accountFile)
                    let bound = latest.accounts.compactMap { ($0["proxy"] as? [String: Any])?["poolEntryId"] as? String }
                    missing = removed.intersection(bound).count
                }
                try pool.save()
                if missing > 0 { proxyPoolChanged(missing: missing) }
                recorder.record(.proxySubscriptionRefresh, .succeeded, traceID: trace)
            }
            if result.failed > 0 {
                recorder.record(.proxySubscriptionRefresh, .failed, traceID: trace, code: .operationFailed)
            }
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return false }
            recorder.record(.proxySubscriptionRefresh, .failed, traceID: trace, code: .operationFailed)
        }
        return true
    }

    private func proxyView(_ setting: [String: Any]?) -> [String: Any]? {
        guard let setting else { return nil }
        let endpoint = (setting["uri"] as? String).flatMap(ManagerBackup.safeEndpoint)
        let ref = setting["credentialRef"] as? String
        let available = ref.map { reference in (try? ManagerKeychain.get(reference))?.isEmpty == false }
        return ["poolEntryId": setting["poolEntryId"] ?? NSNull(), "enabled": setting["enabled"] as? Bool ?? true,
            "display": endpoint ?? "（代理 URI 格式无效）", "scheme": endpoint.flatMap { URLComponents(string: $0)?.scheme } as Any? ?? NSNull(),
            "hasCredentials": ref != nil, "credentialAvailable": available as Any? ?? NSNull(), "webview": NSNull()]
    }

    private func changeProxy(_ command: String, request: [String: Any]) throws -> Any {
        let file = try ManagerAccountFile.load(accountFile)
        let key = try accountKey(request, in: file)
        let uuid = key.uuid
        try requireIdleProfile(uuid)
        var setting: [String: Any]?
        var config: AccountProxyConfig?
        var password: String?
        if command != "muse_native_clear_account_proxy" {
            let poolBinding = command == "apply_proxy_pool_entry"
            let entryID = (request["entryId"] as? String).flatMap(UUID.init(uuidString:))?.uuidString.lowercased()
            let route: ManagerProxyEndpoint
            let username: String?
            let enabled: Bool
            if poolBinding {
                guard let entryID else { throw SessionError(message: "缺少代理标识") }
                guard !file.accounts.contains(where: { row in row["uuid"] as? String != uuid &&
                    (row["proxy"] as? [String: Any])?["poolEntryId"] as? String == entryID }) else {
                    throw SessionError(message: "该池条目已绑定另一个账号，请选择其他代理")
                }
                route = try ManagerProxyPool.load().selected(entryID, restored: file.storedProxyPool)
                username = route.username
                password = route.password
                enabled = true
            } else {
                guard let uri = request["uri"] as? String, let flag = request["enabled"] as? Bool else {
                    throw SessionError(message: "无效的代理配置")
                }
                route = try ManagerProxyEndpoint(uri.trimmingCharacters(in: .whitespacesAndNewlines), requirePassword: false)
                guard route.password == nil else {
                    throw SessionError(message: "代理 URI 不得包含明文密码")
                }
                let user = (request["username"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                username = route.username ?? user.flatMap { $0.isEmpty ? nil : $0 }
                password = request["password"] as? String
                enabled = flag
            }
            guard username == nil || password?.isEmpty == false else {
                throw SessionError(message: "启用了代理认证，但没有提供代理密码")
            }
            let ref = username.map { _ in "proxy-\(uuid)" }
            var data: [String: Any] = ["uri": route.address, "enabled": enabled]
            data["username"] = username
            data["credentialRef"] = ref
            if poolBinding { data["poolEntryId"] = entryID }
            setting = data
            if enabled, let parts = URLComponents(string: route.address), let host = parts.host,
               let port = parts.port.flatMap({ UInt16(exactly: $0) }), let scheme = parts.scheme {
                config = AccountProxyConfig(scheme: scheme, host: host, port: port, username: username,
                                            enabled: true, credentialRef: ref)
            }
            if enabled && config == nil { throw SessionError(message: "代理地址无效") }
        }
        let coordinator = AccountSessionCoordinator.shared
        let quarantine = coordinator.quarantine(uuid: uuid, reason: "代理配置正在变更，当前会话已停止出站（请重新打开该账号）")
        guard quarantine.engaged else {
            throw SessionError(message: "无法隔离当前 WebView 出站，已拒绝修改代理。")
        }
        cancelAccountWork(uuid)
        let reference = setting?["credentialRef"] as? String
        let defaultReference = "proxy-\(uuid)"
        let previous = try reference.flatMap { try ManagerKeychain.get($0) }
        if let reference, let password { try ManagerKeychain.set(reference, password) }
        do {
            try ManagerSnapshot.editFile(accountFile) { current in
                let index = try accountKey(request, in: current).index
                current.accounts[index]["proxy"] = setting
            }
        } catch {
            if let reference {
                if let previous { try ManagerKeychain.set(reference, previous) }
                else { try ManagerKeychain.delete(reference) }
            }
            throw error
        }
        if reference == nil { try ManagerKeychain.delete(defaultReference) }
        let old = (file.accounts[key.index]["proxy"] as? [String: Any])?["credentialRef"] as? String
        if old == "proxy-restore-\(uuid)", old != reference, let old { try ManagerKeychain.delete(old) }
        _ = coordinator.setAccountProxy(uuid: uuid, config: config)
        guard let identifier = UUID(uuidString: uuid) else { throw SessionError(message: "账号 UUID 无效。") }
        let store = DataStoreRegistry.store(for: identifier)
        let failure = AccountProxyResolver.apply(uuid: uuid, to: store)
        if let failure { _ = coordinator.quarantine(uuid: uuid, reason: failure) }
        let response: [String: Any] = ["applied": failure == nil, "sessionOpen": quarantine.sessionOpen,
            "quarantined": failure != nil, "reason": failure as Any? ?? NSNull()]
        publishAccountChanges()
        guard var view = proxyView(setting) else { return response }
        view["webview"] = response
        return view
    }

    func parsedCookies(provider: String, raw: String) throws -> [[String: Any]] {
        try ManagerCookieCodec.rows(ManagerCookieCodec.parse(raw, provider: provider))
    }

    func cookieProfile(_ args: [String: Any]) async throws -> [String: Any] {
        let data = try JSONSerialization.data(withJSONObject: args)
        let input = try JSONDecoder().decode(TransferProfileCookiesArgs.self, from: data)
        return try await AccountCookieTransfer.run(input)
    }

    private func transferCookies(_ command: String, request: [String: Any]) async throws -> [String: Any] {
        let file = try ManagerAccountFile.load(accountFile)
        let account = try accountKey(request, in: file)
        let provider = account.provider
        let uuid = account.uuid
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
        let (text, count, skipped) = try ManagerCookieCodec.prepareExport(raw, provider: provider)
        _ = try await cookieProfile([
            "uuid": uuid, "provider": provider, "clipboardText": text, "clipboardCount": count,
            "clipboardSeconds": seconds,
        ])
        return ["count": count, "skipped": skipped]
    }
}
