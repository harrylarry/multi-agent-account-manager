import XCTest
import CryptoKit
import UIKit
@testable import DiehaoManager

final class ManagerCoreTests: XCTestCase {
    @MainActor
    func testReopenedSearchIgnoresThePreviousRefreshFailure() async {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "accounts.json")
        let controller = UIViewController()
        let sessions = ManagerSessions(presenter: controller, accountFile: path, onUpdate: { _, _, _, _ in }, onEvent: { _, _ in })
        let manager = NativeManager(sessions: sessions)
        manager.handleNavigation(["action": "search"])

        let oldReadStarted = expectation(description: "First search reached the reader")
        var finishOldRead: CheckedContinuation<[(key: String, message: String)], Never>?
        let oldRefresh = Task { @MainActor in
            await manager.refreshSearchThreads { _ in
                await withCheckedContinuation { pending in
                    finishOldRead = pending
                    oldReadStarted.fulfill()
                }
            }
        }
        await fulfillment(of: [oldReadStarted], timeout: 3)
        guard let finishOldRead else { return }

        manager.handleNavigation(["action": "cancelSearch"])
        manager.handleNavigation(["action": "search"])
        await manager.refreshSearchThreads { _ in [(key: "hark:current", message: "new failure")] }
        finishOldRead.resume(returning: [(key: "muse:old", message: "old failure")])
        await oldRefresh.value

