import UIKit
import CryptoKit
import Security

extension ManagerAccountFile {
    var storedProxyPool: [ManagerBackup.ProxyProfile] {
        (try? readStoredProxyPool()) ?? []
    }

    fileprivate func readStoredProxyPool() throws -> [ManagerBackup.ProxyProfile] {
        guard let rows = document["restoredProxyPool"] else { return [] }
        guard let data = try? JSONSerialization.data(withJSONObject: rows, options: [.fragmentsAllowed]),
              let pool = try? JSONDecoder().decode([ManagerBackup.ProxyProfile].self, from: data) else {
            throw SessionError(message: "本机备份代理池资料无法读取")
        }
        return pool
    }

    func backupPreview(_ backup: ManagerBackup, encrypted: String,
                       managedProxyProfiles: [ManagerBackup.ProxyProfile]) throws -> [String: Any] {
        let ids = Set(backup.accounts.map(\.uuid))
        let related = accounts.filter { ids.contains($0["uuid"] as? String ?? "") }
        let fields = ["uuid", "providerId", "alias", "group", "timezone", "language", "lastMuseThread", "proxy"]
        var hash = SHA256()
        hash.update(data: Data(encrypted.trimmingCharacters(in: .whitespacesAndNewlines).utf8))
        hash.update(data: try JSONSerialization.data(withJSONObject: related.map { row in
            fields.map { row[$0] ?? NSNull() }
        }, options: [.sortedKeys]))
        let localProxyPool = try readStoredProxyPool()
        let incoming = backup.proxyPool ?? []
        _ = try Self.mergeProxyPool(localProxyPool, with: incoming)
        if !incoming.isEmpty {
            for profile in incoming {
                if let current = managedProxyProfiles.first(where: { $0.id == profile.id }),
                   current.endpoint != profile.endpoint || current.requiresAuth != profile.requiresAuth {
                    throw SessionError(message: "备份代理标识与本机代理池配置冲突")
                }
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            hash.update(data: try encoder.encode(localProxyPool))
            hash.update(data: try encoder.encode(managedProxyProfiles))
        }

        var existing = 0
        var conflicts: [String] = []
        for profile in backup.accounts {
            guard let current = related.first(where: { $0["uuid"] as? String == profile.uuid }) else { continue }
            existing += 1
            if current["providerId"] as? String != profile.providerId {
                conflicts.append("\(profile.alias)（标识归属另一个服务）")
            } else if current["alias"] as? String != profile.alias || current["timezone"] as? String != profile.timezone ||
                        current["language"] as? String != profile.language || (backup.includesGroups && current["group"] as? String != profile.group) {
                conflicts.append(profile.alias)
            }
            if backup.includesProxyEndpoints && (profile.proxyEnabled == true || profile.proxyEndpoint != nil),
               ((current["proxy"] as? [String: Any])?["uri"] as? String).flatMap(ManagerBackup.safeEndpoint) != profile.proxyEndpoint {
                conflicts.append("\(profile.alias)（代理端点不同）")
            }
        }
        let credentials = (backup.credentials ?? []).compactMap { item -> [String: Any]? in
            guard let profile = backup.accounts.first(where: { $0.uuid == item.uuid }) else { return nil }
            return ["providerId": profile.providerId, "alias": profile.alias, "cookieCount": item.cookies.count,
                    "proxyPassword": item.proxy != nil, "willRestore": !related.contains { $0["uuid"] as? String == item.uuid }]
        }
        return ["added": backup.accounts.count - existing, "existing": existing, "conflicts": conflicts,
                "proxyPoolCount": (backup.proxyPool ?? []).count, "checksum": Data(hash.finalize()).base64EncodedString(),
                "credentials": credentials]
    }

    mutating func mergeBackup(_ backup: ManagerBackup, overwrite: Bool) throws {
        try requireConsistentAccounts()
        let pool = try Self.mergeProxyPool(readStoredProxyPool(), with: backup.proxyPool ?? [])
        let previousGroups = groups
        for profile in backup.accounts {
            let credential = backup.credentials?.first { $0.uuid == profile.uuid }
            if let index = accounts.firstIndex(where: { $0["uuid"] as? String == profile.uuid }) {
                guard accounts[index]["providerId"] as? String == profile.providerId else {
                    throw SessionError(message: "备份含归属冲突，未修改任何账号")
                }
                guard overwrite else { continue }
                var row = accounts[index]
                row["alias"] = profile.alias
                row["autoAlias"] = false
                row["timezone"] = profile.timezone
                row["language"] = profile.language
                if let thread = profile.lastMuseThread { row["lastMuseThread"] = thread }
                if backup.includesGroups { row["group"] = profile.group }
                if backup.includesProxyEndpoints, credential?.proxy == nil {
                    row["proxy"] = restoredProxy(profile, existing: row["proxy"] as? [String: Any])
                }
                accounts[index] = row
                continue
            }
            var row: [String: Any] = ["providerId": profile.providerId, "uuid": profile.uuid, "alias": profile.alias,
                                     "createdAtMs": profile.createdAtMs, "authState": "unknown"]
            if backup.includesGroups { row["group"] = profile.group }
            row["timezone"] = profile.timezone
            row["language"] = profile.language
            row["lastMuseThread"] = profile.lastMuseThread
            var route = backup.includesProxyEndpoints ? restoredProxy(profile, existing: nil) : nil
            if let proxy = credential?.proxy {
                guard route != nil else { throw SessionError(message: "缺少账号代理资料") }
                route?["username"] = proxy.username
                route?["credentialRef"] = "proxy-\(profile.uuid)"
            }
            row["proxy"] = route
            accounts.append(row)
        }
        let bindings = accounts.compactMap { ($0["proxy"] as? [String: Any])?["poolEntryId"] as? String }
        guard Set(bindings).count == bindings.count else {
            throw SessionError(message: "备份会让两个账号使用同一代理池条目，已保留原资料")
        }
        document["restoredProxyPool"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(pool))
        document["accountGroups"] = previousGroups
        document["accountGroups"] = groups
    }

    private static func mergeProxyPool(_ existing: [ManagerBackup.ProxyProfile],
                                       with incoming: [ManagerBackup.ProxyProfile]) throws -> [ManagerBackup.ProxyProfile] {
        var pool = existing
        for entry in incoming {
            if let previous = pool.first(where: { $0.id == entry.id }) {
                guard previous.endpoint == entry.endpoint, previous.requiresAuth == entry.requiresAuth else {
                    throw SessionError(message: "备份含已存在但资料不同的代理池标识")
                }
            } else {
                pool.append(entry)
            }
        }
        guard pool.count <= 256 else { throw SessionError(message: "恢复后的代理池元数据超过容量，原资料保留") }
        return pool
    }

    private func restoredProxy(_ profile: ManagerBackup.Profile, existing: [String: Any]?) -> [String: Any]? {
        guard profile.proxyEndpoint != nil || profile.proxyEnabled == true else { return existing }
        if var existing, let endpoint = profile.proxyEndpoint, let uri = existing["uri"] as? String,
           ManagerBackup.safeEndpoint(uri) == endpoint, !profile.proxyRequiresAuth || existing["credentialRef"] is String {
            existing["enabled"] = profile.proxyEnabled == true || existing["enabled"] as? Bool == true
            if let binding = profile.proxyPoolEntryId { existing["poolEntryId"] = binding.lowercased() }
            return existing
        }
        var result: [String: Any] = ["uri": profile.proxyEndpoint ?? "",
                                     "enabled": profile.proxyEnabled == true || existing?["enabled"] as? Bool == true]
        result["poolEntryId"] = profile.proxyPoolEntryId?.lowercased()
        if profile.proxyRequiresAuth { result["credentialRef"] = "proxy-restore-\(profile.uuid)" }
        return result
    }

    mutating func reserveBackupProfiles(_ keys: [[String: String]]) {
        document["pendingCleanup"] = pendingCleanup + keys
    }
}

extension ManagerSessions {
    func exportBackup(password: String, includeGroups: Bool, includeProxyEndpoints: Bool,
                      includeCredentials: Bool, expiryDays: Int) async throws -> Bool {
        let encrypted = try await encryptedBackup(password: password, includeGroups: includeGroups,
            includeProxyEndpoints: includeProxyEndpoints, includeCredentials: includeCredentials, expiryDays: expiryDays)
        return try await shareBackup(encrypted)
    }

