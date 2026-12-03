import Foundation
import WebKit

enum AcceptanceLocalSafety {
    static func plan() throws -> AcceptancePlan {
        let cases = [
            AcceptanceCase(id: "DH-SEND-LEDGER-01", feature: "DH-SEND-LEDGER", issue: 43, version: 1,
                kind: .local, operation: { context in
                    try await checkLedger(context)
                }, cleanup: { context in try removeFixture(context) }),
            AcceptanceCase(id: "DH-ROOM-CLEANUP-LOCAL-01", feature: "DH-SEND-LEDGER", issue: 44, version: 1,
                kind: .local, operation: { context in try await checkRetiredRoomMigration(context) },
                cleanup: { context in try removeFixture(context) }),
            AcceptanceCase(id: "DH-RECONCILE-MATCH-01", feature: "DH-RECONCILE", issue: 43, version: 1,
                kind: .local, operation: { _ in checkReconciliation() }),
            AcceptanceCase(id: "DH-BACKUP-CODEC-01", feature: "DH-BACKUP", issue: 41, version: 1,
                kind: .local, operation: { _ in try checkBackup() }),
            AcceptanceCase(id: "DH-BACKUP-RESTORE-LOCAL-01", feature: "DH-BACKUP", issue: 41, version: 1,
                kind: .local, dependencies: ["DH-BACKUP-CODEC-01"],
                operation: { context in try await checkBackupRestore(context) },
                cleanup: { context in try removeFixture(context) }),
            AcceptanceCase(id: "DH-ACCOUNT-ROUTING-01", feature: "DH-ACCOUNT-ISOLATION", issue: 41, version: 1,
                kind: .local, operation: { context in try checkAccountRouting(context) },
                cleanup: { context in try removeFixture(context) }),
            AcceptanceCase(id: "DH-COOKIE-TRANSFER-LOCAL-01", feature: "DH-COOKIE", issue: 41, version: 2,
                kind: .local, timeout: .seconds(90), operation: { context in try await checkCookieTransfer(context) }),
        ]
        return AcceptancePlan(scenario: .localOnly, catalog: try AcceptanceCatalog(cases), selected: Set(cases.map(\.id)))
    }

    private static func fixtureDirectory(_ context: AcceptanceContext) -> URL {
        FileManager.default.temporaryDirectory.appending(path: "diehao-acceptance-\(context.traceID.uuidString)")
    }

    @MainActor
    private static func checkCookieTransfer(_ context: AcceptanceContext) async throws -> AcceptanceVerdict {
        let probe = DiagnosticProbe(accountID: nil, context: context)
        let primary = WKWebsiteDataStore.nonPersistent()
        let other = WKWebsiteDataStore.nonPersistent()
        let original = ["muse.ai": "fixture-muse", "meta.com": "fixture-meta"]
        let entries = original.sorted { $0.key < $1.key }.map { domain, value in
            ManagerCookieCodec.Entry(name: "fixture", value: value, domain: domain,
                                     path: "/", secure: true, httpOnly: false)
        }

        func transfer(in store: WKWebsiteDataStore, entries: [ManagerCookieCodec.Entry]? = nil,
                      inspect: Bool = false, dropFirstCookieAfterWrite: Bool = false) async throws -> [String: Any] {
            var arguments: [String: Any] = ["uuid": context.traceID.uuidString, "provider": "muse", "inspect": inspect]
            if let entries { arguments["cookies"] = try ManagerCookieCodec.rows(entries) }
            let data = try JSONSerialization.data(withJSONObject: arguments)
            let input = try JSONDecoder().decode(TransferProfileCookiesArgs.self, from: data)
            return try await AccountCookieTransfer.runInEphemeralStore(input, store: store,
                dropFirstCookieAfterWrite: dropFirstCookieAfterWrite)
        }

        let written = try await probe.step(.cookieFixtureWrite, validates: { $0 == entries.count }) {
            try await transfer(in: primary, entries: entries)["count"] as? Int
        }
        guard written == entries.count else { return .init(.fail, .assertion) }

        let replacing = ManagerCookieCodec.Entry(name: "fixture", value: "fixture-replacement", domain: "muse.ai",
                                                  path: "/", secure: true, httpOnly: false)
        let foreign = ManagerCookieCodec.Entry(name: "fixture", value: "fixture-foreign", domain: "example.invalid",
                                                path: "/", secure: true, httpOnly: false)
        let rejected = try await probe.step(.cookieFixtureScopeRejection, validates: { $0 }) {
            do { _ = try await transfer(in: primary, entries: [replacing, foreign]); return false }
            catch AccountCookieTransfer.Rejection.domainOutsideProvider { return true }
        }
        let newCookie = ManagerCookieCodec.Entry(name: "fixture-new", value: "fixture-added", domain: "meta.com",
                                                 path: "/", secure: true, httpOnly: false)
        let restored = try await probe.step(.cookieFixtureRollback, validates: { $0 }) {
            do {
                _ = try await transfer(in: primary, entries: [replacing, newCookie], dropFirstCookieAfterWrite: true)
                return false
            } catch AccountCookieTransfer.Rejection.writeReadbackMismatch(let restored, let observed) {
                return restored && observed
            }
        }
        let preserved = try await probe.step(.cookieFixtureReadback, validates: { $0 }) {
            let result = try await transfer(in: primary)
            guard let raw = result["cookieExportJson"] as? String else { return false }
            let cookies = try ManagerCookieCodec.parse(raw, provider: "muse")
            return cookies.count == original.count && cookies.allSatisfy {
                let domain = $0.domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
                return $0.name == "fixture" && $0.path == "/" && $0.secure && original[domain] == $0.value
            }
        }
        let isolated = try await probe.step(.cookieFixtureIsolation, validates: { $0 == 0 }) {
            try await transfer(in: other, inspect: true)["count"] as? Int
        }
        return verdict(rejected && restored && preserved && isolated == 0)
    }

