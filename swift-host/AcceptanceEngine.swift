import Foundation

enum AcceptanceOutcome: String, Codable, Sendable {
    case pass = "PASS", fail = "FAIL", blocked = "BLOCKED", skipped = "SKIPPED"
    case cancelled = "CANCELLED", needsManual = "NEEDS_MANUAL", unverified = "UNVERIFIED"
}

enum AcceptanceReason: String, Codable, Sendable {
    case assertion, dependency, prerequisite, authorization, timeout, cancellation, interruption, cleanup, evidenceMissing
}

enum AcceptanceResource: Hashable, Sendable {
    case account(UUID), conversation(UUID), proxy(UUID), sharedAccountStore, sharedNetwork
}

struct AcceptanceVerdict: Sendable {
    let outcome: AcceptanceOutcome
    let reason: AcceptanceReason?
    init(_ outcome: AcceptanceOutcome, _ reason: AcceptanceReason? = nil) {
        self.outcome = outcome
        self.reason = reason
    }
}

struct AcceptanceContext: Sendable {
    let runID: UUID
    let testID: String
    let traceID: UUID
}

struct AcceptanceCase: Sendable {
    enum Kind: String, Codable, Sendable { case local, remoteRead, sideEffect, manual }
    let id: String
    let feature: String
    let issue: Int
    let version: Int
    let kind: Kind
    var dependencies: Set<String> = []
    var afterIfSelected: Set<String> = []
    var resources: Set<AcceptanceResource> = []
    var timeout: Duration = .seconds(30)
    var prerequisite: @Sendable () async -> AcceptanceVerdict? = { nil }
    let operation: @Sendable (AcceptanceContext) async throws -> AcceptanceVerdict
    var cleanup: @Sendable (AcceptanceContext) async throws -> Void = { _ in }
}

enum AcceptanceEngineError: Error {
    case invalidCatalog, unknownSelection, alreadyRunning, missingRun
}

enum AcceptanceScenario: String, Codable, Sendable {
    case localOnly, proxyHTTP, proxyHTTPS, proxySOCKS5, engineIsolation, engineRetest, engineCancellation, engineInterruption, providerSync
}

struct AcceptanceBatchContext: Codable, Sendable {
    let id: UUID
    let scenario: AcceptanceScenario
    let planned: [AcceptanceScenario]
    let authorizedTests: [String]
    var retestOf: UUID? = nil
}

struct AcceptancePlan: Sendable {
    let scenario: AcceptanceScenario
    let catalog: AcceptanceCatalog
    let selected: Set<String>
    var authorized: Set<String> = []
    var retestFrom: AcceptanceScenario? = nil
}

struct AcceptanceCatalog: Sendable {
    let cases: [AcceptanceCase]

    init(_ cases: [AcceptanceCase]) throws {
        let ids = Set(cases.map(\.id))
        guard cases.count <= 128, ids.count == cases.count, cases.allSatisfy({
            $0.id.range(of: "^DH-[A-Z0-9-]{1,80}$", options: .regularExpression) != nil &&
            $0.feature.range(of: "^DH-[A-Z0-9-]{1,80}$", options: .regularExpression) != nil &&
            $0.issue > 0 && $0.version > 0 && $0.timeout > .zero && $0.timeout <= .seconds(1800) &&
            $0.dependencies.union($0.afterIfSelected).isSubset(of: ids)
        }) else { throw AcceptanceEngineError.invalidCatalog }
        var ordered: [AcceptanceCase] = []
        var remaining = cases
        var eligible: Set<String> = []
        while !remaining.isEmpty {
            let next = remaining.filter { $0.dependencies.union($0.afterIfSelected).isSubset(of: eligible) }
            guard !next.isEmpty else { throw AcceptanceEngineError.invalidCatalog }
            ordered += next
            eligible.formUnion(next.map(\.id))
            remaining.removeAll { eligible.contains($0.id) }
        }
        self.cases = ordered
    }

    func selecting(_ ids: Set<String>?) throws -> [AcceptanceCase] {
        guard var selected = ids else { return cases }
        guard !selected.isEmpty, selected.isSubset(of: Set(cases.map(\.id))) else {
            throw AcceptanceEngineError.unknownSelection
        }
        for test in cases.reversed() where selected.contains(test.id) {
            selected.formUnion(test.dependencies)
        }
        return cases.filter { selected.contains($0.id) }
    }

    func safeRetestTargets(_ ids: Set<String>) -> Set<String> {
        Set(ids.filter { id in
            guard let selection = try? selecting([id]) else { return false }
            return selection.allSatisfy { $0.kind == .local || $0.kind == .remoteRead }
        })
    }
}