    func startLanBackup(password: String) async throws -> [String: Any] {
        lanBackup.stop()
        let generation = lanBackup.generation
        let encrypted = try await encryptedBackup(password: password, includeGroups: true, includeProxyEndpoints: true,
            includeCredentials: false, expiryDays: 0, includePool: false)
        try Task.checkCancellation()
        guard lanBackup.generation == generation else { throw CancellationError() }
        return try lanBackup.start(encrypted: encrypted)
    }

    private func encryptedBackup(password: String, includeGroups: Bool, includeProxyEndpoints: Bool,
                                 includeCredentials: Bool, expiryDays: Int, includePool: Bool = true) async throws -> String {
        guard [0, 1, 7, 30].contains(expiryDays) else { throw SessionError(message: "备份有效期无效") }
        guard !includeCredentials || isManagerIdleForBackup else {
            throw SessionError(message: "请关闭会话并等待账号同步结束后再备份登录态")
        }
        let includeProxy = includeProxyEndpoints || includeCredentials
        let file = try ManagerAccountFile.load(accountFile)
        try file.requireConsistentAccounts()
        guard file.pendingCleanup.isEmpty else { throw SessionError(message: "请完成账号清理后再备份") }
        var pool: [ManagerBackup.ProxyProfile] = []
        if includeProxy && includePool {
            pool = try file.readStoredProxyPool()
            let proxyList = try ManagerProxyPool.load().view(restored: pool)
            guard let entries = proxyList["entries"] as? [[String: Any]] else {
                throw SessionError(message: "无法读取代理池备份资料")
            }
            for row in entries {
                guard let id = row["id"] as? String, let endpoint = row["endpoint"] as? String,
                      let needsAuth = row["requiresAuth"] as? Bool else {
                    throw SessionError(message: "代理池备份资料无效")
                }
                let profile = ManagerBackup.ProxyProfile(entryId: id, endpoint: endpoint, requiresAuth: needsAuth)
                if !pool.contains(where: { $0.id == profile.id }) { pool.append(profile) }
            }
        }
        let profiles = try file.accounts.map { row -> ManagerBackup.Profile in
            guard let uuid = row["uuid"] as? String, let provider = row["providerId"] as? String,
                  let alias = row["alias"] as? String, let created = row["createdAtMs"] as? NSNumber else {
                throw SessionError(message: "账号备份资料无效")
            }
            let route = includeProxy ? row["proxy"] as? [String: Any] : nil
            let endpoint = (route?["uri"] as? String).flatMap(ManagerBackup.safeEndpoint)
            let binding = (route?["poolEntryId"] as? String).flatMap { id in
                pool.contains { $0.id == id && $0.endpoint == endpoint } ? id : nil
            }
            return ManagerBackup.Profile(providerId: provider, uuid: uuid, alias: alias,
                group: includeGroups ? row["group"] as? String : nil, timezone: row["timezone"] as? String,
                language: row["language"] as? String, lastMuseThread: row["lastMuseThread"] as? String,
                createdAtMs: created.uint64Value, proxyEndpoint: endpoint,
                proxyRequiresAuth: route?["credentialRef"] is String, proxyEnabled: route?["enabled"] as? Bool,
                proxyPoolEntryId: binding)
        }
        var secrets: [ManagerBackup.Credential] = []
        if includeCredentials {
            guard isManagerIdleForBackup else { throw SessionError(message: "账号正在同步，请稍后重试") }
            let ids = profiles.map(\.uuid)
            for id in ids { try beginProfileWork(id) }
            defer { for id in ids { endProfileWork(id) } }
            for (profile, row) in zip(profiles, file.accounts) {
                let args: [String: Any] = ["uuid": profile.uuid, "provider": profile.providerId]
                var cookies: [ManagerCookieCodec.Entry] = []
                if (row["authState"] ?? row["auth_state"]) as? String != "logged_out" {
                    let info = try await cookieProfile(args.merging(["inspect": true]) { _, value in value })
                    if (info["count"] as? Int ?? 0) > 0 {
                        let result = try await cookieProfile(args)
                        guard let raw = result["cookieExportJson"] as? String else {
                            throw SessionError(message: "无法读取账号 Cookie")
                        }
                        let (text, _, _) = try ManagerCookieCodec.prepareExport(raw, provider: profile.providerId)
                        cookies = try ManagerCookieCodec.parse(text, provider: profile.providerId)
                    }
                }
                var proxy: ManagerBackup.ProxySecret?
                if profile.proxyRequiresAuth, let route = row["proxy"] as? [String: Any] {
                    let user = (route["uri"] as? String).flatMap { URLComponents(string: $0)?.user } ?? route["username"] as? String
                    guard let user, !user.isEmpty, let reference = route["credentialRef"] as? String,
                          let password = AccountProxyKeychain.read(account: reference), !password.isEmpty else {
                        throw SessionError(message: "钥匙串无代理密码，请检查账号代理设置")
                    }
                    proxy = .init(username: user, password: password)
                }
                if !cookies.isEmpty || proxy != nil {
                    secrets.append(.init(uuid: profile.uuid, cookies: cookies, proxy: proxy))
                }
            }
        }
        let expiry = expiryDays == 0 ? nil : UInt64((Date.now.timeIntervalSince1970 + Double(expiryDays) * 86_400) * 1000)
        let backup = ManagerBackup(accounts: profiles, includesGroups: includeGroups, includesProxyEndpoints: includeProxy,
                                   proxyPool: pool, expiresAtMs: expiry, credentials: secrets)
        return try await Task.detached(priority: .userInitiated) {
            let checked = try backup.validated(now: .now, hasCredentialHeader: true)
            return try ManagerBackupCodec.encrypt(checked, password: password)
        }.value
    }