    private static func removeFixture(_ context: AcceptanceContext) throws {
        do { try FileManager.default.removeItem(at: fixtureDirectory(context)) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { return }
    }

    @MainActor
    private static func checkLedger(_ context: AcceptanceContext) throws -> AcceptanceVerdict {
        let accountFile = fixtureDirectory(context).appending(path: "accounts.json")
        let account = UUID().uuidString
        let other = UUID().uuidString
        let conversation = UUID().uuidString
        let sample = "acceptance fixture"
        let original = ManagerSendLedger(accountFile: accountFile)
        let entry = try original.begin(account: account, kind: .muse, text: sample, conversation: conversation)
        try original.transition(entry.sendID, to: .inFlight)
        let restored = ManagerSendLedger(accountFile: accountFile)
        guard !restored.unavailable,
              restored.pending(account: account, kind: .muse, text: sample)?.sendID == entry.sendID,
              restored.pending(account: other, kind: .muse, text: sample) == nil,
              rejects({ try restored.begin(account: account, kind: .muse, text: sample, conversation: conversation) })
        else { return .init(.fail, .assertion) }
        let isolated = try restored.begin(account: other, kind: .muse, text: sample, conversation: conversation)
        try restored.transition(isolated.sendID, to: .failed, failure: .cancelled)
        let reopened = ManagerSendLedger(accountFile: accountFile)
        return verdict(!reopened.unavailable &&
            reopened.pending(account: account, kind: .muse, text: sample)?.status == .unknown &&
            reopened.pending(account: other, kind: .muse, text: sample) == nil)
    }

    @MainActor
    private static func checkRetiredRoomMigration(_ context: AcceptanceContext) throws -> AcceptanceVerdict {
        let root = fixtureDirectory(context)
        let data = root.appending(path: "old-data")
        let temporary = root.appending(path: "old-temporary")
        let manager = FileManager.default
        let retiredShare = temporary.appending(path: "diehao-\(UUID().uuidString)")
        try manager.createDirectory(at: data, withIntermediateDirectories: true)
        try manager.createDirectory(at: retiredShare, withIntermediateDirectories: true)

        let accounts = data.appending(path: "accounts.json")
        let journal = data.appending(path: "send-ledger.json")
        let retired = [data.appending(path: "rooms-v1.json"), data.appending(path: "backup-restore-v1.json")]
        let kept = [accounts, data.appending(path: "sessions-cache-v2.json"),
                    temporary.appending(path: "diehao-fixture.maambackup")]
        let marker = Data("isolated migration fixture".utf8)
        for file in retired + kept { try marker.write(to: file) }
        let digest = ManagerSendLedger.digest("fixture")
        let legacy = Data("""
        {"version":1,"attempts":[
          {"send_id":"room","account_uuid":"account","conversation_id":"room","digest":"retired","started_at_ms":1,
           "status":"IN_FLIGHT","kind":"ROOM_MESSAGE","mission_id":"legacy"},
          {"send_id":"ordinary","account_uuid":"account","conversation_id":"thread","digest":"\(digest)","started_at_ms":2,
           "status":"IN_FLIGHT","kind":"NEW_MUSE_CONVERSATION"}
        ]}
        """.utf8)
        try legacy.write(to: journal)

        let migrated = ManagerSendLedger(accountFile: accounts)
        try ManagerPlatform.removeRetiredRoomData(beside: accounts, temporaryDirectory: temporary)
        guard !migrated.unavailable,
              migrated.pending(account: "account", kind: .muse, text: "fixture")?.status == .unknown,
              rejects({ try migrated.begin(account: "account", kind: .muse, text: "fixture", conversation: "thread") }),
              (retired + [retiredShare]).allSatisfy({ !manager.fileExists(atPath: $0.path) }),
              try kept.allSatisfy({ try Data(contentsOf: $0) == marker }) else { return .init(.fail, .assertion) }
        let migratedBytes = try Data(contentsOf: journal)
        try ManagerPlatform.removeRetiredRoomData(beside: accounts, temporaryDirectory: temporary)
        let reopened = ManagerSendLedger(accountFile: accounts)
        let unchanged = try Data(contentsOf: journal) == migratedBytes
        return verdict(!String(decoding: migratedBytes, as: UTF8.self).contains("ROOM_MESSAGE") &&
                       !reopened.unavailable && unchanged &&
                       reopened.pending(account: "account", kind: .muse, text: "fixture")?.sendID == "ordinary")
    }

    private static func checkReconciliation() -> AcceptanceVerdict {
        guard let conversation = UUID(uuidString: "a67d4d62-8167-4d5a-8668-6d0be901c8c5") else {
            return .init(.fail, .assertion)
        }
        let sample = #"{"result":{"session_id":"a67d4d62-8167-4d5a-8668-6d0be901c8c5","messages":[{"id":"a","role":"user","text":"acceptance fixture"}]}}"#
        let data = Data(sample.utf8)
        let digest = ManagerSendLedger.digest("acceptance fixture")
        return verdict(MuseAccountReader.matchesFirstMessage(data, conversation: conversation, digest: digest) &&
            !MuseAccountReader.matchesFirstMessage(data, conversation: UUID(), digest: digest) &&
            !MuseAccountReader.matchesFirstMessage(data, conversation: conversation, digest: ManagerSendLedger.digest("other")))
    }

    private static func checkBackup() throws -> AcceptanceVerdict {
        let profile = ManagerBackup.Profile(providerId: "muse", uuid: UUID().uuidString.lowercased(),
            alias: "acceptance fixture", group: nil, timezone: nil, language: nil, lastMuseThread: nil,
            createdAtMs: 1, proxyEndpoint: nil, proxyRequiresAuth: false, proxyEnabled: nil, proxyPoolEntryId: nil)
        let backup = ManagerBackup(accounts: [profile], includesGroups: false, includesProxyEndpoints: false,
                                   proxyPool: nil, expiresAtMs: nil, credentials: nil)
        let password = UUID().uuidString
        let encoded = try ManagerBackupCodec.encrypt(backup, password: password)
        let restored = try ManagerBackupCodec.decrypt(encoded, password: password)
        guard var damaged = Data(base64Encoded: encoded), let last = damaged.indices.last else {
            return .init(.fail, .assertion)
        }
        damaged[last] ^= 1
        let corrupted = damaged.base64EncodedString()
        return verdict(restored.accounts.count == 1 && restored.accounts.first?.uuid == profile.uuid &&
            restored.accounts.first?.alias == profile.alias && (restored.credentials ?? []).isEmpty &&
            rejects({ try ManagerBackupCodec.decrypt(encoded, password: password + "wrong") }) &&
            rejects({ try ManagerBackupCodec.decrypt(corrupted, password: password) }))
    }

    private static func checkAccountRouting(_ context: AcceptanceContext) throws -> AcceptanceVerdict {
        let file = fixtureDirectory(context).appending(path: "accounts.json")
        let (muse, hark) = try ManagerSnapshot.editFile(file) { store in
            let muse = try store.reserveAccount(provider: "muse")
            let hark = try store.reserveAccount(provider: "hark")
            try store.addProfile(provider: "muse", id: muse, options: ["alias": "Fixture Muse"], route: nil)
            try store.addProfile(provider: "hark", id: hark, options: ["alias": "Fixture Hark"], route: nil)
            for index in store.accounts.indices { store.accounts[index]["authState"] = "authenticated" }
            return (muse, hark)
        }
        let store = try ManagerAccountFile.load(file)
        let museRoute = try store.authenticatedRouting(provider: "muse", id: muse)
        try ManagerSnapshot.editFile(file) { store in
            try store.applyUnread(provider: "muse", id: muse, context: museRoute, count: 7)
            try store.edit(provider: "muse", id: muse, alias: "Fixture Muse", group: nil, timezone: "Asia/Shanghai", language: nil)
        }
        let prior = try Data(contentsOf: file)
        let crossAccount = rejects {
            try ManagerSnapshot.editFile(file) { try $0.applyUnread(provider: "hark", id: hark, context: museRoute, count: 7) }
        }
        let stale = rejects {
            try ManagerSnapshot.editFile(file) { try $0.applyUnread(provider: "muse", id: muse, context: museRoute, count: 0) }
        }
        let reloaded = try ManagerAccountFile.load(file)
        let museRow = reloaded.accounts[try reloaded.index(provider: "muse", id: muse)]
        let harkRow = reloaded.accounts[try reloaded.index(provider: "hark", id: hark)]
        let unchanged = try Data(contentsOf: file) == prior
        return verdict(crossAccount && stale && unchanged && museRow["hasUnreadReply"] as? Bool == true &&
                       harkRow["hasUnreadReply"] as? Bool == false)
    }

    @MainActor
    private static func checkBackupRestore(_ context: AcceptanceContext) async throws -> AcceptanceVerdict {
        let probe = DiagnosticProbe(accountID: nil, context: context)
        let file = fixtureDirectory(context).appending(path: "accounts.json")
        let id = try ManagerSnapshot.editFile(file) { store in
            let id = try store.reserveAccount(provider: "muse")
            try store.addProfile(provider: "muse", id: id, options: ["alias": "Original fixture"], route: nil)
            return id
        }
        let profile = ManagerBackup.Profile(providerId: "muse", uuid: id, alias: "Restored fixture",
            group: nil, timezone: "Asia/Shanghai", language: nil, lastMuseThread: nil,
            createdAtMs: 1, proxyEndpoint: nil, proxyRequiresAuth: false, proxyEnabled: nil, proxyPoolEntryId: nil)
        let backup = ManagerBackup(accounts: [profile], includesGroups: false, includesProxyEndpoints: false,
                                   proxyPool: nil, expiresAtMs: nil, credentials: nil)
        let password = UUID().uuidString
        let encrypted = try ManagerBackupCodec.encrypt(backup, password: password)
        let decoded = try ManagerBackupCodec.decrypt(encrypted, password: password)
        func previewChecksum() throws -> String? {
            try ManagerAccountFile.load(file).backupPreview(decoded, encrypted: encrypted,
                                                             managedProxyProfiles: [])["checksum"] as? String
        }
        guard let stale = try previewChecksum() else { return .init(.fail, .assertion) }
        try ManagerSnapshot.editFile(file) { store in
            try store.edit(provider: "muse", id: id, alias: "Edited fixture", group: nil, timezone: nil, language: nil)
        }
        let edited = try Data(contentsOf: file)
        func restore(_ checksum: String) throws {
            try ManagerSnapshot.editFile(file) { store in
                try store.applyPreviewedBackup(decoded, encrypted: encrypted, checksum: checksum, overwrite: true,
                                                managedProxyProfiles: [])
            }
        }
        let protected = try await probe.step(.backupRestoreStalePreview, validates: { $0 }) {
            guard rejects({ try restore(stale) }) else { return false }
            return try Data(contentsOf: file) == edited
        }
        guard protected else { return .init(.fail, .assertion) }
        let refreshed = try await probe.step(.backupRestorePlan, validates: { $0 != nil && $0 != stale }) {
            try previewChecksum()
        }
        guard let refreshed, refreshed != stale else { return .init(.fail, .assertion) }
        try await probe.step(.backupRestoreCommit) { try restore(refreshed) }
        let restored = try await probe.step(.backupRestoreReadback, validates: { $0 }) {
            let store = try ManagerAccountFile.load(file)
            let saved = store.accounts[try store.index(provider: "muse", id: id)]
            return store.accounts.count == 1 && saved["alias"] as? String == profile.alias &&
                saved["timezone"] as? String == profile.timezone && saved["proxy"] == nil
        }
        return verdict(restored)
    }

    private static func rejects<T>(_ operation: () throws -> T) -> Bool {
        do { _ = try operation(); return false }
        catch is SessionError { return true }
        catch { return false }
    }

    private static func verdict(_ passed: Bool) -> AcceptanceVerdict {
        passed ? .init(.pass) : .init(.fail, .assertion)
    }
}
