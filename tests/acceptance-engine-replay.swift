import Foundation

// The scheduler and its journal compile from production sources. OSLog and
// bundle metadata are outside this replay's scope.
struct DiagnosticBuild: Codable, Sendable {
    static let current = Self()
}

struct DiagnosticRecorder: Sendable {
    enum Stage { case acceptanceCase }
    enum Kind { case started, succeeded, failed, cancelled, observed }
    enum Code { case acceptanceFailed }

    static let shared = Self()
    func record(_ stage: Stage, _ kind: Kind, traceID: UUID, code: Code? = nil, runID: UUID, testID: String) {}
}

@main
struct AcceptanceEngineReplay {
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "acceptance-replay-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AcceptanceStore(directory: root)
        let proxy = AcceptanceResource.proxy(UUID())
        let dirty = AcceptanceCase(id: "DH-DIRTY", feature: "DH-DIAG", issue: 52, version: 1,
            kind: .local, resources: [proxy], operation: { _ in .init(.pass) },
            cleanup: { _ in throw CocoaError(.fileWriteUnknown) })
        let shared = AcceptanceCase(id: "DH-SHARED", feature: "DH-DIAG", issue: 52, version: 1,
            kind: .local, resources: [proxy], operation: { _ in .init(.fail, .assertion) })
        let independent = AcceptanceCase(id: "DH-INDEPENDENT", feature: "DH-DIAG", issue: 52, version: 1,
            kind: .local, operation: { _ in .init(.pass) })
        let catalog = try AcceptanceCatalog([dirty, shared, independent])
        let engine = AcceptanceEngine(catalog: catalog, store: store)
        let runs = try await engine.runBatch([
            AcceptancePlan(scenario: .localOnly, catalog: catalog, selected: [dirty.id]),
            AcceptancePlan(scenario: .engineIsolation, catalog: catalog, selected: [shared.id, independent.id]),
        ])
        precondition(runs.count == 2 && runs[0].results.first?.cleanupFailed == true)
        let results = Dictionary(uniqueKeysWithValues: runs[1].results.map { ($0.testID, $0) })
        precondition(results[shared.id]?.outcome == .blocked && results[shared.id]?.reason == .cleanup)
        precondition(results[shared.id]?.startedAt == nil && results[shared.id]?.blockingTests == [])
        precondition(results[independent.id]?.outcome == .pass)

        let future = Date.now.addingTimeInterval(3600)
        let interrupted = AcceptanceResult(testID: "DH-INTERRUPTED", feature: "DH-DIAG", issue: 52, version: 1,
                                           kind: .sideEffect, traceID: UUID())
        var pending = AcceptanceRun(build: .current, startedAt: future, results: [interrupted])
        pending.results[0].startedAt = future
        try store.save(pending)
        let history = try await engine.history()
        guard let recovered = history.first(where: { $0.id == pending.id }), let finished = recovered.finishedAt else {
            preconditionFailure("Interrupted journal was not recovered")
        }
        precondition(finished >= future && recovered.results[0].outcome == .unverified)
        precondition(recovered.results[0].reason == .interruption)
        try await checkWriteFailure(in: root.appending(path: "write-failure"), independent: independent)
        try await checkCancellationDuringCleanup(in: root.appending(path: "cancel-cleanup"))
    }

    private static func checkWriteFailure(in root: URL, independent: AcceptanceCase) async throws {
        let directory = root.appending(path: "runs")
        let saved = root.appending(path: "saved-runs")
        let ready = OperationStarted()
        let account = AcceptanceResource.account(UUID())
        let active = AcceptanceCase(id: "DH-ACTIVE", feature: "DH-DIAG", issue: 52, version: 1,
            kind: .local, resources: [account], operation: { _ in
                await ready.signal()
                try await Task.sleep(for: .seconds(20))
                return .init(.pass)
            })
        let preventWrite = AcceptanceCase(id: "DH-PREVENT-WRITE", feature: "DH-DIAG", issue: 52, version: 1,
            kind: .local, operation: { _ in
                await ready.wait()
                try FileManager.default.moveItem(at: directory, to: saved)
                try Data([0]).write(to: directory)
                return .init(.pass)
            })
        let follower = AcceptanceCase(id: "DH-FOLLOWER", feature: "DH-DIAG", issue: 52, version: 1,
            kind: .local, resources: [account], operation: { _ in .init(.pass) })
        let catalog = try AcceptanceCatalog([active, preventWrite, follower, independent])
        let engine = AcceptanceEngine(catalog: catalog, store: AcceptanceStore(directory: directory))
        do {
            _ = try await engine.run(selecting: [active.id, preventWrite.id])
            preconditionFailure("The unavailable journal should cause the run to throw")
        } catch {
            precondition(FileManager.default.fileExists(atPath: saved.path))
        }

        try FileManager.default.removeItem(at: directory)
        try FileManager.default.moveItem(at: saved, to: directory)
        let run = try await engine.run(selecting: [follower.id, independent.id])
        let results = Dictionary(uniqueKeysWithValues: run.results.map { ($0.testID, $0) })
        precondition(results[follower.id]?.outcome == .blocked && results[follower.id]?.reason == .cleanup)
        precondition(results[follower.id]?.startedAt == nil)
        precondition(results[independent.id]?.outcome == .pass)
    }

    private static func checkCancellationDuringCleanup(in directory: URL) async throws {
        let entered = OperationStarted()
        let resumeCleanup = OperationStarted()
        let scenario = AcceptanceCase(id: "DH-CANCEL-CLEANUP", feature: "DH-DIAG", issue: 52, version: 1,
            kind: .local, operation: { _ in .init(.pass) }, cleanup: { _ in
                await entered.signal()
                await resumeCleanup.wait()
            })
        let catalog = try AcceptanceCatalog([scenario])
        let store = AcceptanceStore(directory: directory)
        let engine = AcceptanceEngine(catalog: catalog, store: store)
        let runTask = Task { try await engine.run() }
        await entered.wait()
        await engine.cancel()
        let pending = try await engine.history()
        precondition(pending.count == 1 && pending[0].results.first?.outcome == nil)
        await resumeCleanup.signal()
        let run = try await runTask.value
        precondition(run.results.first?.outcome == .cancelled)
        precondition(run.results.first?.reason == .cancellation)
        precondition(run.results.first?.cleanupFailed == false)
        let persisted = try store.history()
        precondition(persisted.first?.results.first?.outcome == .cancelled)
    }
}

private actor OperationStarted {
    private var started = false
    private var waiter: CheckedContinuation<Void, Never>?

    func signal() {
        started = true
        waiter?.resume()
        waiter = nil
    }

    func wait() async {
        if started { return }
        await withCheckedContinuation { waiter = $0 }
    }
}