    func backupPreview(encrypted: String, password: String) async throws -> [String: Any] {
        let trace = DiagnosticTrace()
        defer { finishIncompleteBackupTrace(trace) }
        trace.start(.backupPreviewDecode)
        let backup = try await Task.detached(priority: .userInitiated) {
            try ManagerBackupCodec.decrypt(encrypted, password: password)
        }.value
        try Task.checkCancellation()
        trace.start(.backupPreviewPlan)
        let profiles = try managedProxyProfiles(for: backup)
        let preview = try ManagerAccountFile.load(accountFile).backupPreview(backup, encrypted: encrypted, managedProxyProfiles: profiles)
        trace.finish(.succeeded)
        return preview
    }

    func restoreBackup(encrypted: String, password: String, checksum: String,
                       overwrite: Bool, confirmedCredentials: Bool) async throws -> [String: Any] {
        let trace = DiagnosticTrace()
        defer { finishIncompleteBackupTrace(trace) }
        trace.start(.backupRestoreDecode)
        let backup = try await Task.detached(priority: .userInitiated) {
            try ManagerBackupCodec.decrypt(encrypted, password: password)
        }.value
        try Task.checkCancellation()
        trace.start(.backupRestorePlan)
        let credentials = backup.credentials ?? []
        guard credentials.isEmpty || confirmedCredentials else {
            throw SessionError(message: "请从文件重新预览并确认本次凭据恢复范围")
        }
        var staged: [ManagerBackup.Credential] = []
        let keys = Dictionary(uniqueKeysWithValues: backup.accounts.map { ($0.uuid, $0.providerId) })
        let apply: (inout ManagerAccountFile) throws -> Void = { file in
            let profiles = try self.managedProxyProfiles(for: backup)
            guard try file.backupPreview(backup, encrypted: encrypted, managedProxyProfiles: profiles)["checksum"] as? String == checksum else {
                throw SessionError(message: "账号数据已变化，请重新预览")
            }
            try file.mergeBackup(backup, overwrite: overwrite)
        }
        guard isManagerIdleForBackup else {
            throw SessionError(message: "请关闭会话并等待账号同步结束后再恢复")
        }
        try ManagerSnapshot.editFile(accountFile) { file in
            guard file.pendingCleanup.isEmpty else {
                throw SessionError(message: "请完成账号清理后再恢复")
            }
            staged = credentials.filter { file.canClean($0.uuid) && (!$0.cookies.isEmpty || $0.proxy != nil) }
            var prepared = file
            try apply(&prepared)
            if staged.isEmpty {
                trace.start(.backupRestoreCommit)
                file = prepared
                return
            }
            guard staged.allSatisfy({ !DataStoreRegistry.contains($0.uuid) && proxySecretsAbsent(uuid: $0.uuid) }) else {
                throw SessionError(message: "本机已有未关联的独立会话资料，已停止恢复以保留原资料")
            }
            file.reserveBackupProfiles(staged.compactMap { item in
                keys[item.uuid].map { ["providerId": $0, "uuid": item.uuid] }
            })
        }

        if !staged.isEmpty {
            trace.start(.backupRestoreCredentials)
            for item in staged { try beginProfileWork(item.uuid) }
            do {
                for item in staged {
                    try Task.checkCancellation()
                    if let proxy = item.proxy { try putProxySecret(proxy.password, uuid: item.uuid) }
                    if !item.cookies.isEmpty, let provider = keys[item.uuid] {
                        let reply = try await cookieProfile(["provider": provider, "uuid": item.uuid,
                            "cookies": try ManagerCookieCodec.rows(item.cookies)])
                        guard reply["count"] as? Int == item.cookies.count else {
                            throw SessionError(message: "Cookie 写入未核对")
                        }
                    }
                }
                try Task.checkCancellation()
                trace.start(.backupRestoreCommit)
                try ManagerSnapshot.editFile(accountFile) { file in
                    try apply(&file)
                    for item in staged { file.finishRemoval(id: item.uuid) }
                }
            } catch {
                for item in staged { endProfileWork(item.uuid) }
                finishIncompleteBackupTrace(trace)
                trace.start(.backupRestoreRollback)
                do {
                    try await resumePendingCleanup()
                    let pending = try ManagerAccountFile.load(accountFile).pendingCleanup
                    let reserved = Set(staged.map(\.uuid))
                    if pending.contains(where: { $0["uuid"].map(reserved.contains) == true }) {
                        trace.finish(.failed, code: .backupRollbackUnverified)
                    } else {
                        trace.finish(.succeeded)
                    }
                } catch {
                    trace.finish(.failed, code: .backupRollbackUnverified)
                }
                throw error
            }
            for item in staged { endProfileWork(item.uuid) }
        }
        trace.start(.backupRestoreReadback)
        publishAccountChanges()
        let result = try ManagerSnapshot.load(from: accountFile).payload
        trace.finish(.succeeded)
        return result
    }