struct AcceptanceResult: Codable, Sendable {
    let testID: String
    let feature: String
    let issue: Int
    let version: Int
    let kind: AcceptanceCase.Kind
    let traceID: UUID
    var startedAt: Date?
    var finishedAt: Date?
    var outcome: AcceptanceOutcome?
    var reason: AcceptanceReason?
    var blockingTests: [String] = []
    var cleanupFailed = false
}

struct AcceptanceRun: Codable, Sendable, Identifiable {
    let id: UUID
    let schemaVersion: Int
    let build: DiagnosticBuild
    let startedAt: Date
    var finishedAt: Date?
    var results: [AcceptanceResult]
    let batch: AcceptanceBatchContext?

    var retryableFailures: Set<String> {
        let eligible = results.filter { $0.kind == .local || $0.kind == .remoteRead }
        var selected = Set(eligible.filter { $0.outcome == .fail }.map(\.testID))
        while true {
            let affected = eligible.filter {
                !$0.blockingTests.isEmpty && selected.isSuperset(of: $0.blockingTests)
            }.map(\.testID)
            let expanded = selected.union(affected)
            if expanded == selected { return selected }
            selected = expanded
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, schemaVersion, build, startedAt, finishedAt, results, batch
    }

    init(id: UUID = UUID(), build: DiagnosticBuild, startedAt: Date = .now, results: [AcceptanceResult],
         batch: AcceptanceBatchContext? = nil) {
        self.id = id
        self.schemaVersion = 1
        self.build = build
        self.startedAt = startedAt
        self.results = results
        self.batch = batch
    }
}

// Only immutable metadata and verdicts are written. Executable closures, resource
// identities and executable authorizations are never serialized. Batch scope stores only test IDs.
struct AcceptanceStore: Sendable {
    let directory: URL

    func save(_ run: AcceptanceRun) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let bytes = try JSONEncoder().encode(run)
        #if canImport(Darwin)
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        try bytes.write(to: file(run.id), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try bytes.write(to: file(run.id), options: .atomic)
        #endif
    }

    func load(_ id: UUID) throws -> AcceptanceRun {
        try JSONDecoder().decode(AcceptanceRun.self, from: Data(contentsOf: file(id)))
    }

