import XCTest
@testable import DiehaoManager

final class AcceptanceEngineTests: XCTestCase {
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
        XCTAssertTrue(run.results[0].cleanupFailed)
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

        let initial = try await engine.run(selecting: [dirty.id])
        XCTAssertEqual(initial.results.first?.cleanupFailed, true)
        let following = try await engine.run(selecting: [same.id, independent.id])
        let outcomes = Dictionary(uniqueKeysWithValues: following.results.map { ($0.testID, $0) })
        XCTAssertEqual(outcomes[same.id]?.outcome, .blocked)
        XCTAssertEqual(outcomes[same.id]?.reason, .cleanup)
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