    private func finishIncompleteBackupTrace(_ trace: DiagnosticTrace) {
        if Task.isCancelled { trace.finish(.cancelled) }
        else { trace.finish(.failed, code: .backupOperationFailed) }
    }

    private func managedProxyProfiles(for backup: ManagerBackup) throws -> [ManagerBackup.ProxyProfile] {
        let ids = Set((backup.proxyPool ?? []).map(\.id))
        guard !ids.isEmpty else { return [] }
        return try ManagerProxyPool.load().backupProfiles(matching: ids)
    }

    private func proxySecretsAbsent(uuid: String) -> Bool {
        ["proxy-\(uuid)", "proxy-restore-\(uuid)"].allSatisfy { reference in
            let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: AccountProxyKeychain.service, kSecAttrAccount as String: reference]
            return SecItemCopyMatching(query as CFDictionary, nil) == errSecItemNotFound
        }
    }

    private func putProxySecret(_ password: String, uuid: String) throws {
        let reference = "proxy-\(uuid)"
        let attributes: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: AccountProxyKeychain.service, kSecAttrAccount as String: reference,
            kSecValueData as String: Data(password.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        // A newly reserved UUID must not overwrite an existing Keychain item.
        guard SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess else {
            throw SessionError(message: "无法写入账号代理钥匙串")
        }
        guard try ManagerKeychain.get(reference) == password else {
            throw SessionError(message: "账号代理钥匙串未通过读回核对")
        }
    }
}