        XCTAssertEqual(manager.failedSearchAccounts, ["hark:current"])
        XCTAssertFalse(manager.searchThreadsRefreshing)
    }
    @MainActor
    func testDiagnosticsExportUsesRealPreviewAndExcludesSensitiveInputs() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let recorder = DiagnosticRecorder(directory: root)
        let account = UUID()
        let marker = "never-export-this-fixture-value"
        let invalid = """
        [{"name":"test","value":"\(marker)","domain":"invalid.example","path":"/"}]
        """
        XCTAssertEqual(try ManagerCookieCodec.observedPreview("sample=\(marker)", provider: "muse", accountID: account,
                                                              recorder: recorder)["count"] as? Int, 1)
        XCTAssertThrowsError(try ManagerCookieCodec.observedPreview(invalid, provider: "muse", accountID: account,
                                                                   recorder: recorder))
        let initial = await recorder.snapshot()
        XCTAssertNil(initial.persistenceIssue)
        let restored = await DiagnosticRecorder(directory: root).snapshot()
        XCTAssertEqual(initial.events, restored.events)
        XCTAssertEqual(Set(restored.events.compactMap(\.account)).count, 1)
        XCTAssertNotEqual(restored.events.first?.account, account)
        XCTAssertEqual(restored.events.filter { $0.kind == .failed }.map(\.stage), [.validateInput])
        XCTAssertEqual(restored.events.filter { $0.kind == .failed }.map(\.code), [.domainOutsideProvider])
        let scope = DiagnosticReport.Scope(from: .distantPast, through: .now, feature: .cookie, latestFailure: false)
        let report = DiagnosticReport(snapshot: restored, scope: scope, deviceModel: "Fixture", systemVersion: "26.3")
        let url = try report.export()
        defer { try? FileManager.default.removeItem(at: url) }
        let archive = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        for sensitive in [marker, "invalid.example", account.uuidString] {
            XCTAssertFalse(archive.contains(sensitive))
        }
        let attachment = XCTAttachment(contentsOfFile: url)
        attachment.name = "diehao-diagnostic-swift-fixture"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testDiagnosticsRetainsOnlyConfiguredTailAndResolvesLatestFailureTrace() async {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let recorder = DiagnosticRecorder(directory: root, limit: 3)
        let trace = UUID()
        recorder.record(.launch, .observed)
        recorder.record(.decodeInput, .succeeded, traceID: trace)
        recorder.record(.validateInput, .failed, traceID: trace, code: .inputRejected)
        recorder.record(.active, .observed)
        let snapshot = await recorder.snapshot()
        XCTAssertEqual(snapshot.events.map(\.stage), [.decodeInput, .validateInput, .active])
        let scope = DiagnosticReport.Scope(from: .now.addingTimeInterval(-60), through: .now,
                                           feature: .cookie, latestFailure: true)
        let report = DiagnosticReport(snapshot: snapshot, scope: scope, deviceModel: "Fixture", systemVersion: "26.3")
        XCTAssertEqual(report.events.map(\.traceID), [trace, trace])
    }
    func testMuseFingerprintAcceptsOnlyOneCompleteOwnedReplyWithUnpagedHistory() throws {
        let thread = UUID().uuidString.lowercased()
        let message = MuseAccountReader.SentMessage(conversation: thread, id: "request")
        let user: [String: Any] = ["seq": 1, "event_name": "message.user", "message_id": "request"]
        let complete: [String: Any] = ["seq": 2, "event_name": "message.assistant", "message_id": "reply",
            "visibility": "public", "reply_to_message_id": "request", "status": "completed", "payload": ["text": "fixture"]]
        func history(_ events: [[String: Any]], hasMore: Bool = false) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["result": ["session_id": thread,
                "has_more": hasMore, "chat_events": [user] + events]])
        }
        XCTAssertEqual(MuseAccountReader.fingerprintText(try history([complete, complete]), message: message), "fixture")
        XCTAssertNil(MuseAccountReader.fingerprintText(try history([complete], hasMore: true), message: message))
        var second = complete
        second["seq"] = 3
        second["message_id"] = "different-reply"
        XCTAssertNil(MuseAccountReader.fingerprintText(try history([complete, second]), message: message))
        second["status"] = "running"
        XCTAssertNil(MuseAccountReader.fingerprintText(try history([second]), message: message))
        XCTAssertNil(MuseAccountReader.fingerprintText(try history([complete, second]), message: message))
        second["status"] = "completed"
        second["reply_to_message_id"] = "wrong-request"
        XCTAssertNil(MuseAccountReader.fingerprintText(try history([second]), message: message))
        XCTAssertNil(MuseAccountReader.fingerprintText(try history([complete, second]), message: message))
        var nextUser = user
        nextUser["seq"] = 3
        nextUser["message_id"] = "later-request"
        XCTAssertNil(MuseAccountReader.fingerprintText(try history([complete, nextUser]), message: message))
        var multipart = complete
        let textParts = [["type": "text", "text": "fix"], ["type": "text", "text": "ture"]]
        multipart["payload"] = ["content": textParts]
        XCTAssertEqual(MuseAccountReader.fingerprintText(try history([multipart]), message: message), "fixture")
        multipart["payload"] = ["text": "fixture", "content": textParts + [["type": "attachment"]]]
        XCTAssertNil(MuseAccountReader.fingerprintText(try history([multipart]), message: message))
        multipart["payload"] = ["text": "different", "content": textParts]
        XCTAssertNil(MuseAccountReader.fingerprintText(try history([multipart]), message: message))
        multipart["payload"] = ["text": "fixture", "reply_to_message_id": "wrong-request"]
        XCTAssertNil(MuseAccountReader.fingerprintText(try history([multipart]), message: message))
        multipart["payload"] = ["text": "fixture", "status": "running"]
        XCTAssertNil(MuseAccountReader.fingerprintText(try history([multipart]), message: message))
        multipart["payload"] = ["text": "fixture", "session_id": "other-session"]
        XCTAssertNil(MuseAccountReader.fingerprintText(try history([multipart]), message: message))
    }

    func testFingerprintResourcesLoadFromAppBundle() throws {
        let detector = try FingerprintReference.load()
        XCTAssertFalse(detector.bank.models.isEmpty)
        let challenges = try FingerprintReference.challenges()
        XCTAssertEqual(challenges.count, 3)
        XCTAssertEqual(Set(challenges.map(\.expected)).count, 3)
        XCTAssertTrue(challenges.allSatisfy { $0.prompt.contains(String($0.expected)) })
    }

    func testFingerprintParsingAndFeatureDimensionsMatchDetector() {
        XCTAssertEqual(FingerprintSequence.numbers("12 before 001, 00, 305, 356, 17"), [1, 305, 17])
        let sequence = (0..<304).map { $0 % 2 == 0 ? 12 : 290 }
        let features = FingerprintSequence.positional(sequence)
        XCTAssertEqual(features.map(\.count), [355, 74, 102, 220])
        XCTAssertTrue(features.flatMap { $0 }.allSatisfy(\.isFinite))
        XCTAssertTrue(FingerprintSequence.isModelLike([sequence]))
        XCTAssertFalse(FingerprintSequence.isModelLike([Array(1...304)]))
    }
    @MainActor
    func testSendLedgerRestoresUnknownAndStopsDuplicateSend() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "accounts.json")
        let account = "8915f479-4e7e-42b3-b313-83430010883d"
        let thread = "9473b732-2493-40c2-b2de-6e45a1813116"
        let ledger = ManagerSendLedger(accountFile: file)
        let attempt = try ledger.begin(account: account, kind: .muse, text: "fixture message", conversation: "new")
        try ledger.transition(attempt.sendID, to: .inFlight, conversation: thread)
        let restarted = ManagerSendLedger(accountFile: file)
        let pending = try XCTUnwrap(restarted.pending(account: account, kind: .muse, text: "fixture message"))
        XCTAssertEqual(pending.conversationID, thread)
        XCTAssertThrowsError(try restarted.begin(account: account, kind: .muse, text: "fixture message", conversation: thread))
        XCTAssertNil(restarted.pending(account: account, kind: .hark, text: "fixture message"))
        try restarted.transition(pending.sendID, to: .confirmed)
        XCTAssertNil(restarted.pending(account: account, kind: .muse, text: "fixture message"))
        let failed = try restarted.begin(account: account, kind: .muse, text: "fixture failed message", conversation: "new")
        try restarted.transition(failed.sendID, to: .failed, failure: .routingChanged)
        let journal = try String(contentsOf: root.appending(path: "send-ledger.json"), encoding: .utf8)
        XCTAssertTrue(journal.contains("send_id"))
        XCTAssertTrue(journal.contains("account_routing_changed"))
        XCTAssertFalse(journal.contains("fixture message"))
        XCTAssertFalse(journal.contains("fixture failed message"))
    }

    @MainActor
    func testHarkIsolationProofRequiresTheSameAuthenticatedMainAcrossRestart() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "accounts.json")
        let account = UUID().uuidString.lowercased()
        let other = UUID().uuidString.lowercased()
        let scopedMain = "hark-fixture-main"
        let scope = ManagerSendLedger.digest(scopedMain)
        let otherScope = ManagerSendLedger.digest("other-fixture-main")
        let ledger = ManagerSendLedger(accountFile: file)

        let old = try ledger.begin(account: account, kind: .harkVerified, text: "legacy", conversation: "new")
        try ledger.transition(old.sendID, to: .inFlight, conversation: "legacy-project")
        try ledger.transition(old.sendID, to: .confirmed)
        XCTAssertFalse(ledger.hasHarkIsolationProof(account: account, mainDigest: scope))

        let proof = try ledger.begin(account: account, kind: .harkVerified, text: "scoped", conversation: "new",
                                     harkMainDigest: scope)
        try ledger.transition(proof.sendID, to: .inFlight, conversation: "isolated-project")
        XCTAssertFalse(ledger.hasHarkIsolationProof(account: account, mainDigest: scope))
        try ledger.transition(proof.sendID, to: .confirmed)

        let restarted = ManagerSendLedger(accountFile: file)
        XCTAssertTrue(restarted.hasHarkIsolationProof(account: account, mainDigest: scope))
        XCTAssertFalse(restarted.hasHarkIsolationProof(account: account, mainDigest: otherScope))
        XCTAssertFalse(restarted.hasHarkIsolationProof(account: other, mainDigest: scope))
        let journal = try String(contentsOf: root.appending(path: "send-ledger.json"), encoding: .utf8)
        XCTAssertFalse(journal.contains(scopedMain))
    }

    @MainActor
    func testLegacySendLedgerRemovesRoomEntriesAndPreservesOrdinaryUnknown() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appending(path: "accounts.json")
        let journal = root.appending(path: "send-ledger.json")
        let digest = ManagerSendLedger.digest("fixture")
        let data = Data("""
        {"version":1,"attempts":[
            {"send_id":"room","account_uuid":"account","conversation_id":"room","digest":"retired","started_at_ms":1,
             "status":"IN_FLIGHT","kind":"ROOM_MESSAGE","mission_id":"legacy"},
            {"send_id":"ordinary","account_uuid":"account","conversation_id":"thread","digest":"\(digest)","started_at_ms":2,
             "status":"IN_FLIGHT","kind":"NEW_MUSE_CONVERSATION"}
        ]}
        """.utf8)
        try data.write(to: journal)

        let restored = ManagerSendLedger(accountFile: file)
        XCTAssertFalse(restored.unavailable)
        XCTAssertEqual(restored.pending(account: "account", kind: .muse, text: "fixture")?.sendID, "ordinary")
        XCTAssertThrowsError(try restored.begin(account: "account", kind: .muse, text: "fixture", conversation: "thread"))
        let cleaned = try Data(contentsOf: journal)
        XCTAssertFalse(String(decoding: cleaned, as: UTF8.self).contains("ROOM_MESSAGE"))
        XCTAssertFalse(ManagerSendLedger(accountFile: file).unavailable)
        XCTAssertEqual(try Data(contentsOf: journal), cleaned)
    }

    @MainActor
    func testLegacyRoomEntryCannotHideDuplicateSendID() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let account = root.appending(path: "accounts.json")
        let journal = root.appending(path: "send-ledger.json")
        let duplicate = Data("""
        {"version":1,"attempts":[
            {"send_id":"collision","account_uuid":"account","conversation_id":"room","digest":"retired","started_at_ms":1,
             "status":"IN_FLIGHT","kind":"ROOM_MESSAGE"},
            {"send_id":"collision","account_uuid":"account","conversation_id":"thread","digest":"ordinary","started_at_ms":2,
             "status":"IN_FLIGHT","kind":"NEW_MUSE_CONVERSATION"}
        ]}
        """.utf8)
        try duplicate.write(to: journal)
        let ledger = ManagerSendLedger(accountFile: account)
        XCTAssertTrue(ledger.unavailable)
        XCTAssertThrowsError(try ledger.begin(account: "account", kind: .muse, text: "new", conversation: "thread"))
        XCTAssertEqual(try Data(contentsOf: journal), duplicate)
    }

    @MainActor
    func testSendLedgerFailsClosedWhenCorruptOrCannotWrite() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let corrupt = Data("{".utf8)
        let journal = root.appending(path: "send-ledger.json")
        try corrupt.write(to: journal)
        let file = root.appending(path: "accounts.json")

        let unreadable = ManagerSendLedger(accountFile: file)
        XCTAssertTrue(unreadable.unavailable)
        XCTAssertThrowsError(try unreadable.begin(account: "account", kind: .muse, text: "fixture", conversation: "new"))
        XCTAssertEqual(try Data(contentsOf: journal), corrupt)

        try FileManager.default.removeItem(at: journal)
        let initiallyWritable = ManagerSendLedger(accountFile: file)
        XCTAssertFalse(initiallyWritable.unavailable)
        try FileManager.default.createDirectory(at: journal, withIntermediateDirectories: false)
        XCTAssertThrowsError(try initiallyWritable.begin(account: "account", kind: .muse, text: "fixture", conversation: "new"))
        XCTAssertTrue(initiallyWritable.unavailable)
        XCTAssertThrowsError(try initiallyWritable.begin(account: "account", kind: .hark, text: "another", conversation: "new"))

        // A successful reservation must not permit a send if its IN_FLIGHT write fails.
        try FileManager.default.removeItem(at: journal)
        let reserved = ManagerSendLedger(accountFile: file)
        let entry = try reserved.begin(account: "account", kind: .hark, text: "reserved fixture", conversation: "new")
        let savedReservation = root.appending(path: "prepared-fixture.json")
        try FileManager.default.moveItem(at: journal, to: savedReservation)
        try FileManager.default.createDirectory(at: journal, withIntermediateDirectories: false)
        XCTAssertThrowsError(try reserved.transition(entry.sendID, to: .inFlight, conversation: "target"))
        XCTAssertTrue(reserved.unavailable)
        try FileManager.default.removeItem(at: journal)
        try FileManager.default.moveItem(at: savedReservation, to: journal)

        let restarted = ManagerSendLedger(accountFile: file)
        XCTAssertFalse(restarted.unavailable)
        let pending = try XCTUnwrap(restarted.pending(account: "account", kind: .hark, text: "reserved fixture"))
        XCTAssertEqual(pending.sendID, entry.sendID)
        XCTAssertEqual(pending.status, .unknown)
        XCTAssertThrowsError(try restarted.begin(account: "account", kind: .hark, text: "reserved fixture", conversation: "new"))
    }

    func testRetiredRoomFilesCleanupDoesNotTouchOrdinaryData() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? manager.removeItem(at: root) }
        let data = root.appending(path: "data")
        let temporary = root.appending(path: "temporary")
        let share = temporary.appending(path: "diehao-\(UUID().uuidString)")
        try manager.createDirectory(at: data, withIntermediateDirectories: true)
        try manager.createDirectory(at: share, withIntermediateDirectories: true)
        let file = data.appending(path: "accounts.json")
        let retired = [data.appending(path: "rooms-v1.json"), data.appending(path: "backup-restore-v1.json"),
                       data.appending(path: "send-ledger.json.tmp"), share.appending(path: "artifact.txt")]
        let current = [file, data.appending(path: "send-ledger.json"), data.appending(path: "sessions-cache-v2.json"),
                       temporary.appending(path: "diehao-12345678.maambackup")]
        let bytes = Data("fixture".utf8)
        for item in retired + current { try bytes.write(to: item) }

        try ManagerPlatform.removeRetiredRoomData(beside: file, temporaryDirectory: temporary)
        try ManagerPlatform.removeRetiredRoomData(beside: file, temporaryDirectory: temporary)
        XCTAssertFalse(manager.fileExists(atPath: share.path))
        XCTAssertTrue(retired.allSatisfy { !manager.fileExists(atPath: $0.path) })
        for item in current { XCTAssertEqual(try Data(contentsOf: item), bytes) }
    }

    func testReconciliationDoesNotAcceptOtherConversationsOrMessages() throws {
        let thread = try XCTUnwrap(UUID(uuidString: "9473b732-2493-40c2-b2de-6e45a1813116"))
        let digest = ManagerSendLedger.digest("fixture")
        let history = Data("""
        {"result":{"session_id":"\(thread.uuidString.lowercased())","messages":[{"id":"a","role":"user","text":"fixture"}]}}
        """.utf8)
        XCTAssertTrue(MuseAccountReader.matchesFirstMessage(history, conversation: thread, digest: digest))
        XCTAssertFalse(MuseAccountReader.matchesFirstMessage(history, conversation: UUID(), digest: digest))
        XCTAssertFalse(MuseAccountReader.matchesFirstMessage(history, conversation: thread, digest: ManagerSendLedger.digest("other")))
        XCTAssertEqual(HarkAccountReader.responseID("9473b732-2493-40c2-b2de-6e45a1813116"), "9473b732-2493-40c2-b2de-6e45a1813117")
    }
    @MainActor
    func testSendRouteGateRejectsChangedRoutingAndCancellation() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "accounts.json")
        let id = try ManagerSnapshot.editFile(url) { file in
            let id = try file.reserveAccount(provider: "muse")
            try file.addProfile(provider: "muse", id: id, options: ["alias": "Fixture"], route: nil)
            file.accounts[0]["authState"] = "authenticated"
            return id
        }
        let expected = try ManagerAccountFile.load(url).authenticatedRouting(provider: "muse", id: id)
        let cancellation = QueryCancellation()
        func verify() throws {
            try ManagerSessions.requireCurrentSendRoute(in: url, provider: "muse", id: id,
                                                        expected: expected, cancellation: cancellation)
        }
        XCTAssertNoThrow(try verify())
        try ManagerSnapshot.editFile(url) { $0.accounts[0]["timezone"] = "Asia/Shanghai" }
        XCTAssertThrowsError(try verify()) { error in
            XCTAssertEqual((error as? ManagerSendLedger.Failure)?.rawValue, "account_routing_changed")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "send-ledger.json").path))
        cancellation.cancel()
        XCTAssertThrowsError(try verify()) { XCTAssertTrue($0 is CancellationError) }
    }

    func testCookieValidationMatchesOriginalDomainsAndFormats() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let source = """
        [{"name":"first","value":"1","path":"/","domain":"muse.ai"},
         {"name":"second","value":"2","path":"/","domain":".META.COM","secure":true,"sameSite":"none"}]
        """
        let muse = try ManagerCookieCodec.parse(source, provider: "muse", now: now)
        XCTAssertEqual(muse.map(\.host), ["muse.ai", "meta.com"])
        XCTAssertEqual(muse.last?.sameSite, "None")
        XCTAssertThrowsError(try ManagerCookieCodec.parse(source, provider: "hark", now: now))
        XCTAssertThrowsError(try ManagerCookieCodec.parse("first=1; first=2", provider: "muse", now: now))
        let netscape = "#HttpOnly_.muse.ai\tTRUE\t/\tTRUE\t1700000001\tfixture\t1"
        XCTAssertTrue(try XCTUnwrap(ManagerCookieCodec.parse(netscape, provider: "muse", now: now).first).httpOnly)
        let (export, count, skipped) = try ManagerCookieCodec.prepareExport(source, provider: "muse", now: now)
        XCTAssertEqual(count, 2)
        XCTAssertEqual(skipped, 0)
        XCTAssertEqual(try ManagerCookieCodec.parse(export, provider: "muse", now: now).map(\.key), muse.map(\.key))
    }

    func testSwiftSnapshotReadsLegacyStoreWithoutExposingProxyReference() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let id = "8915f479-4e7e-42b3-b313-83430010883d"
        let data = Data("""
            {"accounts":[{"id":"\(id)","name":"Fixture","auth_state":"authenticated",
              "hasUnreadReply":true,"proxy":{"enabled":true,"credentialRef":"private-reference"}}],
             "lastOpened":"\(id)","pending_cleanup":[]}
            """.utf8)
        let file = folder.appending(path: "accounts.json")
        try data.write(to: file)
        let snapshot = try ManagerSnapshot.load(from: file).payload
        let row = try XCTUnwrap((snapshot["accounts"] as? [[String: Any]])?.first)
        XCTAssertEqual(row["providerId"] as? String, "muse")
        XCTAssertEqual(row["hasUnreadReply"] as? Bool, true)
        XCTAssertEqual((row["proxy"] as? [String: Any])?["enabled"] as? Bool, true)
        XCTAssertNil((row["proxy"] as? [String: Any])?["credentialRef"])
        XCTAssertEqual(try Data(contentsOf: file), data)
    }

    func testOpeningSessionRejectsUnusableProxyAndWrongAccount() throws {
        let id = "8915f479-4e7e-42b3-b313-83430010883d"
        var account: [String: Any] = ["providerId": "muse", "uuid": id, "alias": "Fixture"]
        var store = ManagerAccountFile(document: [:], accounts: [account])
        let direct = try store.openSession(provider: "muse", id: id)
        XCTAssertTrue(direct["proxy"] is NSNull)
        XCTAssertThrowsError(try store.openSession(provider: "hark", id: id))
        account["proxy"] = ["enabled": true, "uri": "socks5h://user@[::1]:1080", "credentialRef": "fixture"]
        store.accounts = [account]
        let isolated = try XCTUnwrap(try store.openSession(provider: "muse", id: id)["proxy"] as? [String: Any])
        XCTAssertEqual(isolated["scheme"] as? String, "socks5")
        XCTAssertEqual(isolated["host"] as? String, "::1")
        XCTAssertEqual(isolated["username"] as? String, "user")
        XCTAssertEqual(isolated["credentialRef"] as? String, "fixture")
        store.accounts[0]["proxy"] = ["enabled": true, "uri": "http://user:secret@proxy.example"]
        XCTAssertThrowsError(try store.openSession(provider: "muse", id: id))
        store.accounts[0]["proxy"] = ["enabled": 0, "uri": "host missing scheme"]
        XCTAssertThrowsError(try store.openSession(provider: "muse", id: id))
    }

    func testNewAccountPersistsProviderGroupAndTimezoneWithOccupiedDeleteGuard() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "accounts.json")
        var store = ManagerAccountFile(document: ["version": 2], accounts: [])
        let muse = try store.reserveAccount(provider: "muse")
        try store.addProfile(provider: "muse", id: muse,
            options: ["alias": "Fixture Muse", "group": "Fixture", "timezone": "Asia/Tokyo"], route: nil)
        let hark = try store.reserveAccount(provider: "hark")
        try store.addProfile(provider: "hark", id: hark, options: ["alias": "Fixture Hark"], route: nil)
        XCTAssertEqual(store.groups["muse"], ["Fixture"])
        XCTAssertNil(store.groups["hark"])
        try store.edit(provider: "hark", id: hark, alias: "Fixture Hark", group: "Fixture",
                       timezone: "America/New_York", language: nil)
        XCTAssertEqual(store.accounts[try store.index(provider: "muse", id: muse)]["timezone"] as? String, "Asia/Tokyo")
        XCTAssertThrowsError(try store.deleteGroup(provider: "muse", name: "Fixture"))
        try store.edit(provider: "muse", id: muse, alias: "Fixture Muse", group: "", timezone: "", language: nil)
        try store.deleteGroup(provider: "muse", name: "Fixture")
        try store.save(file)
        store = try ManagerAccountFile.load(file)
        XCTAssertEqual(store.groups["muse"], [])
        XCTAssertNil(store.accounts[try store.index(provider: "muse", id: muse)]["timezone"])
        XCTAssertEqual(store.groups["hark"], ["Fixture"])
        let harkAccount = store.accounts[try store.index(provider: "hark", id: hark)]
        XCTAssertEqual(harkAccount["timezone"] as? String, "America/New_York")
    }

    func testSessionCommitUpdatesOnlyOwnedProfileAndRemovesLegacyQuotaOnLogout() throws {
        let id = "8915f479-4e7e-42b3-b313-83430010883d"
        let thread = "9473b732-2493-40c2-b2de-6e45a1813116"
        var file = ManagerAccountFile(document: [:], accounts: [["providerId": "muse", "uuid": id,
            "authState": "authenticated", "hasUnreadReply": true, "quota_text": "Fixture quota"]])
        XCTAssertThrowsError(try file.commitSession(provider: "muse", id: id, address: "https://muse.ai.example.test/thread/\(thread)"))
        XCTAssertThrowsError(try file.commitSession(provider: "hark", id: id, address: "https://app.hark.com/"))
        XCTAssertNil(file.document["lastCommitted"])
        try file.commitSession(provider: "muse", id: id, address: "https://muse.ai/thread/\(thread)")
        XCTAssertEqual((file.document["lastCommitted"] as? [String: String])?["uuid"], id)
        XCTAssertEqual(file.accounts[0]["lastMuseThread"] as? String, thread)
        XCTAssertEqual(file.accounts[0]["hasUnreadReply"] as? Bool, false)
        try file.recordLogout(provider: "muse", id: id)
        XCTAssertEqual(file.accounts[0]["authState"] as? String, "logged_out")
        XCTAssertNil(file.accounts[0]["quota_text"])
    }

    func testReservationRetainsAccountIDAndRejectsOtherProvider() throws {
        var file = ManagerAccountFile(document: [:], accounts: [])
        let id = try file.reserveAccount(provider: "muse")
        XCTAssertEqual(file.pendingCleanup.first?["uuid"], id)
        XCTAssertThrowsError(try file.openSession(provider: "muse", id: id))
        XCTAssertThrowsError(try file.addProfile(provider: "hark", id: id, options: [:], route: nil))
        try file.addProfile(provider: "muse", id: id, options: ["alias": "Fixture", "timezone": "Asia/Shanghai"], route: nil)
        XCTAssertTrue(file.pendingCleanup.isEmpty)
        XCTAssertEqual(try file.openSession(provider: "muse", id: id)["uuid"] as? String, id)
        XCTAssertEqual(file.accounts.first?["authState"] as? String, "logged_out")
    }

    func testQuotaKeepsNativeObservationAndRejectsStaleRouting() throws {
        let id = "8915f479-4e7e-42b3-b313-83430010883d"
        var file = ManagerAccountFile(document: [:], accounts: [["providerId": "muse", "uuid": id, "authState": "authenticated"]])
        let context = try file.routingIdentity(provider: "muse", id: id)
        try file.applyNativeQuota(id: id, context: context, quota: ["tier": "Fixture", "percentUsed": 27,
                                                                  "usageObserved": true, "window": "week", "resetsAtMs": 0])
        XCTAssertEqual(file.accounts[0]["quotaPercent"] as? Int, 73)
        let page: [String: Any] = ["authenticated": true, "quotaText": "已用 31%", "quotaPercent": 69, "observation": "loaded"]
        XCTAssertEqual(try file.applyPageQuota(provider: "muse", id: id, context: context, result: page), "native_retained")
        XCTAssertEqual(file.accounts[0]["quotaText"] as? String, "已用 27%")
        let baselineObservation = try XCTUnwrap(file.accounts[0]["quotaObservation"] as? [String: Any])
        try file.applyNativeQuota(id: id, context: context, quota: ["tier": "Fixture", "percentUsed": 0,
                                                                  "usageObserved": false, "window": "day"])
        let unobserved = try XCTUnwrap(file.accounts[0]["quotaObservation"] as? [String: Any])
        XCTAssertEqual(unobserved["checkedAtMs"] as? Int64, baselineObservation["checkedAtMs"] as? Int64)
        XCTAssertEqual(unobserved["window"] as? String, "week")
        XCTAssertEqual(unobserved["usageNotObserved"] as? Bool, true)
        XCTAssertEqual(file.accounts[0]["quotaText"] as? String, "已用 27%")
        try file.applyNativeQuota(id: id, context: context, quota: NSNull())
        XCTAssertEqual((file.accounts[0]["quotaObservation"] as? [String: Any])?["stale"] as? Bool, true)
        let incompletePage: [String: Any] = ["authenticated": true, "quotaText": "套餐", "observation": "loaded"]
        XCTAssertEqual(try file.applyPageQuota(provider: "muse", id: id, context: context, result: incompletePage), "not_updated")
        XCTAssertEqual(file.accounts[0]["quotaText"] as? String, "已用 27%")
        XCTAssertEqual(try file.applyPageQuota(provider: "muse", id: id, context: context, result: page), "updated")
        XCTAssertEqual(file.accounts[0]["quotaText"] as? String, "已用 31%")
        let pageObservation = try XCTUnwrap(file.accounts[0]["quotaObservation"] as? [String: Any])
        XCTAssertEqual(pageObservation["source"] as? String, "page")
        XCTAssertEqual(pageObservation["percentUsed"] as? Int, 31)
        XCTAssertEqual(pageObservation["stale"] as? Bool, false)
        file.accounts[0]["timezone"] = "Asia/Shanghai"
        XCTAssertThrowsError(try file.applyPageQuota(provider: "muse", id: id, context: context, result: page))
    }

    func testMuseFlightQuotaPersistsWithoutNumericTypeCoercion() throws {
        let id = "8915f479-4e7e-42b3-b313-83430010883d"
        var file = ManagerAccountFile(document: [:], accounts: [["providerId": "muse", "uuid": id, "authState": "authenticated"]])
        let context = try file.authenticatedRouting(provider: "muse", id: id)
        let quota = try XCTUnwrap(MuseQuota.flight(
            #"1:{"success":true,"result":{"subscription":{"usage":{"percent_used":27,"resets_at":1700000000}}}}"#))
        try file.applyNativeQuota(id: id, context: context, quota: quota)
        let observation = try XCTUnwrap(file.accounts[0]["quotaObservation"] as? [String: Any])
        XCTAssertEqual(file.accounts[0]["quotaText"] as? String, "已用 27%")
        XCTAssertEqual(observation["resetsAtMs"] as? UInt64, 1_700_000_000_000)
        let invalidValues: [Any] = [true, "27", 27.5, 101]
        for invalid in invalidValues {
            var invalidQuota = quota
            invalidQuota["percentUsed"] = invalid
            XCTAssertThrowsError(try file.applyNativeQuota(id: id, context: context, quota: invalidQuota))
        }
        XCTAssertEqual(file.accounts[0]["quotaText"] as? String, "已用 27%")
    }

    func testMuseUnreadContractAndStaleRoutingKeepPriorBadge() throws {
        let id = "8915f479-4e7e-42b3-b313-83430010883d"
        var file = ManagerAccountFile(document: [:], accounts: [["providerId": "muse", "uuid": id, "authState": "authenticated"]])
        let context = try file.authenticatedRouting(provider: "muse", id: id)
        func parse(_ body: String) throws -> UInt64 {
            try MuseAccountReader.parseUnreadCount(Data(body.utf8)).uint64Value
        }
        XCTAssertEqual(try parse(#"{"ok":true,"result":{"unread_count":7}}"#), 7)
        XCTAssertEqual(try parse(#"{"count":0}"#), 0)
        for body in [#"{"ok":false,"count":0}"#, #"{"error":"unavailable","count":0}"#,
                     #"{"count":true}"#, #"{"count":"0"}"#, #"{"count":-1}"#, "<html>"] {
            XCTAssertThrowsError(try parse(body))
        }
        try file.applyUnread(provider: "muse", id: id, context: context, count: 7)
        file.accounts[0]["timezone"] = "Asia/Shanghai"
        XCTAssertThrowsError(try file.applyUnread(provider: "muse", id: id, context: context, count: 0))
        XCTAssertEqual(file.accounts[0]["hasUnreadReply"] as? Bool, true)
    }

    func testTaskNotificationsAreScopedAndDeduplicated() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "accounts.json")
        let id = "8915f479-4e7e-42b3-b313-83430010883d"
        var file = ManagerAccountFile(document: [:], accounts: [["providerId": "muse", "uuid": id,
            "authState": "authenticated", "taskNotifications": true]])
        let context = try file.routingIdentity(provider: "muse", id: id)
        let expiry = Int64(Date.now.addingTimeInterval(600).timeIntervalSince1970 * 1_000)
        let observation: [String: Any] = ["completed": ["done"], "pending": [
            ["id": "approval", "status": "pending", "sessionScopeId": "fixture", "expiresAtMs": expiry,
             "choices": [["decision": "deny"], ["decision": "allow_always"]]],
            ["id": "expired", "status": "pending", "sessionScopeId": "fixture", "expiresAtMs": 1]
        ]]
        let notices = try file.applyTaskObservation(provider: "muse", id: id, context: context,
            automatic: false, active: false, observed: observation)
        XCTAssertEqual(notices.count, 2)
        let shortcut = try XCTUnwrap(notices.last?["approval"] as? [String: Any])
        XCTAssertEqual(shortcut["uuid"] as? String, id)
        XCTAssertEqual(shortcut["allow"] as? Bool, false)
        XCTAssertEqual(shortcut["deny"] as? Bool, true)
        XCTAssertEqual(file.accounts[0]["hasUnreadReply"] as? Bool, true)
        XCTAssertEqual(file.accounts[0]["pendingApprovalCount"] as? Int, 1)
        try file.save(url)
        var restarted = try ManagerAccountFile.load(url)
        XCTAssertTrue(try restarted.applyTaskObservation(provider: "muse", id: id, context: context,
            automatic: true, active: false, observed: observation).isEmpty)
        XCTAssertEqual(restarted.accounts[0]["hasUnreadReply"] as? Bool, true)

        restarted.accounts[0]["taskNotifications"] = false
        XCTAssertThrowsError(try restarted.applyTaskObservation(provider: "muse", id: id, context: context,
            automatic: true, active: false, observed: ["completed": ["new-after-resume"]]))
        XCTAssertEqual(restarted.accounts[0]["taskNoticeKeys"] as? [String], file.accounts[0]["taskNoticeKeys"] as? [String])
    }

    func testApprovalHardDenyAppliesToListAndWriteRevalidation() throws {
        let decision = try JSONDecoder().decode(MuseApprovals.Decision.self, from: Data("""
        {"approvalId":"fixture","sessionScopeId":"scope","expiresAtMs":200,"decision":"allow_once",
         "permanentConfirmed":false}
        """.utf8))
        var detail: [String: Any] = ["approval_id": "fixture", "status": "pending", "session_scope_id": "scope",
            "request_expires_at_ms": 200, "tool_id": "read_document",
            "target": ["entity_id": "document_fixture"],
            "decision_options": ["allow_once", "deny", ["kind": "allow_always", "label": ["scope": "entity"]]]]
        XCTAssertTrue(decision.stillMatches(detail, now: 100))
        XCTAssertEqual(MuseApprovals.pending(["pending": [detail]])?.first?.choices.map(\.decision),
                       ["allow_once", "deny", "allow_always"])
        var conflicting = detail
        conflicting["scope"] = ["session_scope_id": "another-session"]
        XCTAssertFalse(decision.stillMatches(conflicting, now: 100))
        XCTAssertEqual(MuseApprovals.pending(["pending": [conflicting]])?.first?.choices.count, 0)
        XCTAssertFalse(decision.stillMatches(["session_scope_id": "another-session", "result": ["approval": detail]], now: 100))
        let receipt = ["approval_id": "fixture", "decision": "allow_once", "status": "approved"]
        XCTAssertTrue(decision.acknowledges(["result": receipt]))
        XCTAssertFalse(decision.acknowledges(["session_scope_id": "another-session", "result": receipt]))
        for (field, value) in [("tool_id", "delete_account"), ("action_label", "重置密码"), ("approval_type", "payment")] {
            var blocked = detail
            blocked[field] = value
            XCTAssertFalse(decision.stillMatches(blocked, now: 100))
            XCTAssertEqual(MuseApprovals.pending(["pending": [blocked]])?.first?.choices.map(\.decision), ["deny"])
        }
        detail["display"] = ["action_label": "sign_out"]
        XCTAssertFalse(decision.stillMatches(detail, now: 100))
    }

    func testApprovalRevalidatesOwnerAndNeverRepeatsRecordedDecision() throws {
        let id = "8915f479-4e7e-42b3-b313-83430010883d"
        let decision = try JSONDecoder().decode(MuseApprovals.Decision.self, from: Data("""
        {"approvalId":"fixture","sessionScopeId":"scope","expiresAtMs":200,"decision":"allow_always",
         "scope":"entity","permanentConfirmed":true,"binding":{"tool":"read_document","target":"document_fixture"}}
        """.utf8))
        try decision.validate()
        var detail: [String: Any] = ["approval_id": "fixture", "status": "pending", "session_scope_id": "scope",
            "request_expires_at_ms": 200, "tool_id": "read_document", "target": ["entity_id": "document_fixture"],
            "decision_options": [["kind": "allow_always", "label": ["scope": "entity"]]]]
        XCTAssertTrue(decision.stillMatches(["result": ["approval": detail]], now: 100))
        for changed in [["tool_id": "different_tool"], ["entity_id": "different_target"], ["target": NSNull()]] as [[String: Any]] {
            XCTAssertFalse(decision.stillMatches(detail.merging(changed) { _, new in new }, now: 100))
        }
        XCTAssertFalse(decision.stillMatches(detail, now: 200))
        detail["session_scope_id"] = "other"
        XCTAssertFalse(decision.stillMatches(detail, now: 100))
        XCTAssertFalse(decision.acknowledges(detail))
        XCTAssertTrue(decision.acknowledges(["approval_id": "fixture", "decision": "allow_always", "status": "approved"]))
        let receipt: [String: Any] = ["approval_id": "fixture", "decision": "allow_always", "status": "approved"]
        XCTAssertFalse(decision.acknowledges(["ok": false, "result": ["approval": receipt]]))
        XCTAssertTrue(decision.acknowledges(["approval": ["ok": true, "approval": receipt]]))
        XCTAssertFalse(decision.acknowledges(["approval": ["ok": false, "approval": receipt]]))
        XCTAssertFalse(decision.stillMatches(["approval": ["error": "fixture", "approval": detail]], now: 100))
        XCTAssertFalse(decision.acknowledges(receipt.merging(["status": "denied"]) { _, value in value }))
        XCTAssertFalse(decision.acknowledges(receipt.merging(["session_scope_id": "other"]) { _, value in value }))
        XCTAssertFalse(decision.acknowledges(receipt.merging(["scope": ["session_scope_id": "other"]]) { _, value in value }))
        XCTAssertFalse(decision.stillMatches(["error": "fixture", "result": ["approval": detail]], now: 100))
        XCTAssertNil(MuseApprovals.pending(["pending": [detail, detail]]))

        var store = ManagerAccountFile(document: [:], accounts: [["providerId": "muse", "uuid": id, "authState": "authenticated"]])
        let context = try store.routingIdentity(provider: "muse", id: id)
        let auditKey = SymmetricKey(size: .bits256)
        try store.recordApproval(id: id, context: context, decision: decision, confirm: false, auditKey: auditKey)
        XCTAssertThrowsError(try store.recordApproval(id: id, context: context, decision: decision, confirm: false, auditKey: auditKey))
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appending(path: "accounts.json")
        try store.save(path)
        store = try ManagerAccountFile.load(path)
        XCTAssertEqual(try store.pendingApprovalReviews(id: id, auditKey: auditKey).count, 1)
        let pending: [String: Any] = ["ok": true, "items": [["id": "fixture", "choices": [["decision": "deny"]]],
                                                             ["id": "another", "choices": [["decision": "deny"]]]]]
        func displayedItems(_ file: ManagerAccountFile, account: String, routing: Data) throws -> [[String: Any]] {
            let result = try file.approvalListForDisplay(pending, account: account, context: routing, auditKey: auditKey)
            return try XCTUnwrap(result["items"] as? [[String: Any]])
        }
        var items = try displayedItems(store, account: id, routing: context)
        XCTAssertEqual(items[0]["localSubmissionState"] as? String, "unresolved")
        XCTAssertEqual((items[0]["choices"] as? [[String: Any]])?.count, 0)
        XCTAssertNil(items[1]["localSubmissionState"])

        struct LegacyAudit: Codable {
            struct Entry: Codable {
                let decisionDigest: String
                let reservedAt: Int64
            }
            let version: Int
            let entries: [String: Entry]
        }
        let currentAudit = try XCTUnwrap(store.document["approvalAuditV1"] as? [String: Any])
        let legacy = try JSONDecoder().decode(LegacyAudit.self, from: JSONSerialization.data(withJSONObject: currentAudit))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let legacyPayload = try encoder.encode(legacy)
        var legacyAudit = try XCTUnwrap(JSONSerialization.jsonObject(with: legacyPayload) as? [String: Any])
        legacyAudit["tag"] = Data(HMAC<SHA256>.authenticationCode(for: legacyPayload, using: auditKey)).base64EncodedString()
        var legacyStore = store
        legacyStore.document["approvalAuditV1"] = legacyAudit
        XCTAssertTrue(try legacyStore.pendingApprovalReviews(id: id, auditKey: auditKey).isEmpty)
        XCTAssertEqual(try displayedItems(legacyStore, account: id, routing: context)[0]["localSubmissionState"] as? String, "unresolved")

        let other = "b915f479-4e7e-42b3-b313-83430010883d"
        store.accounts.append(["providerId": "muse", "uuid": other, "authState": "authenticated"])
        let otherContext = try store.routingIdentity(provider: "muse", id: other)
        XCTAssertTrue(try store.pendingApprovalReviews(id: other, auditKey: auditKey).isEmpty)
        XCTAssertNil(try displayedItems(store, account: other, routing: otherContext)[0]["localSubmissionState"])
        XCTAssertThrowsError(try displayedItems(store, account: id, routing: otherContext))
        var corrupted = store
        var audit = try XCTUnwrap(corrupted.document["approvalAuditV1"] as? [String: Any])
        audit["entries"] = [:]
        corrupted.document["approvalAuditV1"] = audit
        XCTAssertThrowsError(try corrupted.pendingApprovalReviews(id: id, auditKey: auditKey))
        XCTAssertThrowsError(try displayedItems(corrupted, account: id, routing: context))
        XCTAssertThrowsError(try corrupted.recordApproval(id: id, context: context, decision: decision, confirm: true, auditKey: auditKey))
        var modifiedMirror = store
        let attempts = try XCTUnwrap(modifiedMirror.document["approvalAttempts"] as? [String: Bool])
        modifiedMirror.document["approvalAttempts"] = attempts.mapValues { _ in true }
        XCTAssertThrowsError(try displayedItems(modifiedMirror, account: id, routing: context))
        XCTAssertThrowsError(try store.recordApproval(id: id, context: context, decision: decision, confirm: true,
                                                      auditKey: SymmetricKey(size: .bits256)))
        let differentTarget = try JSONDecoder().decode(MuseApprovals.Decision.self, from: Data("""
        {"approvalId":"fixture","sessionScopeId":"scope","expiresAtMs":200,"decision":"allow_always",
         "scope":"entity","permanentConfirmed":true,"binding":{"tool":"read_document","target":"different_target"}}
        """.utf8))
        XCTAssertThrowsError(try store.recordApproval(id: id, context: context, decision: differentTarget, confirm: true,
                                                      auditKey: auditKey))
        try store.recordApproval(id: id, context: context, decision: decision, confirm: true, auditKey: auditKey)
        XCTAssertTrue(try store.pendingApprovalReviews(id: id, auditKey: auditKey).isEmpty)
        items = try displayedItems(store, account: id, routing: context)
        XCTAssertEqual(items[0]["localSubmissionState"] as? String, "confirmed")
        XCTAssertThrowsError(try store.recordApproval(id: id, context: context, decision: decision, confirm: true, auditKey: auditKey))
        try store.save(path)
        let contents = try String(contentsOf: path, encoding: .utf8)
        XCTAssertFalse(contents.contains("allow_always"))
        XCTAssertFalse(contents.contains("fixture"))
    }

    @MainActor
    func testMuseApprovalBudgetSurvivesRestartAndSeparatesAccountsAndTasks() throws {
        let account = UUID().uuidString.lowercased()
        let other = UUID().uuidString.lowercased()
        let key = SymmetricKey(size: .bits256)
        var store = ManagerAccountFile(document: [:], accounts: [account, other].map {
            ["providerId": "muse", "uuid": $0, "authState": "authenticated"]
        })
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appending(path: "accounts.json")

        func reserve(_ index: Int, account: String, run: String = "task_fixture", tool: String = "tool_fixture",
                     decision action: String = "allow_once") throws {
            let decision = try JSONDecoder().decode(MuseApprovals.Decision.self, from: Data("""
                {"approvalId":"approval-\(index)","sessionScopeId":"session_fixture","expiresAtMs":400,
                "decision":"\(action)","permanentConfirmed":false}
                """.utf8))
            let budget = try decision.budgetScope(in: ["run_id": run, "tool_id": tool])
            let context = try store.routingIdentity(provider: "muse", id: account)
            try store.recordApproval(id: account, context: context, decision: decision, confirm: false,
                                     auditKey: key, budget: budget)
        }

        for index in 0..<5 { try reserve(index, account: account) }
        try store.save(path)
        store = try ManagerAccountFile.load(path)
        XCTAssertThrowsError(try reserve(5, account: account))
        for index in 5..<20 { try reserve(index, account: account, tool: "another-tool-\(index / 5)") }
        XCTAssertThrowsError(try reserve(20, account: account, tool: "new-tool"))
        try reserve(20, account: account, decision: "deny")
        try reserve(21, account: account, run: "other_task")
        try reserve(0, account: other)
        let contents = try String(contentsOf: path, encoding: .utf8)
        XCTAssertFalse(contents.contains("task_fixture"))
        XCTAssertFalse(contents.contains("tool_fixture"))
    }

    @MainActor
    func testNativeSessionCachePreservesLegacyRowsAcrossRestarts() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = "hark:8915f479-4e7e-42b3-b313-83430010883d"
        let accountFile = directory.appending(path: "accounts.json")
        let saved = directory.appending(path: "sessions-cache-v2.json")
        let legacy: [[Any]] = [[key, ["items": [["id": "hark-project", "title": "Fixture", "updatedAtMs": NSNull()]],
                                      "fetchedAt": 1_700_000_000_000]]]
        try JSONSerialization.data(withJSONObject: legacy).write(to: saved)
        let initial = ManagerSessionCache(nextTo: accountFile)
        XCTAssertEqual(initial.entries(key: key).first?["title"] as? String, "Fixture")
        initial.replace(key: key, items: [["id": "../invalid", "title": "Discard"], ["id": "hark-project", "title": "Updated"]])
        let restarted = ManagerSessionCache(nextTo: accountFile)
        XCTAssertEqual(restarted.entries(key: key).compactMap { $0["title"] as? String }, ["Updated"])
        restarted.removeUnavailable(eligible: [])
        XCTAssertTrue(ManagerSessionCache(nextTo: accountFile).entries(key: key).isEmpty)
    }

    @MainActor
    func testMissingLegacyCacheScansOncePerProcessAndRemainsRetryableOnRestart() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let accountFile = directory.appending(path: "accounts.json")
        let keys: Set<String> = ["hark:8915f479-4e7e-42b3-b313-83430010883d"]
        let cache = ManagerSessionCache(nextTo: accountFile)
        var reads = 0
        for _ in 0..<2 {
            await cache.migrateLegacy(eligible: { keys }, known: { keys }) { reads += 1; return .missing }
        }
        XCTAssertEqual(reads, 1)
        let restarted = ManagerSessionCache(nextTo: accountFile)
        await restarted.migrateLegacy(eligible: { keys }, known: { keys }) { reads += 1; return .text("[]") }
        XCTAssertEqual(reads, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appending(path: "sessions-cache-v2-tauri-imported").path))
    }

    @MainActor
    func testPartialLegacyCacheRescansWhenWaitingAccountSignsIn() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let accountFile = directory.appending(path: "accounts.json")
        let first = "hark:8915f479-4e7e-42b3-b313-83430010883d"
        let second = "hark:9473b732-2493-40c2-b2de-6e45a1813116"
        let keys: Set<String> = [first, second]
        var eligible: Set<String> = [first]
        let raw = """
        [["\(first)",{"items":[{"id":"a","title":"First"}],"fetchedAt":1700000000000}],
         ["\(second)",{"items":[{"id":"b","title":"Second"}],"fetchedAt":1700000000000}]]
        """
        let cache = ManagerSessionCache(nextTo: accountFile)
        var reads = 0
        for _ in 0..<2 {
            await cache.migrateLegacy(eligible: { eligible }, known: { keys }) { reads += 1; return .text(raw) }
        }
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(cache.entries(key: first).first?["title"] as? String, "First")
        XCTAssertTrue(cache.entries(key: second).isEmpty)
        eligible.insert(second)
        await cache.migrateLegacy(eligible: { eligible }, known: { keys }) { reads += 1; return .text(raw) }
        XCTAssertEqual(reads, 2)
        let restarted = ManagerSessionCache(nextTo: accountFile)
        XCTAssertEqual(restarted.entries(key: second).first?["title"] as? String, "Second")
        await restarted.migrateLegacy(eligible: { eligible }, known: { keys }) { reads += 1; return .unavailable }
        XCTAssertEqual(reads, 2)
    }

    @MainActor
    func testUnavailableLegacyCacheBacksOffAndAllowsAnotherAccountState() async {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = "hark:8915f479-4e7e-42b3-b313-83430010883d"
        let second = "hark:9473b732-2493-40c2-b2de-6e45a1813116"
        let keys: Set<String> = [first, second]
        var eligible: Set<String> = [first]
        let cache = ManagerSessionCache(nextTo: directory.appending(path: "accounts.json"))
        var reads = 0
        for _ in 0..<2 {
            await cache.migrateLegacy(eligible: { eligible }, known: { keys }) { reads += 1; return .unavailable }
        }
        XCTAssertEqual(reads, 1)
        eligible.insert(second)
        await cache.migrateLegacy(eligible: { eligible }, known: { keys }) { reads += 1; return .missing }
        XCTAssertEqual(reads, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appending(path: "sessions-cache-v2-tauri-imported").path))
    }

    func testMuseNoiseMatchesOriginalWireTranscript() throws {
        let payload = try MuseWire.encode([.init(number: 1, value: .bytes(Data(repeating: 0xaa, count: 32)))])
        let ephemeral = try MuseNoiseInitiator.Key(rawRepresentation: Data(repeating: 0x11, count: 32))
        let handshake = try MuseNoiseInitiator.Key(rawRepresentation: Data(repeating: 0x22, count: 32))
        var initiator = MuseNoiseInitiator()
        XCTAssertEqual(try initiator.message1(payload, ephemeral: ephemeral), hex("7b4e909bbe7ffe44c465a220037d608ee35897d31ef972f07f74892cb0f73f130a20aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"))
        XCTAssertEqual(try initiator.readMessage2(hex("7b0d47d93427f8311160781c7c733fd89f88970aef490d8aa0ee19a4cb8a1b1476c390387466635d58f0323bdcbe69099601a1a274074852c87a5a56adbc2200a3462475954a71468d1b52d5687d02764389e1e5df3cab06fce7d2bd6520dc246325f026035dde1b5f0c6d0b0947679c")), Data("attestation-test".utf8))
        XCTAssertEqual(try initiator.message3(Data(), handshakeKey: handshake), hex("b9cb19690dfcfb9a42e033388870388167c822982ffe1d4ef4c15a4d3e5d9d41ec6f97cf8bf9372771046e4e7565101391f6247bb3880ce9999f63d88baa3d56"))
        XCTAssertEqual(initiator.transcriptHash, hex("db5e769dabe91a9a560ffc1fb1e1891442a8aab2c0ea92ce5c356c02c63bfa38"))
        var pair = try initiator.split()
        var remoteReceive = MuseNoiseCipher(key: SymmetricKey(data: hex("eb2fe0bed643c43335b1354ec654dc80e37916a5b95f315e54435ddd476ef060")))
        var remoteSend = MuseNoiseCipher(key: SymmetricKey(data: hex("f6363bb26e6e9cb20ac77b14b6ec4ee9c92f3f1d9d1397468bb4ea23bed9d1d8")))
        XCTAssertEqual(try remoteReceive.open(pair.send.seal(payload)), payload)
        XCTAssertEqual(try pair.receive.open(remoteSend.seal(payload)), payload)
        XCTAssertThrowsError(try pair.receive.open(Data([1])))
        XCTAssertThrowsError(try pair.receive.open(remoteSend.seal(payload)))
        XCTAssertThrowsError(try MuseWire.decode(Data([0x0a, 0x04, 0x0f])))
    }

    func testMuseTransportMatchesOriginalFrameVectors() throws {
        let send = MuseNoiseCipher(key: SymmetricKey(data: hex("eb2fe0bed643c43335b1354ec654dc80e37916a5b95f315e54435ddd476ef060")))
        let receive = MuseNoiseCipher(key: SymmetricKey(data: hex("f6363bb26e6e9cb20ac77b14b6ec4ee9c92f3f1d9d1397468bb4ea23bed9d1d8")))
        var transport = MuseTransport(send: send, receive: receive)
        let (stream, frames) = try transport.request(path: "/api/ping", verb: "POST", headers: [
            ("Content-Type", "application/json"), ("x-request-id", "00000000-0000-4000-8000-000000000000"),
            ("x-app-id", "hatch-web"), ("Accept-Language", "en-US")
        ], body: Data(#"{"presence":"visible"}"#.utf8), fragmentID: 0x0807060504030201)
        XCTAssertEqual(stream, 1)
        XCTAssertEqual(frames, [hex("13190a523823dfbc0a6937205cf1ea5ef4f67af57e05b62b6f1f3325637490c52b1424a6f8cef26b530ecf52a5c984a4c24b549d1a80f5a2731c76de547c1e7f1f43832bc99e6266ebbba906a95f7c2f654c4f0608689fcfdfa609703f5c16aa7212bf3fdf6d089f1171342a4519b0e23cdc713424ee45fb8efffbeeb13c5738b59e15c7d29aa47084bc193218afaac09b21d92d47f2daf75df962db1e1aaf1442a707f15dc5cb1c501b87bdf83297fcaf3bf829488ff40f799b00899c1c83e979f2e62163ce4d5447405f864f4a7b039e524962f1869138ef020d77da")])
        let reply = try XCTUnwrap(transport.response(hex("7bcaf57c1d8f0be31c2813731c6096f1bcbfa9fbe7d6b52a268a62512485af22abcd8ac9dfd70b")))
        XCTAssertEqual(reply.status, 200)
        XCTAssertEqual(reply.stream, stream)
        XCTAssertTrue(reply.end)
        XCTAssertEqual(reply.body, Data("{}".utf8))
    }

    func testMuseHistoryAndArtifactsRequireConversationOwnership() throws {
        let thread = try XCTUnwrap(UUID(uuidString: "9473b732-2493-40c2-b2de-6e45a1813116"))
        let other = UUID()
        let history = Data("""
        {"result":{"session_id":"\(thread.uuidString)","chat_events":[
          {"seq":2,"event_name":"message.assistant","message_id":"a","reply_to_message_id":"u",
           "visibility":"public","occurred_at_ms":200,"payload":{"status":"completed"}},
          {"seq":1,"event_name":"message.user","message_id":"u","payload":{}}
        ]}}
        """.utf8)
        let observed = try XCTUnwrap(MuseAccountReader.historyCompletion(history, thread: thread, after: 100))
        XCTAssertEqual(observed, "a")
        XCTAssertNil(try XCTUnwrap(MuseAccountReader.historyCompletion(history, thread: thread, after: 201)))
        let unmatched = MuseAccountReader.historyCompletion(history, thread: other, after: 100)
        XCTAssertTrue(unmatched == nil)
        let artifacts = Data("""
        {"items":[
          {"thread_id":"\(thread.uuidString)","id":"a","name":"folder/report.pdf?hidden=token"},
          {"session_id":"\(thread.uuidString)","thread_id":"\(other.uuidString)","id":"b","name":"other.pdf"},
          {"id":"c","name":"unscoped.pdf"}
        ]}
        """.utf8)
        let report = try MuseAccountReader.artifacts(artifacts, thread: thread)
        XCTAssertEqual(report["names"] as? [String], ["report.pdf"])
        XCTAssertEqual(report["unscoped"] as? Int, 1)
    }

    func testMuseTaskObservationUsesLiveCompletionOnly() {
        var watch = MuseWatchTracker()
        for line in [
            #"{"type":"event","event":"message.assistant","seq":1,"payload":{"message_id":"history","status":"completed"}}"#,
            #"{"type":"event","event":"delta.message_start","seq":2,"payload":{"message_id":"live"}}"#,
            #"{"type":"event","event":"delta.message_done","seq":3,"payload":{"message_id":"live","status":"completed"}}"#,
            #"{"type":"event","event":"agent.status","seq":4,"payload":{"activity_code":"needs_approval"}}"#,
            #"{"type":"event","event":"agent.status","seq":4,"payload":{"activity_code":"online"}}"#
        ] { watch.observe(Data(line.utf8)) }
        XCTAssertEqual(watch.completed, ["live"])
        XCTAssertEqual(watch.activity, "approval")
    }

    func testMuseQuotaDiscoveryAndFlightKeepUnobservedUsageDistinct() throws {
        let action = String(repeating: "a", count: 42)
        XCTAssertEqual(MuseQuota.action("createServerReference(\"\(action)\",null,\"fetchSubscriptionAction\")"), action)
        XCTAssertEqual(MuseQuota.chunkPaths("/_next/static/immutable/chunks/one.js static/chunks/two.js static/chunks/two.js"),
            ["/_next/static/immutable/chunks/one.js", "/_next/static/chunks/two.js"])
        XCTAssertNil(MuseQuota.flight(#"0:{"success":false,"subscription":{"tier":{"name":"Test"}}}"#))
        let tierOnly = try XCTUnwrap(MuseQuota.flight(#"0:{"success":true,"subscription":{"tier":{"name":"Test"}}}"#))
        XCTAssertEqual(tierOnly["usageObserved"] as? Bool, false)
        let zero = try XCTUnwrap(MuseQuota.flight(#"a:{"success":true,"subscription":{"usage":{"percent_used":0,"resets_at":1700000000}}}"#))
        XCTAssertEqual(zero["usageObserved"] as? Bool, true)
        XCTAssertEqual(zero["percentUsed"] as? Int64, 0)
        XCTAssertEqual(zero["resetsAtMs"] as? Int64, 1_700_000_000_000)
    }

    func testHarkProofRequiresOwnedCompleteText() {
        var tracker = HarkReplyTracker(conversation: "sample", requiresScopedCompletion: true)
        let unscoped = #"{"type":"snapshot","data":{"messages":{"r":{"role":"assistant","jobStatus":"completed","text":"sample text"}}}}"#
        tracker.apply(Data(unscoped.utf8), polling: true)
        XCTAssertTrue(tracker.completedText("r") == nil)
        let empty = #"{"type":"snapshot","conversationId":"sample","data":{"messages":{"r":{"role":"assistant","jobStatus":"completed"}}}}"#
        tracker.apply(Data(empty.utf8), polling: true)
        XCTAssertTrue(tracker.completedText("r") == nil)
        let complete = unscoped.replacingOccurrences(of: #""data":{"messages""#, with: #""conversationId":"sample","data":{"messages""#)
        tracker.apply(Data(complete.utf8), polling: true)
        XCTAssertTrue(tracker.completedText("r") == "sample text" && tracker.completedText("another-send") == nil)
        for field in [#""conversation_id":"another""#, #""isStreaming":true"#, #""messageId":"another-send""#] {
            var contradicted = tracker
            let frame = complete.replacingOccurrences(of: #""role":"assistant""#,
                                                       with: #""role":"assistant","# + field)
            contradicted.apply(Data(frame.utf8), polling: true)
            XCTAssertTrue(contradicted.rejectedFrame && contradicted.completedText("r") == nil,
                         "A contradictory message row left an earlier completion usable as proof")
        }
        var conflictingTerminal = tracker
        conflictingTerminal.apply(Data(complete.replacingOccurrences(of: #""completed""#, with: #""failed""#).utf8), polling: true)
        XCTAssertTrue(conflictingTerminal.rejectedFrame && conflictingTerminal.completedText("r") == nil,
                     "A conflicting terminal state left the earlier completion usable as proof")
        conflictingTerminal.apply(Data(complete.utf8), polling: true)
        XCTAssertTrue(conflictingTerminal.rejectedFrame && conflictingTerminal.completedText("r") == nil,
                     "A later clean observation cannot replace contradictory evidence")
        tracker.apply(Data(complete.replacingOccurrences(of: "sample text", with: "changed text").utf8), polling: true)
        XCTAssertTrue(tracker.completedText("r") == nil)
    }

    func testHarkSendReceiptRequiresExactNonContradictoryOwnership() {
        func accepted(_ row: [String: Any]) -> Bool {
            HarkAccountReader.matchesSendReceipt(row, conversation: "thread", sendID: "send", responseID: "reply")
        }
        XCTAssertTrue(accepted(["responseMessageId": "reply"]))
        XCTAssertTrue(accepted(["conversation_id": "thread", "idempotency_key": "send"]))
        XCTAssertFalse(accepted(["conversationId": "thread", "userMessageId": "unrelated"]))
        XCTAssertFalse(accepted(["conversationId": "thread", "conversation_id": "other", "responseMessageId": "reply"]))
        XCTAssertFalse(accepted(["responseMessageId": "reply", "response_message_id": "other"]))
        XCTAssertFalse(accepted(["idempotencyKey": "send", "responseMessageId": "other"]))
        XCTAssertFalse(accepted(["idempotencyKey": "send", "idempotency_key": 1]))
        XCTAssertFalse(accepted(["responseMessageId": "reply", "success": false]))
    }

    func testHarkReadOnlyReconciliationRequiresAnExplicitlyOwnedReply() {
        var proof = HarkReplyTracker(conversation: "thread", requiresScopedCompletion: true)
        proof.apply(Data(#"{"type":"snapshot","data":{"messages":{"reply":{"role":"assistant","jobStatus":"running"}}}}"#.utf8),
                    polling: true)
        XCTAssertFalse(proof.sawOwnedReply("reply"))
        let scoped = #"{"type":"snapshot","conversationId":"thread","data":{"messages":{"reply":{"role":"assistant","jobStatus":"running"}}}}"#
        proof.apply(Data(scoped.utf8), polling: true)
        XCTAssertTrue(proof.sawOwnedReply("reply"))
        XCTAssertFalse(proof.sawOwnedReply("other"))
        XCTAssertNil(proof.completedText("reply"))

        let conflict = scoped.replacingOccurrences(of: #""role":"assistant""#,
                                                   with: #""role":"assistant","conversation_id":"other""#)
        proof.apply(Data(conflict.utf8), polling: true)
        XCTAssertFalse(proof.sawOwnedReply("reply"))
    }

    func testBoundedHarkRecoveryRead() async throws {
        enum Rejection: Error { case authorization }
        var attempts = 0
        let result = try await HarkRecoveryRead.poll(pause: {}) {
            attempts += 1
            if attempts == 1 { throw URLError(.notConnectedToInternet) }
            return 200
        }
        XCTAssertTrue(result == 200 && attempts == 2)

        attempts = 0
        do {
            let _: Int = try await HarkRecoveryRead.poll(pause: {}) {
                attempts += 1
                throw URLError(.timedOut)
            }
            XCTFail("A persistent network failure was treated as success")
        } catch let error as URLError { XCTAssertTrue(error.code == .timedOut && attempts == 2) }

        attempts = 0
        do {
            let _: Int = try await HarkRecoveryRead.poll(pause: {}) {
                attempts += 1
                throw Rejection.authorization
            }
            XCTFail("An authorization failure was treated as success")
        } catch Rejection.authorization { XCTAssertTrue(attempts == 1) }

        attempts = 0
        do {
            let _: Int = try await HarkRecoveryRead.poll(pause: { throw CancellationError() }) {
                attempts += 1
                return 200
            }
            XCTFail("A cancelled recovery issued a request")
        } catch is CancellationError { XCTAssertTrue(attempts == 0) }
    }

    func testHarkTimezoneUsesDeviceOnlyWhenNoAccountTimezoneIsConfigured() throws {
        let device = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        XCTAssertEqual(HarkAccountReader.accountTimezone(nil, device: device), "Asia/Shanghai")
        XCTAssertEqual(HarkAccountReader.accountTimezone("America/New_York", device: device), "America/New_York")
        XCTAssertEqual(HarkAccountReader.accountTimezone("UTC", device: device), "UTC")
    }

    func testHarkReadResponseValidation() throws {
        XCTAssertEqual(HarkAccountReader.authenticatedMainID(["main": ["id": "fixture-main"]]), "fixture-main")
        XCTAssertEqual(HarkAccountReader.authenticatedMainID(["id": "fixture-main", "conversationId": "fixture-main"]), "fixture-main")
        XCTAssertNil(HarkAccountReader.authenticatedMainID(["id": "fixture-main", "main": ["id": "other"]]))
        XCTAssertNil(HarkAccountReader.authenticatedMainID(["id": "fixture-main", "conversationId": 7]))
        XCTAssertNil(HarkAccountReader.authenticatedMainID(["id": "fixture-main", "ok": false]))
        XCTAssertEqual(HarkAccountReader.projectID(["conversation": ["id": "hello-world_2"]]), "hello-world_2")
        XCTAssertNil(HarkAccountReader.projectID(["id": "../other"]))
        XCTAssertEqual(HarkAccountReader.unreadCount(["result": ["unread_count": NSNumber(value: 3)]]), NSNumber(value: 3))
        XCTAssertNil(HarkAccountReader.unreadCount(["unreadCount": NSNumber(value: true)]))
        XCTAssertNil(HarkAccountReader.unreadCount(["error": "unavailable", "count": 0]))
    }

    func testHarkRecoveryKeepsNewerReplyAndVerifiesConversation() throws {
        var tracker = HarkReplyTracker(conversation: "fixture")
        let snapshot = """
        {"type":"snapshot","data":{"conversationId":"fixture","messages":{
          "a":{"role":"assistant","content":"First part"},
          "b":{"role":"user","content":"Exclude this"}
        }}}
        """
        let update = """
        {"type":"patches","data":[{"op":"message_update","id":"a","fields":{
          "content":"First part plus the full reply","jobStatus":"completed",
          "presentation":{"kind":"summary","summary":{"title":"Summary","body":"Card body"}}
        }}]}
        """
        let poll = """
        {"type":"snapshot","data":{"messages":[{"id":"a","role":"assistant","content":"First part",
          "files":[{"path":"private/path/report.pdf?token=hidden","contentType":"application/pdf"}]}]}}
        """
        tracker.apply(Data(snapshot.utf8), polling: false)
        tracker.apply(Data(update.utf8), polling: false)
        tracker.apply(Data(poll.utf8), polling: true)
        XCTAssertEqual(tracker.replies.map(\.id), ["a"])
        let reply = try XCTUnwrap(tracker.replies.first)
        XCTAssertEqual(reply.text, "First part plus the full reply")
        XCTAssertEqual(reply.card?.body, "Card body")
        XCTAssertTrue(reply.completed)
        XCTAssertTrue(reply.updatedByPoll)
        XCTAssertEqual(tracker.artifactNames, ["report.pdf"])
        XCTAssertTrue(tracker.sawSnapshot)
        XCTAssertFalse(tracker.rejectedFrame)
        XCTAssertEqual(tracker.completed, ["a"])
        XCTAssertEqual(tracker.taskActivity(partial: false), "idle")
        XCTAssertNil(tracker.taskActivity(partial: true))
        tracker.apply(Data(#"{"type":"patches","conversationId":"fixture","data":[{"op":"message_delete","id":"a"}]}"#.utf8), polling: false)
        XCTAssertTrue(tracker.completed.isEmpty)
        XCTAssertTrue(tracker.replies.isEmpty)
        tracker.apply(Data(snapshot.replacingOccurrences(of: "fixture", with: "another-account").utf8), polling: true)
        XCTAssertTrue(tracker.rejectedFrame)
        XCTAssertNil(tracker.taskActivity(partial: false))
    }

    func testOriginalLANBackupProofAndEnvelope() throws {
        let code = "diehao-lan:v1:192.168.1.7:5555:AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE"
        let pairing = try ManagerLanBackupWire.Pairing(code)
        XCTAssertEqual(pairing.code, code)
        let challenge = Data(repeating: 3, count: 32)
        let proof = hex("5b467229520640853ef0605376340c0fb03ca22a7a177d1573cc779371bea15d")
        XCTAssertEqual(pairing.proof(challenge), proof)
        XCTAssertTrue(pairing.authenticates(proof, challenge: challenge))
        XCTAssertFalse(pairing.authenticates(proof, challenge: Data(repeating: 4, count: 32)))
        var wrapped = try pairing.seal("test backup")
        XCTAssertEqual(wrapped, hex("cb50eba8555962dcf80ce24ce9f5781d4c30257e8caa43fe8500d6"))
        XCTAssertEqual(try pairing.open(wrapped), "test backup")
        wrapped[wrapped.startIndex] ^= 1
        XCTAssertThrowsError(try pairing.open(wrapped))
        XCTAssertThrowsError(try ManagerLanBackupWire.Pairing(code.replacingOccurrences(of: "192.168.1.7", with: "127.0.0.1")))
        let local = try XCTUnwrap(ManagerLanBackupWire.Address("192.168.1.8"))
        let subnet = try XCTUnwrap(ManagerLanBackupWire.Address("255.255.255.0"))
        XCTAssertTrue(ManagerLanBackupWire.WiFi(address: local, mask: subnet).contains(pairing.address))
    }

    func testDueProxyRefreshPreservesFailedSourceAndKeepsSuccessfulIdentity() async throws {
        let fixture = Data("""
        {"sources":[
          {"id":"bad","url":"https://bad.example.test/sub","refreshed_at":0},
          {"id":"ok","url":"https://ok.example.test/sub","refreshed_at":0},
          {"id":"early","url":"https://early.example.test/sub","refreshed_at":1}],
         "entries":[
          {"id":"keep-bad","uri":"https://old.example.test:443","source":"bad"},
          {"id":"keep-ok","uri":"https://good.example.test:443","source":"ok"}]}
        """.utf8)
        var pool = try JSONDecoder().decode(ManagerProxyPool.self, from: fixture)
        var visited: [String] = []
        let result = try await pool.refreshDue(now: 6 * 60 * 60) { url in
            let host = try XCTUnwrap(url.host)
            visited.append(host)
            let partial = host == "bad.example.test"
            let reply = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: partial ? 206 : 200,
                httpVersion: nil, headerFields: partial ? ["Content-Range": "bytes 0-39/90"] : nil))
            try ManagerProxyPool.validateSubscriptionResponse(reply)
            return ["https://good.example.test:443", "socks5://new.example.test:1080"]
        }
        XCTAssertEqual(visited, ["bad.example.test", "ok.example.test"])
        XCTAssertEqual(result.updated, 1)
        XCTAssertEqual(result.failed, 1)
        let expectedRefreshTimes: [UInt64] = [0, 6 * 60 * 60, 1]
        XCTAssertEqual(pool.sources.map(\.refreshedAt), expectedRefreshTimes)
        XCTAssertEqual(pool.entries.first { $0.id == "keep-bad" }?.uri, "https://old.example.test:443")
        XCTAssertEqual(pool.entries.first { $0.id == "keep-ok" }?.uri, "https://good.example.test:443")
        XCTAssertTrue(pool.entries.contains { $0.uri == "socks5://new.example.test:1080" && $0.source == "ok" })

        do {
            _ = try await pool.refreshDue(now: 6 * 60 * 60) { _ in throw CancellationError() }
            XCTFail("A cancelled subscription refresh must stop immediately")
        } catch is CancellationError {}
        XCTAssertEqual(pool.sources.map(\.refreshedAt), expectedRefreshTimes)
        XCTAssertEqual(pool.entries.first { $0.id == "keep-bad" }?.uri, "https://old.example.test:443")
    }

    func testProxySubscriptionCanRefreshAfterWallClockMovesBack() async throws {
        let fixture = Data("""
        {"sources":[{"id":"fixture","url":"https://feed.example.test/sub","refreshed_at":86400}],
         "entries":[{"id":"keep","uri":"https://entry.example.test:443","source":"fixture"}]}
        """.utf8)
        var pool = try JSONDecoder().decode(ManagerProxyPool.self, from: fixture)
        let correctedTime: UInt64 = 3600
        let result = try await pool.refreshDue(now: correctedTime) { url in
            XCTAssertEqual(url.host, "feed.example.test")
            return ["https://entry.example.test:443"]
        }
        XCTAssertEqual(result.updated, 1)
        XCTAssertEqual(result.failed, 0)
        XCTAssertEqual(pool.sources.first?.refreshedAt, correctedTime)
        XCTAssertEqual(pool.entries.first?.id, "keep")

        let immediate = try await pool.refreshDue(now: correctedTime) { _ in
            XCTFail("Successful recovery must restart the regular refresh interval")
            return []
        }
        XCTAssertEqual(immediate.updated, 0)
        XCTAssertEqual(immediate.failed, 0)
    }

    func testProxyPoolInputAndRedactedRouting() throws {
        let input = "http://example.test; https://example.test:8443；socks5h://user:fixture@example.test:1080"
        let proxies = try ManagerProxyPool.parseLines(input)
        XCTAssertEqual(proxies.count, 3)
        XCTAssertEqual(try ManagerProxyEndpoint(proxies[0]).address, "http://example.test:80")
        let authenticated = try ManagerProxyEndpoint(proxies[2])
        XCTAssertEqual(authenticated.address, "socks5://example.test:1080")
        XCTAssertEqual(authenticated.username, "user")
        XCTAssertThrowsError(try ManagerProxyPool.parseLines("http://example.test; https://example.test/path"))
        XCTAssertThrowsError(try ManagerProxyPool.parseLines("http://user@example.test:8080"))
        XCTAssertTrue(ManagerPlatform.isNewer("v0.2.1", than: "0.2.0"))
        XCTAssertTrue(ManagerPlatform.isNewer(" ios-v0.2.1\n", than: "0.2.0"))
        XCTAssertFalse(ManagerPlatform.isNewer("ios-v0.2.1", than: "0.2.1"))
        XCTAssertNil(ManagerPlatform.updateURL("https://github.com.example.test/file.ipa"))
        XCTAssertNil(ManagerProxyMeasurement.exitReport(["ip": "not-an-ip"]))
        let exit = try XCTUnwrap(ManagerProxyMeasurement.exitReport(["ip": "192.0.2.1",
            "location": ["country": "Fixture"], "risk": ["is_proxy": false, "is_datacenter": true, "is_vpn": 1]]))
        XCTAssertEqual(exit["ip"] as? String, "192.0.2.1")
        XCTAssertEqual(exit["proxy"] as? Bool, false)
        XCTAssertEqual(exit["datacenter"] as? Bool, true)
        XCTAssertTrue(exit["vpn"] is NSNull)
    }

    private func hex(_ value: String) -> Data {
        let bytes = Array(value.utf8)
        return Data(stride(from: 0, to: bytes.count, by: 2).map { index in
            let pair = String(decoding: bytes[index..<(index + 2)], as: UTF8.self)
            return UInt8(pair, radix: 16) ?? 0
        })
    }

    @MainActor
    func testBackupRestoreRequiresNewPreviewAfterLocalProxyPoolChanges() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "accounts.json")
        let id = try ManagerSnapshot.editFile(url) { file in
            let id = try file.reserveAccount(provider: "muse")
            try file.addProfile(provider: "muse", id: id, options: ["alias": "Existing fixture"], route: nil)
            return id
        }
        let controller = UIViewController()
        let sessions = ManagerSessions(presenter: controller, accountFile: url, onUpdate: { _, _, _, _ in }, onEvent: { _, _ in })
        let incoming = ManagerBackup.ProxyProfile(entryId: UUID().uuidString, endpoint: "http://incoming.test:80", requiresAuth: false)
        let local = ManagerBackup.ProxyProfile(entryId: UUID().uuidString, endpoint: "http://local.test:80", requiresAuth: false)
        let profile = ManagerBackup.Profile(providerId: "muse", uuid: id, alias: "Restored fixture",
            group: nil, timezone: nil, language: nil, lastMuseThread: nil, createdAtMs: 1,
            proxyEndpoint: nil, proxyRequiresAuth: false, proxyEnabled: nil, proxyPoolEntryId: nil)
        let backup = ManagerBackup(accounts: [profile], includesGroups: false, includesProxyEndpoints: true,
                                   proxyPool: [incoming], expiresAtMs: nil, credentials: nil)
        let password = UUID().uuidString
        let encrypted = try ManagerBackupCodec.encrypt(backup, password: password)
        let preview = try await sessions.backupPreview(encrypted: encrypted, password: password)
        let staleChecksum = try XCTUnwrap(preview["checksum"] as? String)
        try ManagerSnapshot.editFile(url) { file in
            file.document["restoredProxyPool"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode([local]))
        }
        let untouched = try Data(contentsOf: url)
        do {
            _ = try await sessions.restoreBackup(encrypted: encrypted, password: password, checksum: staleChecksum,
                                                 overwrite: true, confirmedCredentials: false)
            XCTFail("Restore accepted a preview taken before the local proxy pool changed")
        } catch let error as SessionError {
            XCTAssertEqual(error.message, "账号数据已变化，请重新预览")
        }
        XCTAssertEqual(try Data(contentsOf: url), untouched)

        let refreshed = try await sessions.backupPreview(encrypted: encrypted, password: password)
        let freshChecksum = try XCTUnwrap(refreshed["checksum"] as? String)
        XCTAssertNotEqual(freshChecksum, staleChecksum)
        _ = try await sessions.restoreBackup(encrypted: encrypted, password: password, checksum: freshChecksum,
                                             overwrite: true, confirmedCredentials: false)
        XCTAssertEqual(try ManagerAccountFile.load(url).storedProxyPool, [local, incoming])

        try ManagerSnapshot.editFile(url) { $0.document["restoredProxyPool"] = "malformed fixture" }
        let malformed = try Data(contentsOf: url)
        do {
            _ = try await sessions.restoreBackup(encrypted: encrypted, password: password, checksum: freshChecksum,
                                                 overwrite: true, confirmedCredentials: false)
            XCTFail("Restore replaced an unreadable local proxy pool")
        } catch let error as SessionError {
            XCTAssertEqual(error.message, "本机备份代理池资料无法读取")
        }
        XCTAssertEqual(try Data(contentsOf: url), malformed)
    }

    @MainActor
    func testBackupExportRejectsUnreadableLocalProxyPool() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "accounts.json")
        try ManagerSnapshot.editFile(url) { file in
            file.document["restoredProxyPool"] = "malformed fixture"
        }
        let original = try Data(contentsOf: url)
        let controller = UIViewController()
        let sessions = ManagerSessions(presenter: controller, accountFile: url, onUpdate: { _, _, _, _ in }, onEvent: { _, _ in })
        do {
            _ = try await sessions.exportBackup(password: UUID().uuidString, includeGroups: false,
                                                includeProxyEndpoints: true, includeCredentials: false, expiryDays: 0)
            XCTFail("Export accepted an unreadable local proxy pool")
        } catch let error as SessionError {
            XCTAssertEqual(error.message, "本机备份代理池资料无法读取")
        }
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    func testBackupPreviewChecksManagedProxyIDWithoutReadingSecretsIntoEvidence() throws {
        let id = UUID().uuidString.lowercased()
        let incoming = ManagerBackup.ProxyProfile(entryId: id, endpoint: "http://backup.test:8080", requiresAuth: true)
        let file = ManagerAccountFile(document: ["version": 2], accounts: [])
        let backup = ManagerBackup(accounts: [], includesGroups: false, includesProxyEndpoints: true,
                                   proxyPool: [incoming], expiresAtMs: nil, credentials: nil)
        func pool(_ uri: String) throws -> [ManagerBackup.ProxyProfile] {
            let entries = [["id": id, "uri": uri]]
            let data = try JSONSerialization.data(withJSONObject: ["entries": entries, "sources": []])
            return try JSONDecoder().decode(ManagerProxyPool.self, from: data).backupProfiles(matching: [id])
        }
        let before = try file.backupPreview(backup, encrypted: "fixture", managedProxyProfiles: [])
        let equivalent = try pool("http://fixture-user:fixture-secret@backup.test:8080")
        XCTAssertEqual(equivalent, [incoming])
        let after = try file.backupPreview(backup, encrypted: "fixture", managedProxyProfiles: equivalent)
        XCTAssertNotEqual(before["checksum"] as? String, after["checksum"] as? String)
        let passwordChanged = try pool("http://fixture-user:different-secret@backup.test:8080")
        XCTAssertEqual(equivalent, passwordChanged)
        for uri in ["http://fixture-user:fixture-secret@other.test:8080", "http://backup.test:8080"] {
            let conflicting = try pool(uri)
            XCTAssertThrowsError(try file.backupPreview(backup, encrypted: "fixture", managedProxyProfiles: conflicting)) { error in
                XCTAssertEqual((error as? SessionError)?.message, "备份代理标识与本机代理池配置冲突")
            }
        }
    }

    func testBackupPreviewRejectsConflictingRestoredProxyPoolBeforeConfirmation() throws {
        let id = "07cb23ad-a26d-4804-aa29-a51f3c51ed2a"
        let local = ManagerBackup.ProxyProfile(entryId: id, endpoint: "http://local.test:80", requiresAuth: false)
        let equivalent = ManagerBackup.ProxyProfile(entryId: id.uppercased(), endpoint: local.endpoint, requiresAuth: false)
        let conflicting = ManagerBackup.ProxyProfile(entryId: id, endpoint: "http://backup.test:80", requiresAuth: false)
        let conflictingAuth = ManagerBackup.ProxyProfile(entryId: id, endpoint: local.endpoint, requiresAuth: true)
        let stored = try JSONSerialization.jsonObject(with: JSONEncoder().encode([local]))
        let existing = ManagerAccountFile(document: ["version": 2, "restoredProxyPool": stored], accounts: [])
        let empty = ManagerAccountFile(document: ["version": 2], accounts: [])
        var backup = ManagerBackup(accounts: [], includesGroups: false, includesProxyEndpoints: true,
                                   proxyPool: [equivalent], expiresAtMs: nil, credentials: nil)
        XCTAssertNoThrow(try existing.backupPreview(backup, encrypted: "fixture", managedProxyProfiles: []))
        var restored = existing
        try restored.mergeBackup(backup, overwrite: true)
        XCTAssertEqual(restored.storedProxyPool, [local])

        for (file, incoming) in [(existing, [conflicting]), (existing, [conflictingAuth]), (empty, [local, conflicting])] {
            backup.proxyPool = incoming
            XCTAssertThrowsError(try file.backupPreview(backup, encrypted: "fixture", managedProxyProfiles: [])) { error in
                XCTAssertEqual((error as? SessionError)?.message, "备份含已存在但资料不同的代理池标识")
            }
            var attemptedRestore = file
            XCTAssertThrowsError(try attemptedRestore.mergeBackup(backup, overwrite: true))
            XCTAssertEqual(attemptedRestore.storedProxyPool, file.storedProxyPool)
        }
    }

    func testBackupRestoreRejectsProxyBindingOwnedByAnotherAccountRegardlessOfUUIDCase() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appending(path: "accounts.json")
        let id = "07cb23ad-a26d-4804-aa29-a51f3c51ed2a"
        let owner = UUID().uuidString.lowercased()
        let endpoint = "http://fixture.test:8080"
        let restoredAccount = UUID().uuidString.lowercased()
        func backup(binding: String) throws -> ManagerBackup {
            let profile = ManagerBackup.Profile(providerId: "hark", uuid: restoredAccount, alias: "Fixture",
                group: nil, timezone: nil, language: nil, lastMuseThread: nil, createdAtMs: 1,
                proxyEndpoint: endpoint, proxyRequiresAuth: false, proxyEnabled: true, proxyPoolEntryId: binding)
            return try ManagerBackup(accounts: [profile], includesGroups: false, includesProxyEndpoints: true,
                proxyPool: [.init(entryId: id, endpoint: endpoint, requiresAuth: false)], expiresAtMs: nil, credentials: nil)
                .validated(now: .now, hasCredentialHeader: false)
        }
        let legacy = ManagerAccountFile(document: ["version": 2], accounts: [
            ["uuid": owner, "providerId": "muse", "alias": "Existing",
             "proxy": ["uri": endpoint, "poolEntryId": id.uppercased()]]
        ])
        try legacy.save(path)
        let original = try Data(contentsOf: path)
        let incoming = try backup(binding: id)
        XCTAssertThrowsError(try ManagerSnapshot.editFile(path) { file in
            try file.mergeBackup(incoming, overwrite: false)
        }) { error in
            XCTAssertEqual((error as? SessionError)?.message, "备份会让两个账号使用同一代理池条目，已保留原资料")
        }
        XCTAssertEqual(try Data(contentsOf: path), original)

        var fresh = ManagerAccountFile(document: ["version": 2], accounts: [])
        try fresh.mergeBackup(backup(binding: id.uppercased()), overwrite: false)
        XCTAssertEqual((fresh.accounts.first?["proxy"] as? [String: Any])?["poolEntryId"] as? String, id)
    }

    @MainActor
    func testMetadataRestoreWithProviderConflictRollsBackEarlierChanges() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "accounts.json")
        let (muse, hark) = try ManagerSnapshot.editFile(url) { file in
            let muse = try file.reserveAccount(provider: "muse")
            try file.addProfile(provider: "muse", id: muse, options: ["alias": "Existing Muse"], route: nil)
            let hark = try file.reserveAccount(provider: "hark")
            try file.addProfile(provider: "hark", id: hark, options: ["alias": "Existing Hark"], route: nil)
            return (muse, hark)
        }
        let untouched = try Data(contentsOf: url)
        let controller = UIViewController()
        let sessions = ManagerSessions(presenter: controller, accountFile: url, onUpdate: { _, _, _, _ in }, onEvent: { _, _ in })
        let profiles = [muse, hark].map { id in
            ManagerBackup.Profile(providerId: "muse", uuid: id, alias: "Restored fixture",
                group: nil, timezone: nil, language: nil, lastMuseThread: nil, createdAtMs: 1,
                proxyEndpoint: nil, proxyRequiresAuth: false, proxyEnabled: nil, proxyPoolEntryId: nil)
        }
        let backup = ManagerBackup(accounts: profiles, includesGroups: false, includesProxyEndpoints: false,
                                   proxyPool: nil, expiresAtMs: nil, credentials: nil)
        let password = UUID().uuidString
        let encrypted = try ManagerBackupCodec.encrypt(backup, password: password)
        let preview = try await sessions.backupPreview(encrypted: encrypted, password: password)
        XCTAssertEqual(preview["existing"] as? Int, 2)
        let checksum = try XCTUnwrap(preview["checksum"] as? String)
        do {
            _ = try await sessions.restoreBackup(encrypted: encrypted, password: password, checksum: checksum,
                                                 overwrite: true, confirmedCredentials: false)
            XCTFail("Restore accepted a cross-provider account conflict")
        } catch let error as SessionError {
            XCTAssertEqual(error.message, "备份含归属冲突，未修改任何账号")
        }
        XCTAssertEqual(try Data(contentsOf: url), untouched)
        XCTAssertTrue(try ManagerAccountFile.load(url).pendingCleanup.isEmpty)
    }

    @MainActor
    func testBackupRestoreHonorsExcludedGroupsAndProxySettingsForNewAccounts() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "accounts.json")
        let id = UUID().uuidString.lowercased()
        let controller = UIViewController()
        let sessions = ManagerSessions(presenter: controller, accountFile: url,
                                       onUpdate: { _, _, _, _ in }, onEvent: { _, _ in })
        let profile = ManagerBackup.Profile(providerId: "muse", uuid: id, alias: "Restored fixture",
            group: "Excluded fixture", timezone: nil, language: nil, lastMuseThread: nil, createdAtMs: 1,
            proxyEndpoint: "http://fixture.test:80", proxyRequiresAuth: true, proxyEnabled: true, proxyPoolEntryId: nil)
        let backup = ManagerBackup(accounts: [profile], includesGroups: false, includesProxyEndpoints: false,
                                   proxyPool: nil, expiresAtMs: nil, credentials: nil)
        let password = UUID().uuidString
        let encrypted = try ManagerBackupCodec.encrypt(backup, password: password)
        let preview = try await sessions.backupPreview(encrypted: encrypted, password: password)
        let checksum = try XCTUnwrap(preview["checksum"] as? String)
        _ = try await sessions.restoreBackup(encrypted: encrypted, password: password, checksum: checksum,
                                             overwrite: false, confirmedCredentials: false)

        let restored = try ManagerAccountFile.load(url)
        let account = try XCTUnwrap(restored.accounts.first { $0["uuid"] as? String == id })
        XCTAssertEqual(account["alias"] as? String, profile.alias)
        XCTAssertNil(account["group"])
        XCTAssertNil(account["proxy"])
        XCTAssertFalse(restored.groups["muse", default: []].contains("Excluded fixture"))
        XCTAssertTrue(restored.pendingCleanup.isEmpty)
    }

    @MainActor
    func testBackupRestoresOnlyConfirmedProxySecretIntoAnEmptySlot() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let id = UUID().uuidString.lowercased()
        let reference = "proxy-\(id)"
        defer {
            try? ManagerKeychain.delete(reference)
            try? FileManager.default.removeItem(at: root)
        }
        let url = root.appending(path: "accounts.json")
        try ManagerSnapshot.editFile(url) { file in
            let existing = try file.reserveAccount(provider: "hark")
            try file.addProfile(provider: "hark", id: existing, options: ["alias": "Existing fixture"], route: nil)
        }
        let untouched = try Data(contentsOf: url)
        let controller = UIViewController()
        let sessions = ManagerSessions(presenter: controller, accountFile: url, onUpdate: { _, _, _, _ in }, onEvent: { _, _ in })
        let profile = ManagerBackup.Profile(providerId: "muse", uuid: id, alias: "Restored fixture",
            group: nil, timezone: nil, language: nil, lastMuseThread: nil, createdAtMs: 1,
            proxyEndpoint: "http://fixture.test:80", proxyRequiresAuth: true, proxyEnabled: true, proxyPoolEntryId: nil)
        let secret = ManagerBackup.ProxySecret(username: "fixture", password: UUID().uuidString)
        let backup = ManagerBackup(accounts: [profile], includesGroups: false, includesProxyEndpoints: true,
            proxyPool: nil, expiresAtMs: nil, credentials: [.init(uuid: id, cookies: [], proxy: secret)])
        let password = UUID().uuidString
        let encrypted = try ManagerBackupCodec.encrypt(backup, password: password)
        let preview = try await sessions.backupPreview(encrypted: encrypted, password: password)
        let checksum = try XCTUnwrap(preview["checksum"] as? String)

        do {
            _ = try await sessions.restoreBackup(encrypted: encrypted, password: password, checksum: checksum,
                                                 overwrite: false, confirmedCredentials: false)
            XCTFail("Restore accepted credentials without confirmation")
        } catch let error as SessionError {
            XCTAssertEqual(error.message, "请从文件重新预览并确认本次凭据恢复范围")
        }
        XCTAssertEqual(try Data(contentsOf: url), untouched)
        XCTAssertTrue(try ManagerKeychain.get(reference) == nil)

        let occupied = UUID().uuidString
        try ManagerKeychain.set(reference, occupied)
        do {
            _ = try await sessions.restoreBackup(encrypted: encrypted, password: password, checksum: checksum,
                                                 overwrite: false, confirmedCredentials: true)
            XCTFail("Restore accepted an occupied Keychain slot")
        } catch let error as SessionError {
            XCTAssertEqual(error.message, "本机已有未关联的独立会话资料，已停止恢复以保留原资料")
        }
        XCTAssertEqual(try Data(contentsOf: url), untouched)
        XCTAssertTrue(try ManagerKeychain.get(reference) == occupied)
        try ManagerKeychain.delete(reference)

        _ = try await sessions.restoreBackup(encrypted: encrypted, password: password, checksum: checksum,
                                             overwrite: false, confirmedCredentials: true)
        let restored = try ManagerAccountFile.load(url)
        let account = try XCTUnwrap(restored.accounts.first { $0["uuid"] as? String == id })
        let proxy = try XCTUnwrap(account["proxy"] as? [String: Any])
        XCTAssertEqual(account["providerId"] as? String, "muse")
        XCTAssertEqual(proxy["credentialRef"] as? String, reference)
        XCTAssertTrue(try ManagerKeychain.get(reference) == secret.password)
        XCTAssertTrue(restored.pendingCleanup.isEmpty)
    }

    // Fixed salt and nonce in test vectors only. Production uses SecRandomCopyBytes.
    func testOriginalEncryptedBackupVersions() throws {
        let metadata = "TUFBTUJBSzEAAQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRob27JPOHOK4DWyWHhAJhw08zfyJJAyersvc0hlXo+lgpDzkispiMjeN3a5HbV9PHe8MPkggrlS60cUTjcfGhZQYUl09k+QPUiGZBcY9oFhNGpjZN1FC5ZCr7tvgbLZjD9X6/0+Z24MYCscYtE0b6lcR+th4wFoSk3MaNL0o1UTS0xSgqQebEFlFNkkgUMlEZx5I9GrTNLrII4puVhpA75WSW8gdN3Wf9mL5x8jPp3l3UIncH7hjDCi7F2UJIEOG4IA4hxIOFoTMpV0QZWItja3D9busoy7XOC1p15mM1VfxW/pyHPhw2N0tyHdXEEzqqOTx80KALMQpvkzYlDlQBBRsv8PBctIC9QEY/HbA43YUXdp7ttPqvHZ"
        let withCookies = "TUFBTUJBSzIAAQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRob27JPOHOK4DWyWHhAJhw08zfyJJAyersvc0hlXo+lgpDzkispiMjeN3a5HbV9PHe8MPkggrlS60cUTjcfGhZQYUl09k+QPUiGZBcY9oFhNGpjZN1FC5ZCr7tvgbLZjD9X6/0+Z24MYCscYtE0b6lcR+th4wFoSk3MaNL0o1UTS0xSgqQebEFlFNkkgUMlEZx5I9GrTNLrII4puVhpA75WSW8gdN3Wf9mL5x8jPp3l3UIncH7hjDCi7F2UJIEOG4IA4hxIOFoTMpV0QZWItja3D9busoy7XOC1p15mM1VfxW/pyHPhw2N0tyHdXEEzqqOTx80KALMQpvkzYlDlQBBRsv8PBctIC4XPMN2q7phc4YKNXf4p0WGH2YwotPErC5pSlZjKpVAvqVYd2PropEIXKfLN7yO/uO8cppC16wI4/26DQtItMhdEvJ/9dQB465HgNo/s2JHyQSLOp5OxxEI8uPEuOh8vERjEHDdP+u4Y+RH2aQ5x3buve8faefV6u34lDfIPo9J8i7RqGXlfRpiuAOx9NoWbtJTbRqmij4uJkNUGhyKjVCrGyJE60BWC5bw3lfgRbOlNWyizZsYPWIRqQqng0qqaL6OprvVzJxlNqhE="
        let password = "fixture-password"
        let original = try ManagerBackupCodec.decrypt(metadata, password: password)
        XCTAssertEqual(original.accounts.first?.alias, "Fixture")
        XCTAssertTrue(original.credentials?.isEmpty == true)
        let restored = try ManagerBackupCodec.decrypt(withCookies, password: password)
        XCTAssertEqual(restored.credentials?.first?.cookies.first?.host, "muse.ai")
        let encrypted = try ManagerBackupCodec.encrypt(restored, password: password)
        XCTAssertEqual(try ManagerBackupCodec.decrypt(encrypted, password: password).accounts.first?.uuid, original.accounts.first?.uuid)
        XCTAssertThrowsError(try ManagerBackupCodec.decrypt(metadata, password: "wrong-password"))
        var damaged = try XCTUnwrap(Data(base64Encoded: withCookies))
        damaged[damaged.index(before: damaged.endIndex)] ^= 1
        XCTAssertThrowsError(try ManagerBackupCodec.decrypt(damaged.base64EncodedString(), password: password))
    }
}