    func history() throws -> [AcceptanceRun] {
        let files: [URL]
        do { files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile { return [] }
        return try files.compactMap { url in
            guard url.pathExtension == "json", let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else { return nil }
            return try load(id)
        }.sorted { $0.startedAt > $1.startedAt }
    }

    private func file(_ id: UUID) -> URL { directory.appending(path: "\(id.uuidString).json") }
}

actor AcceptanceEngine {
    private let catalog: AcceptanceCatalog
    private let store: AcceptanceStore
    private let recorder: DiagnosticRecorder
    private let build: DiagnosticBuild
    private let clock: @Sendable () -> Date
    private var active: Task<[AcceptanceRun], Error>?
    private var quarantinedResources: Set<AcceptanceResource> = []

    init(catalog: AcceptanceCatalog, store: AcceptanceStore,
         recorder: DiagnosticRecorder = .shared, build: DiagnosticBuild = .current,
         clock: @escaping @Sendable () -> Date = { .now }) {
        self.catalog = catalog
        self.store = store
        self.recorder = recorder
        self.build = build
        self.clock = clock
    }

    func run(selecting ids: Set<String>? = nil,
             authorized: Set<String> = [], catalog override: AcceptanceCatalog? = nil) async throws -> AcceptanceRun {
        let selection = try (override ?? catalog).selecting(ids)
        let result = try await schedule { [try await self.execute(selection, authorized: authorized)] }
        guard let run = result.first else { throw AcceptanceEngineError.missingRun }
        return run
    }

    func runBatch(_ plans: [AcceptancePlan], rehearsals: Set<AcceptanceScenario> = []) async throws -> [AcceptanceRun] {
        let scenarios = plans.map(\.scenario)
        let allowed: [AcceptanceScenario] = [.engineCancellation, .engineInterruption]
        guard !plans.isEmpty, scenarios.count <= 7, Set(scenarios).count == scenarios.count,
              rehearsals.isSubset(of: allowed), rehearsals.isDisjoint(with: scenarios) else {
            throw AcceptanceEngineError.invalidCatalog
        }
        let planned = scenarios + allowed.filter(rehearsals.contains)
        let selections = try plans.map { try $0.catalog.selecting($0.selected) }
        let id = UUID()
        return try await schedule {
            var runs: [AcceptanceRun] = []
            for (plan, initialSelection) in zip(plans, selections) {
                if Task.isCancelled { break }
                var selected = initialSelection
                var retestOf: UUID?
                if let source = plan.retestFrom {
                    guard let previous = runs.first(where: { $0.batch?.scenario == source }) else {
                        throw AcceptanceEngineError.invalidCatalog
                    }
                    let retry = previous.retryableFailures.intersection(plan.selected)
                    if retry.isEmpty { continue }
                    selected = try plan.catalog.selecting(retry)
                    guard selected.allSatisfy({ $0.kind == .local }) else {
                        throw AcceptanceEngineError.invalidCatalog
                    }
                    retestOf = previous.id
                }
                let authorized = plan.authorized.intersection(selected.map(\.id))
                let context = AcceptanceBatchContext(id: id, scenario: plan.scenario, planned: planned,
                                                     authorizedTests: authorized.sorted(), retestOf: retestOf)
                runs.append(try await self.execute(selected, authorized: authorized, batch: context,
                                                   after: runs.last?.finishedAt))
            }
            return runs
        }
    }

    func rehearse(_ plan: AcceptancePlan, in batch: AcceptanceBatchContext) async throws {
        guard active == nil else { throw AcceptanceEngineError.alreadyRunning }
        guard [.engineCancellation, .engineInterruption].contains(plan.scenario),
              batch.planned.contains(plan.scenario),
              !(try store.history()).contains(where: { $0.batch?.id == batch.id && $0.batch?.scenario == plan.scenario })
        else { throw AcceptanceEngineError.invalidCatalog }
        let selection = try plan.catalog.selecting(plan.selected)
        let context = AcceptanceBatchContext(id: batch.id, scenario: plan.scenario, planned: batch.planned,
                                             authorizedTests: plan.authorized.sorted())
        _ = try await schedule { [try await self.execute(selection, authorized: plan.authorized, batch: context)] }
    }

    private func schedule(_ body: @escaping @Sendable () async throws -> [AcceptanceRun]) async throws -> [AcceptanceRun] {
        guard active == nil else { throw AcceptanceEngineError.alreadyRunning }
        _ = try recoverInterruptedRuns()
        let task = Task { try await body() }
        active = task
        defer { active = nil }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    func cancel() { active?.cancel() }

    func history() throws -> [AcceptanceRun] {
        if active != nil { return try store.history() }
        return try recoverInterruptedRuns()
    }

    private func recoverInterruptedRuns() throws -> [AcceptanceRun] {
        try store.history().map { existing in
            guard existing.finishedAt == nil else { return existing }
            var run = existing
            let latestRecorded = run.results
                .flatMap { [$0.startedAt, $0.finishedAt].compactMap { $0 } }.max() ?? run.startedAt
            let now = max(clock(), max(run.startedAt, latestRecorded))
            for index in run.results.indices where run.results[index].outcome == nil {
                run.results[index].outcome = run.results[index].startedAt == nil ? .cancelled : .unverified
                run.results[index].reason = .interruption
                run.results[index].finishedAt = now
            }
            run.finishedAt = now
            try store.save(run)
            return run
        }
    }

    private func execute(_ selection: [AcceptanceCase], authorized: Set<String>,
                         batch: AcceptanceBatchContext? = nil, after previousRun: Date? = nil) async throws -> AcceptanceRun {
        let now = clock()
        let started = max(now, previousRun ?? now)
        var run = AcceptanceRun(build: build, startedAt: started, results: selection.map {
            AcceptanceResult(testID: $0.id, feature: $0.feature, issue: $0.issue, version: $0.version,
                             kind: $0.kind, traceID: UUID())
        }, batch: batch)
        let selectedIDs = Set(selection.map(\.id))
        try store.save(run)
        return try await withThrowingTaskGroup(of: (Int, Completion).self) { group in
            // The wall clock may move backwards while the batch is active.
            var recordedAt = started
            var running: [Int: Set<AcceptanceResource>] = [:]
            var quarantined: [String: Set<AcceptanceResource>] = [:]
            defer {
                for resources in running.values { quarantinedResources.formUnion(resources) }
            }
            while run.results.contains(where: { $0.outcome == nil }) {
                if Task.isCancelled { group.cancelAll() }
                let recorded = Dictionary(uniqueKeysWithValues: run.results.map { ($0.testID, $0.outcome) })
                for index in selection.indices where run.results[index].outcome == nil && running[index] == nil {
                    let test = selection[index]
                    let blockers = test.dependencies.filter { (recorded[$0] ?? nil).map { $0 != .pass } ?? false }
                    let cleanupBlockers = quarantined.compactMap { id, resources in
                        resources.isDisjoint(with: test.resources) ? nil : id
                    }
                    let immediate: AcceptanceVerdict?
                    if Task.isCancelled { immediate = .init(.cancelled, .cancellation) }
                    else if !test.dependencies.allSatisfy({ (recorded[$0] ?? nil) != nil }) { continue }
                    else if !blockers.isEmpty { immediate = .init(.blocked, .dependency) }
                    else if !test.afterIfSelected.intersection(selectedIDs).allSatisfy({ (recorded[$0] ?? nil) != nil }) { continue }
                    else if !quarantinedResources.isDisjoint(with: test.resources) { immediate = .init(.blocked, .cleanup) }
                    else if [.sideEffect, .remoteRead].contains(test.kind) && !authorized.contains(test.id) {
                        immediate = .init(.blocked, .authorization)
                    }
                    else if test.kind == .manual { immediate = .init(.needsManual) }
                    else { immediate = nil }
                    if let immediate {
                        run.results[index].blockingTests = immediate.reason == .cleanup ? cleanupBlockers.sorted() : blockers.sorted()
                        recordedAt = max(clock(), recordedAt)
                        try finish(&run, index: index, completion: .init(verdict: immediate), at: recordedAt)
                        continue
                    }
                    guard running.count < 4,
                          running.values.allSatisfy({ $0.isDisjoint(with: test.resources) }) else { continue }
                    let context = AcceptanceContext(runID: run.id, testID: test.id, traceID: run.results[index].traceID)
                    recordedAt = max(clock(), recordedAt)
                    run.results[index].startedAt = recordedAt
                    try store.save(run)
                    recorder.record(.acceptanceCase, .started, traceID: context.traceID, runID: context.runID, testID: context.testID)
                    running[index] = test.resources
                    group.addTask { (index, await Self.perform(test, context: context)) }
                }
                if !running.isEmpty, let (index, completion) = try await group.next() {
                    if let resources = running.removeValue(forKey: index), completion.cleanupFailed {
                        quarantined[selection[index].id] = resources
                        quarantinedResources.formUnion(resources)
                    }
                    recordedAt = max(clock(), recordedAt)
                    try finish(&run, index: index, completion: completion, at: recordedAt)
                }
            }
            run.finishedAt = max(clock(), recordedAt)
            try store.save(run)
            return run
        }
    }

    private struct Completion: Sendable {
        let verdict: AcceptanceVerdict
        var cleanupFailed = false
    }

    private static func perform(_ test: AcceptanceCase, context: AcceptanceContext) async -> Completion {
        let (first, ranOperation) = await withTaskGroup(of: (AcceptanceVerdict?, Bool).self) { group in
            group.addTask {
                var ranOperation = false
                do {
                    try Task.checkCancellation()
                    if let prerequisite = await test.prerequisite() { return (prerequisite, false) }
                    try Task.checkCancellation()
                    ranOperation = true
                    return (try await test.operation(context), true)
                } catch is CancellationError { return (.init(.cancelled, .cancellation), ranOperation) }
                catch { return (.init(.fail, .assertion), ranOperation) }
            }
            group.addTask {
                do {
                    try await Task.sleep(for: test.timeout)
                    return (.init(.fail, .timeout), false)
                } catch { return (nil, false) }
            }
            let first = await group.next()
            group.cancelAll()
            let second = await group.next()
            return (first?.0 ?? .init(.cancelled, .cancellation), first?.1 == true || second?.1 == true)
        }
        guard ranOperation else { return Completion(verdict: first) }
        // Cleanup runs exactly once, including on cancellation. Keep resources
        // reserved until the operation and cleanup have both returned.
        let cleanupFailed = await Task.detached {
            do { try await test.cleanup(context); return false }
            catch { return true }
        }.value
        let verdict: AcceptanceVerdict
        if cleanupFailed && first.outcome == .pass { verdict = .init(.fail, .cleanup) }
        else if Task.isCancelled && first.outcome == .pass { verdict = .init(.cancelled, .cancellation) }
        else { verdict = first }
        return Completion(verdict: verdict, cleanupFailed: cleanupFailed)
    }

    private func finish(_ run: inout AcceptanceRun, index: Int, completion: Completion, at timestamp: Date) throws {
        run.results[index].outcome = completion.verdict.outcome
        run.results[index].reason = completion.verdict.reason
        run.results[index].finishedAt = timestamp
        run.results[index].cleanupFailed = completion.cleanupFailed
        try store.save(run)
        let result = run.results[index]
        switch completion.verdict.outcome {
        case .pass: recorder.record(.acceptanceCase, .succeeded, traceID: result.traceID, runID: run.id, testID: result.testID)
        case .fail: recorder.record(.acceptanceCase, .failed, traceID: result.traceID, code: .acceptanceFailed, runID: run.id, testID: result.testID)
        case .cancelled: recorder.record(.acceptanceCase, .cancelled, traceID: result.traceID, runID: run.id, testID: result.testID)
        default: recorder.record(.acceptanceCase, .observed, traceID: result.traceID, runID: run.id, testID: result.testID)
        }
    }
}
