import Foundation

enum AcceptanceRehearsal {
    static let sentinelID = "DH-ENGINE-SENTINEL-01"

    static func isolation(independent: [AcceptanceCase], retest: Bool = false) throws -> AcceptancePlan {
        let dirty = AcceptanceResource.proxy(UUID())
        let prerequisite = AcceptanceCase(id: "DH-ENGINE-PREREQUISITE-01", feature: "DH-DEVICE-ACCEPTANCE-INFRA",
            issue: 52, version: 1, kind: .local, operation: { _ in .init(.pass) })
        let unsafeCleanup = AcceptanceCase(id: "DH-ENGINE-CLEANUP-01", feature: "DH-DEVICE-ACCEPTANCE-INFRA",
            issue: 52, version: 1, kind: .local, dependencies: [prerequisite.id], resources: [dirty],
            operation: { _ in .init(.pass) }, cleanup: { _ in throw CocoaError(.fileWriteUnknown) })
        let affected = AcceptanceCase(id: "DH-ENGINE-QUARANTINE-01", feature: "DH-DEVICE-ACCEPTANCE-INFRA",
            issue: 52, version: 1, kind: .local, dependencies: [prerequisite.id], resources: [dirty],
            operation: { _ in .init(.fail, .assertion) })
        let tests = [prerequisite, unsafeCleanup, affected] + independent
        return AcceptancePlan(scenario: retest ? .engineRetest : .engineIsolation, catalog: try AcceptanceCatalog(tests),
                              selected: Set(tests.map(\.id)), retestFrom: retest ? .engineIsolation : nil)
    }

    static func pause(_ scenario: AcceptanceScenario) throws -> AcceptancePlan {
        let sentinel = AcceptanceCase(id: sentinelID, feature: "DH-DEVICE-ACCEPTANCE-INFRA",
            issue: 52, version: 1, kind: .sideEffect, timeout: .seconds(60), operation: { context in
                // A one-time local journal marker represents the side effect. No account
                // files, credentials, or network services are involved.
                DiagnosticRecorder.shared.record(.acceptanceSentinel, .observed, traceID: context.traceID,
                                                 runID: context.runID, testID: context.testID)
                try await Task.sleep(for: .seconds(45))
                return .init(.unverified, .evidenceMissing)
            })
        let pending = AcceptanceCase(id: "DH-ENGINE-AFTER-SENTINEL-01", feature: "DH-DEVICE-ACCEPTANCE-INFRA",
            issue: 52, version: 1, kind: .local, dependencies: [sentinel.id],
            operation: { _ in .init(.fail, .assertion) })
        return AcceptancePlan(scenario: scenario, catalog: try AcceptanceCatalog([sentinel, pending]),
                              selected: [sentinel.id, pending.id], authorized: [sentinel.id])
    }
}
