import XCTest
import UIKit
@testable import DiehaoManager

final class AcceptanceEngineTests: XCTestCase {
    func testOptionalOrderingWaitsForAnEarlierResultWithoutInheritingItsFailure() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let calls = Calls()
        let first = test("FIRST") { _ in
            try await Task.sleep(for: .milliseconds(30))
            await calls.record("first")
            return .init(.fail, .assertion)
        }
        var second = test("SECOND") { _ in await calls.record("second"); return .init(.pass) }
        second.afterIfSelected = [first.id]
        let engine = try engine(root, [second, first])
        let run = try await engine.run()
        let order = await calls.values
        XCTAssertEqual(order, ["first", "second"])
        XCTAssertEqual(run.results.map(\.outcome), [.fail, .pass])
        let secondOnly = try await engine.run(selecting: [second.id])
        XCTAssertEqual(secondOnly.results.map(\.testID), [second.id])
        XCTAssertEqual(secondOnly.results.first?.outcome, .pass)
    }

    @MainActor
    func testHarkSyncNeedsTransportAndValidatedPollSnapshot() {
        let complete: [String: Any] = ["restStatus": 200, "sseStatus": 200, "pollStatus": 200, "pollSnapshot": true]
        XCTAssertEqual(ManagerSessions.harkSyncVerdict(complete).outcome, .pass)
        XCTAssertEqual(ManagerSessions.harkSyncVerdict(complete.filter { $0.key != "sseStatus" }).outcome, .unverified)
        XCTAssertEqual(ManagerSessions.harkSyncVerdict(complete.merging(["pollSnapshot": false]) { _, new in new }).outcome, .unverified)
        XCTAssertEqual(ManagerSessions.harkSyncVerdict(complete.merging(["sseStatus": 403]) { _, new in new }).outcome, .fail)
        XCTAssertEqual(ManagerSessions.harkSyncVerdict(complete, requireLive: true).outcome, .unverified)
        let live = complete.merging(["liveObserved": true, "overlapObserved": true, "mergedValid": true]) { _, new in new }
        XCTAssertEqual(ManagerSessions.harkSyncVerdict(live, requireLive: true).outcome, .pass)
        XCTAssertEqual(ManagerSessions.harkSyncVerdict(live, requireOutage: true).outcome, .unverified)
        let restored = complete.merging(["interrupted": true, "reconnected": true]) { _, new in new }
        XCTAssertEqual(ManagerSessions.harkSyncVerdict(restored, requireOutage: true).outcome, .pass)
        XCTAssertEqual(ManagerSessions.harkSyncVerdict(restored, requireLive: true).outcome, .unverified)
        XCTAssertEqual(ManagerSessions.harkSyncVerdict(restored.merging(["reconnected": false]) { _, new in new }, requireOutage: true).outcome, .fail)
    }

    func testIntegratedLocalSafetyUsesOnlyIsolatedFixtures() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let plan = try AcceptanceLocalSafety.plan()
        XCTAssertTrue(plan.catalog.cases.allSatisfy { $0.kind == .local })
        let engine = try engine(root, plan.catalog.cases)
        let runs = try await engine.runBatch([plan])
        let run = try XCTUnwrap(runs.first)
        let expected: Set<String> = [
            "DH-SEND-LEDGER-01", "DH-ROOM-CLEANUP-LOCAL-01", "DH-RECONCILE-MATCH-01",
            "DH-BACKUP-CODEC-01", "DH-BACKUP-RESTORE-LOCAL-01", "DH-ACCOUNT-ROUTING-01",
            "DH-COOKIE-TRANSFER-LOCAL-01",
        ]
        XCTAssertEqual(plan.selected, expected)
        XCTAssertEqual(run.results.count, expected.count)
        XCTAssertEqual(Set(run.results.map(\.testID)), expected)
        for result in run.results {
            XCTAssertEqual(result.outcome, .pass, result.testID)
            XCTAssertFalse(result.cleanupFailed, result.testID)
        }
        XCTAssertEqual(run.batch?.authorizedTests, [])
    }

    func testMuseHistoryAcceptanceRequiresValidatedHistoryResponse() {
        XCTAssertTrue(MuseAccountReader.historyObserved(["state": "history_completed"]))
        XCTAssertTrue(MuseAccountReader.historyObserved(["state": "history_no_completion"]))
        XCTAssertFalse(MuseAccountReader.historyObserved(["state": "history_unavailable", "counts": ["fixture": 1]]))
        XCTAssertFalse(MuseAccountReader.historyObserved(["state": "no_thread"]))
    }

    @MainActor
    func testHarkWithoutAccountBlocksOnlyItsDependentReads() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let presenter = UIViewController()
        let sessions = ManagerSessions(presenter: presenter, accountFile: root.appending(path: "accounts.json"),
                                       onUpdate: { _, _, _, _ in }, onEvent: { _, _ in })
        let catalog = try AcceptanceCenter.catalog(sessions: sessions, account: nil)
        let proofID = AcceptanceCenter.harkIsolationID
        let proof = try XCTUnwrap(catalog.cases.first { $0.id == proofID })
        XCTAssertEqual(proof.kind, .sideEffect)
        let engine = AcceptanceEngine(catalog: catalog, store: AcceptanceStore(directory: root))
        let ids = AcceptanceCenter.harkSyncIDs.union(["DH-COOKIE-PREVIEW-01", proofID])
        let run = try await engine.run(selecting: ids)
        let byID = Dictionary(uniqueKeysWithValues: run.results.map { ($0.testID, $0) })
        XCTAssertEqual(byID["DH-HARK-ACCOUNT-STATE-01"]?.reason, .prerequisite)
        for id in AcceptanceCenter.harkSyncIDs.union([proofID]) {
            XCTAssertEqual(byID[id]?.reason, .dependency)
            XCTAssertNil(byID[id]?.startedAt)
        }
        XCTAssertEqual(byID["DH-COOKIE-PREVIEW-01"]?.outcome, .pass)
    }

    func testBatchPreservesRunScopeAndExportsSwiftArchive() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let recorder = DiagnosticRecorder(directory: root.appending(path: "events"))
        let store = AcceptanceStore(directory: root.appending(path: "runs"))
        let case1 = test("BATCH-LOCAL") { _ in .init(.pass) }
        let case2 = test("BATCH-GATED", kind: .remoteRead) { _ in .init(.pass) }
        let catalog = try AcceptanceCatalog([case1, case2])
        let engine = AcceptanceEngine(catalog: catalog, store: store, recorder: recorder)
        let ordered = try await engine.runBatch([
            AcceptancePlan(scenario: .localOnly, catalog: catalog, selected: [case1.id]),
            AcceptancePlan(scenario: .proxyHTTP, catalog: catalog, selected: [case2.id], authorized: [case2.id]),
            AcceptanceRehearsal.isolation(independent: [case1]),
            AcceptanceRehearsal.isolation(independent: [case1], retest: true)
        ], rehearsals: [.engineInterruption])
        XCTAssertEqual(ordered.count, 4)
        XCTAssertNotEqual(ordered[0].id, ordered[1].id)
        XCTAssertEqual(ordered[0].batch?.id, ordered[1].batch?.id)
        XCTAssertEqual(ordered[0].batch?.authorizedTests, [])
        XCTAssertEqual(ordered[1].batch?.authorizedTests, [case2.id])
        let report = try DiagnosticReport.exportBatch(Array(ordered.reversed()), snapshot: await recorder.snapshot(),
                                                      deviceModel: "Fixture", systemVersion: "26.2")
        defer { try? FileManager.default.removeItem(at: report) }
        let attachment = XCTAttachment(contentsOfFile: report)
        attachment.name = "diehao-batch-swift-fixture"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testProxyFailureWithoutIndependentObservationStaysUnverified() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let presenter = UIViewController()
        let sessions = ManagerSessions(presenter: presenter, accountFile: root.appending(path: "accounts.json"),
                                       onUpdate: { _, _, _, _ in }, onEvent: { _, _ in })
        for scheme in AcceptanceProxyProtocol.allCases {
            let plan = try ProxyAcceptance.plan(sessions: sessions, account: UUID(), provider: "hark",
                                                protocol: scheme, expectedIP: nil)
            XCTAssertTrue(plan.selected.contains(ProxyAcceptance.failClosed))
            let engine = AcceptanceEngine(catalog: plan.catalog, store: AcceptanceStore(directory: root))
            let run = try await engine.run(selecting: [ProxyAcceptance.failClosed, ProxyAcceptance.malformed])
            let byID = Dictionary(uniqueKeysWithValues: run.results.map { ($0.testID, $0) })
            XCTAssertEqual(byID[ProxyAcceptance.malformed]?.outcome, .pass)
            XCTAssertEqual(byID[ProxyAcceptance.failClosed]?.outcome, .unverified)
            XCTAssertEqual(byID[ProxyAcceptance.failClosed]?.reason, .evidenceMissing)
        }
    }

    @MainActor
    func testLocalBackupAcceptanceCommitsAndReadsBackThroughTheProductionTransaction() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let plan = try AcceptanceLocalSafety.plan()
        let engine = AcceptanceEngine(catalog: plan.catalog, store: AcceptanceStore(directory: root),
                                      recorder: DiagnosticRecorder(directory: root.appending(path: "events")))
        let run = try await engine.run(selecting: ["DH-BACKUP-RESTORE-LOCAL-01"])
        XCTAssertEqual(run.results.map(\.testID), ["DH-BACKUP-CODEC-01", "DH-BACKUP-RESTORE-LOCAL-01"])
        XCTAssertEqual(run.results.map(\.outcome), [.pass, .pass])
        XCTAssertTrue(run.results.allSatisfy { $0.kind == .local && !$0.cleanupFailed })
    }

    func testLocalRoomMigrationAcceptanceKeepsOrdinaryUnresolvedSends() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let plan = try AcceptanceLocalSafety.plan()
        let engine = AcceptanceEngine(catalog: plan.catalog, store: AcceptanceStore(directory: root),
                                      recorder: DiagnosticRecorder(directory: root.appending(path: "events")))
        let run = try await engine.run(selecting: ["DH-ROOM-CLEANUP-LOCAL-01"])
        let result = try XCTUnwrap(run.results.first)
        XCTAssertEqual(result.kind, .local)
        XCTAssertEqual(result.outcome, .pass)
        XCTAssertFalse(result.cleanupFailed)
    }

    @MainActor
    func testNativeMuseQuotaDistinguishesZeroFromUnobserved() {
        let zero = MuseQuota.flight(#"1:{"success":true,"result":{"subscription":{"usage":{"percentUsed":0}}}}"#)
        let tierOnly = MuseQuota.flight(#"1:{"success":true,"result":{"subscription":{"tier":{"name":"Fixture"}}}}"#)
        XCTAssertEqual(ManagerSessions.nativeQuotaVerdict(["ok": true, "quota": zero ?? [:]]).outcome, .pass)
        XCTAssertEqual(ManagerSessions.nativeQuotaVerdict(["ok": true, "quota": tierOnly ?? [:]]).outcome, .unverified)
        XCTAssertEqual(ManagerSessions.nativeQuotaVerdict(["ok": false]).outcome, .fail)
    }

    func testDependencyFailureIsIsolatedAndGatesSideEffects() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let calls = Calls()
        var dependent = test("DEPENDENT") { _ in await calls.record("dependent"); return .init(.pass) }
        dependent.dependencies = ["DH-FAIL"]
        let sideEffect = test("SEND", kind: .sideEffect) { _ in await calls.record("send"); return .init(.pass) }
        let manual = test("MANUAL", kind: .manual) { _ in await calls.record("manual"); return .init(.pass) }
        let engine = try engine(root, [dependent, test("FAIL") { _ in .init(.fail, .assertion) },
                                      test("INDEPENDENT") { _ in .init(.pass) }, sideEffect, manual])
        let run = try await engine.run()
        let results = Dictionary(uniqueKeysWithValues: run.results.map { ($0.testID, $0) })
        XCTAssertEqual(results["DH-DEPENDENT"]?.blockingTests, ["DH-FAIL"])
        XCTAssertEqual(results["DH-DEPENDENT"]?.outcome, .blocked)
        XCTAssertEqual(results["DH-SEND"]?.reason, .authorization)
        XCTAssertEqual(results["DH-MANUAL"]?.outcome, .needsManual)
        XCTAssertEqual(results["DH-INDEPENDENT"]?.outcome, .pass)
        let recorded = await calls.values
        XCTAssertEqual(recorded, [])
    }

    func testTimeoutKeepsResourceUntilCleanup() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let calls = Calls()
        let account = AcceptanceResource.account(UUID())
        var slow = test("SLOW") { _ in
            await calls.record("started")
            try await Task.sleep(for: .seconds(2))
            return .init(.pass)
        }
        slow.timeout = .milliseconds(100)
        slow.resources = [account]
        slow.cleanup = { _ in await calls.record("cleanup") }
        var follower = test("FOLLOWER") { _ in await calls.record("follower"); return .init(.pass) }
        follower.resources = [account]
        let engine = try engine(root, [slow, follower, test("OTHER") { _ in .init(.pass) }])
        let run = try await engine.run()
        let recorded = await calls.values
        XCTAssertEqual(recorded, ["started", "cleanup", "follower"])
        XCTAssertEqual(run.results[0].reason, .timeout)
        XCTAssertEqual(run.results[1].outcome, .pass)
        XCTAssertEqual(run.results[2].outcome, .pass)
    }

    func testFailedCleanupQuarantinesOnlyAffectedResources() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let resource = AcceptanceResource.proxy(UUID())
        var dirty = test("DIRTY") { _ in .init(.pass) }
        dirty.resources = [resource]
        dirty.cleanup = { _ in throw CocoaError(.fileWriteUnknown) }
        var dependentResource = test("SAME-RESOURCE") { _ in .init(.pass) }
        dependentResource.resources = [resource]
        let engine = try engine(root, [dirty, dependentResource, test("OTHER") { _ in .init(.pass) }])
        let run = try await engine.run()
        XCTAssertEqual(run.results.map(\.outcome), [.fail, .blocked, .pass])
        XCTAssertEqual(run.results[1].reason, .cleanup)
        XCTAssertEqual(run.results[1].blockingTests, [dirty.id])
        XCTAssertEqual(run.retryableFailures, [dirty.id, dependentResource.id])
        XCTAssertTrue(run.results[0].cleanupFailed)
    }

    func testBatchRetestUsesRecordedFailuresAndTheirPrerequisites() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let independent = test("INDEPENDENT") { _ in .init(.pass) }
        let engine = try engine(root, [independent])
        let first = try AcceptanceRehearsal.isolation(independent: [independent])
        let retest = try AcceptanceRehearsal.isolation(independent: [independent], retest: true)
        let runs = try await engine.runBatch([first, retest])
        XCTAssertEqual(runs.count, 2)
        XCTAssertEqual(runs.last?.batch?.retestOf, runs.first?.id)
        XCTAssertEqual(runs.first?.results.first { $0.testID == independent.id }?.outcome, .pass)
        XCTAssertEqual(runs.last?.results.map(\.testID),
                       ["DH-ENGINE-PREREQUISITE-01", "DH-ENGINE-CLEANUP-01", "DH-ENGINE-QUARANTINE-01"])
        XCTAssertEqual(runs.last?.results.map(\.outcome), [.pass, .fail, .blocked])
    }

    func testCancellationAndInterruptedRunNeverReplay() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let calls = Calls()
        let store = AcceptanceStore(directory: root.appending(path: "runs"))
        let recorder = DiagnosticRecorder(directory: root.appending(path: "events"))
        var orphan = AcceptanceRun(build: .current, results: [
            AcceptanceResult(testID: "DH-SEND", feature: "DH-DIAG", issue: 52, version: 1, kind: .sideEffect, traceID: UUID()),
            AcceptanceResult(testID: "DH-QUEUED", feature: "DH-DIAG", issue: 52, version: 1, kind: .local, traceID: UUID())
        ])
        orphan.results[0].startedAt = .now
        try store.save(orphan)
        var test = test("SEND", kind: .sideEffect) { _ in
            await calls.record("started")
            try await Task.sleep(for: .seconds(5))
            return .init(.pass)
        }
        test.cleanup = { _ in await calls.record("cleanup") }
        let engine = try AcceptanceEngine(catalog: AcceptanceCatalog([test]), store: store, recorder: recorder)
        let recovered = try await engine.history()
        XCTAssertEqual(recovered.first?.results.map(\.outcome), [.unverified, .cancelled])
        XCTAssertEqual(try store.load(orphan.id).results[0].reason, .interruption)
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await calls.waitForEntry()
                await engine.cancel()
            }
            do {
                let run = try await engine.run(authorized: ["DH-SEND"])
                XCTAssertEqual(run.results.first?.outcome, .cancelled)
                let snapshot = await recorder.snapshot()
                let traces = snapshot.events.filter { $0.runID == run.id && $0.testID == "DH-SEND" }
                XCTAssertEqual(traces.map(\.kind), [.started, .cancelled])
                let scope = DiagnosticReport.Scope(from: run.startedAt, through: .now, feature: nil, latestFailure: false)
                let report = DiagnosticReport(snapshot: snapshot, scope: scope, deviceModel: "Fixture", systemVersion: "26.2", run: run)
                let zip = try report.export()
                defer { try? FileManager.default.removeItem(at: zip) }
                let attachment = XCTAttachment(contentsOfFile: zip)
                attachment.name = "diehao-acceptance-swift-fixture"
                attachment.lifetime = .keepAlways
                add(attachment)
            } catch { XCTFail("Unexpected engine error: \(error)") }
        }
        let recorded = await calls.values
        XCTAssertEqual(recorded, ["started", "cleanup"])
    }

    func testCancellationDuringCleanupDoesNotRecordPass() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cleanup = Calls()
        let release = Calls()
        var scenario = test("CANCEL-DURING-CLEANUP") { _ in .init(.pass) }
        scenario.cleanup = { _ in
            await cleanup.record("started")
            await release.waitForEntry()
            await cleanup.record("finished")
        }
        let engine = try engine(root, [scenario])
        async let running = engine.run()
        await cleanup.waitForEntry()
        await engine.cancel()
        await release.record("released")
        let run = try await running
        let result = run.results.first
        XCTAssertEqual(result?.outcome, .cancelled)
        XCTAssertEqual(result?.reason, .cancellation)
        XCTAssertEqual(result?.cleanupFailed, false)
        let observed = await cleanup.values
        XCTAssertEqual(observed, ["started", "finished"])
    }

    func testClockRollbackKeepsInterruptedRunAndItsCorrelatedEventsExportable() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AcceptanceStore(directory: root.appending(path: "runs"))
        let recorder = DiagnosticRecorder(directory: root.appending(path: "events"))
        let scenario = test("CLOCK-ROLLBACK") { _ in .init(.fail, .assertion) }
        let execution = AcceptanceResult(testID: scenario.id, feature: scenario.feature, issue: 52, version: 1,
                                         kind: .local, traceID: UUID())
        let future = Date.now.addingTimeInterval(3600)
        var interrupted = AcceptanceRun(build: .current, startedAt: future, results: [execution])
        interrupted.results[0].startedAt = future.addingTimeInterval(1)
        try store.save(interrupted)
        recorder.record(.acceptanceCase, .started, traceID: execution.traceID,
                        runID: interrupted.id, testID: execution.testID)
        recorder.record(.acceptanceCase, .started, traceID: UUID(), runID: UUID(), testID: execution.testID)
        let engine = try AcceptanceEngine(catalog: AcceptanceCatalog([scenario]), store: store, recorder: recorder)
        let history = try await engine.history()
        let recovered = try XCTUnwrap(history.first)
        let finished = try XCTUnwrap(recovered.finishedAt)
        XCTAssertGreaterThanOrEqual(finished, future.addingTimeInterval(1))
        XCTAssertEqual(recovered.results[0].outcome, .unverified)
        XCTAssertEqual(recovered.results[0].reason, .interruption)
        let snapshot = await recorder.snapshot()
        let scope = DiagnosticReport.Scope(from: recovered.startedAt, through: .now, feature: nil, latestFailure: false)
        let report = DiagnosticReport(snapshot: snapshot, scope: scope, deviceModel: "Fixture",
                                      systemVersion: "26.2", run: recovered)
        let event = try XCTUnwrap(report.events.first)
        XCTAssertEqual(report.events.map(\.runID), [interrupted.id])
        XCTAssertEqual(report.manifest.scope.from, event.timestamp)
        XCTAssertGreaterThanOrEqual(report.manifest.scope.through, finished)
    }

    func testFailedCleanupQuarantinesResourceAcrossRuns() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let calls = Calls()
        let resource = AcceptanceResource.proxy(UUID())
        var dirty = test("DIRTY") { _ in .init(.pass) }
        dirty.resources = [resource]
        dirty.cleanup = { _ in throw CocoaError(.fileWriteUnknown) }
        var same = test("SAME") { _ in await calls.record("shared"); return .init(.pass) }
        same.resources = [resource]
        var independent = test("INDEPENDENT") { _ in await calls.record("independent"); return .init(.pass) }
        independent.resources = [.proxy(UUID())]
        let engine = try engine(root, [dirty, same, independent])

        let catalog = try AcceptanceCatalog([dirty, same, independent])
        let runs = try await engine.runBatch([
            AcceptancePlan(scenario: .localOnly, catalog: catalog, selected: [dirty.id]),
            AcceptancePlan(scenario: .engineIsolation, catalog: catalog, selected: [same.id, independent.id]),
        ])
        let initial = try XCTUnwrap(runs.first)
        XCTAssertEqual(initial.results.first?.cleanupFailed, true)
        let following = try XCTUnwrap(runs.dropFirst().first)
        let outcomes = Dictionary(uniqueKeysWithValues: following.results.map { ($0.testID, $0) })
        XCTAssertEqual(outcomes[same.id]?.outcome, .blocked)
        XCTAssertEqual(outcomes[same.id]?.reason, .cleanup)
        XCTAssertEqual(outcomes[same.id]?.blockingTests, [])
        XCTAssertNil(outcomes[same.id]?.startedAt)
        XCTAssertEqual(outcomes[independent.id]?.outcome, .pass)
        let observed = await calls.values
        XCTAssertEqual(observed, ["independent"])
    }

    func testWriteFailureQuarantinesResourcesWithUnobservedCleanup() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appending(path: "runs")
        let saved = root.appending(path: "saved-runs")
        let ready = Calls()
        let resource = AcceptanceResource.account(UUID())
        var active = test("ACTIVE") { _ in
            await ready.record("active")
            try await Task.sleep(for: .seconds(20))
            return .init(.pass)
        }
        active.resources = [resource]
        let preventWrite = test("PREVENT-WRITE") { _ in
            await ready.waitForEntry()
            try FileManager.default.moveItem(at: directory, to: saved)
            try Data([0]).write(to: directory)
            return .init(.pass)
        }
        var follower = test("FOLLOWER") { _ in .init(.pass) }
        follower.resources = [resource]
        let engine = try engine(root, [active, preventWrite, follower])
        do {
            _ = try await engine.run(selecting: [active.id, preventWrite.id])
            XCTFail("The run should fail once the journal folder is unavailable")
        } catch {
            XCTAssertTrue(FileManager.default.fileExists(atPath: saved.path))
        }
        try FileManager.default.removeItem(at: directory)
        try FileManager.default.moveItem(at: saved, to: directory)
        let run = try await engine.run(selecting: [follower.id])
        XCTAssertEqual(run.results.first?.outcome, .blocked)
        XCTAssertEqual(run.results.first?.reason, .cleanup)
        XCTAssertNil(run.results.first?.startedAt)
    }

    func testCatalogRejectsCyclesAndIncludesTransitiveDependencies() throws {
        var a = test("A") { _ in .init(.pass) }
        var b = test("B") { _ in .init(.pass) }
        var c = test("C") { _ in .init(.pass) }
        b.dependencies = [a.id]
        c.dependencies = [b.id]
        XCTAssertEqual(try AcceptanceCatalog([c, b, a]).selecting([c.id]).map(\.id), [a.id, b.id, c.id])
        a.dependencies = [c.id]
        XCTAssertThrowsError(try AcceptanceCatalog([a, b, c]))
    }

    private func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    }

    private func test(_ id: String, kind: AcceptanceCase.Kind = .local,
                      operation: @escaping @Sendable (AcceptanceContext) async throws -> AcceptanceVerdict) -> AcceptanceCase {
        AcceptanceCase(id: "DH-" + id, feature: "DH-DIAG", issue: 52, version: 1, kind: kind, operation: operation)
    }

    private func engine(_ root: URL, _ tests: [AcceptanceCase]) throws -> AcceptanceEngine {
        try AcceptanceEngine(catalog: AcceptanceCatalog(tests), store: AcceptanceStore(directory: root.appending(path: "runs")),
                             recorder: DiagnosticRecorder(directory: root.appending(path: "events")))
    }

    private actor Calls {
        var values: [String] = []
        private var waiter: CheckedContinuation<Void, Never>?
        func record(_ value: String) {
            values.append(value)
            waiter?.resume()
            waiter = nil
        }
        func waitForEntry() async {
            if values.isEmpty { await withCheckedContinuation { waiter = $0 } }
        }
    }
}
