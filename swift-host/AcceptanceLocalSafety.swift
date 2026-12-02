import Foundation

enum AcceptanceLocalSafety {
    static func plan() throws -> AcceptancePlan {
        let cases = [
            AcceptanceCase(id: "DH-SEND-LEDGER-01", feature: "DH-SEND-LEDGER", issue: 43, version: 1,
                kind: .local, operation: { context in
                    try await checkLedger(context)
                }, cleanup: { context in
                    let directory = ledgerDirectory(context)
                    do { try FileManager.default.removeItem(at: directory) }
                    catch let error as CocoaError where error.code == .fileNoSuchFile { return }
                }),
            AcceptanceCase(id: "DH-RECONCILE-MATCH-01", feature: "DH-RECONCILE", issue: 43, version: 1,
                kind: .local, operation: { _ in checkReconciliation() }),
            AcceptanceCase(id: "DH-BACKUP-CODEC-01", feature: "DH-BACKUP", issue: 41, version: 1,
                kind: .local, operation: { _ in try checkBackup() }),
        ]
        return AcceptancePlan(scenario: .localOnly, catalog: try AcceptanceCatalog(cases), selected: Set(cases.map(\.id)))
    }

    private static func ledgerDirectory(_ context: AcceptanceContext) -> URL {
        FileManager.default.temporaryDirectory.appending(path: "diehao-acceptance-\(context.traceID.uuidString)")
    }

    @MainActor
    private static func checkLedger(_ context: AcceptanceContext) throws -> AcceptanceVerdict {
        let accountFile = ledgerDirectory(context).appending(path: "accounts.json")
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

    private static func rejects<T>(_ operation: () throws -> T) -> Bool {
        do { _ = try operation(); return false }
        catch is SessionError { return true }
        catch { return false }
    }

    private static func verdict(_ passed: Bool) -> AcceptanceVerdict {
        passed ? .init(.pass) : .init(.fail, .assertion)
    }
}
