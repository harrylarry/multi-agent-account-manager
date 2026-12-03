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
    }
}
