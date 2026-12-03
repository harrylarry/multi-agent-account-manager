import Foundation
import OSLog

enum DiagnosticFeature: String, Codable, CaseIterable {
    case cookie = "DH-COOKIE"
    case backup = "DH-BACKUP"
    case platform = "DH-PLATFORM"
    case notification = "DH-NOTIFY"
    case fingerprint = "DH-FP-STREAM"
    case send = "DH-SEND-LEDGER"
    case network = "DH-NETWORK"
    case acceptance = "DH-DEVICE-ACCEPTANCE-INFRA"
    case museAuth = "DH-MUSE-AUTH"
    case noise = "DH-NOISE"
    case quota = "DH-QUOTA"
    case proxy = "DH-PROXY-DNS"
    case proxySubscription = "DH-PROXY-SUB"
    case harkSync = "DH-HARK-REST"
    case museSync = "DH-MUSE-SUB"
}

enum DiagnosticStage: String, Codable, CaseIterable {
    case previewTapped, readInput, decodeInput, validateInput, readAccountSnapshot
    case cookieFixtureWrite, cookieFixtureReadback, cookieFixtureScopeRejection, cookieFixtureIsolation, cookieFixtureRollback
    case backupPreviewDecode, backupPreviewPlan
    case backupRestoreDecode, backupRestorePlan, backupRestoreCredentials, backupRestoreCommit
    case backupRestoreReadback, backupRestoreRollback, backupRestoreStalePreview
    case launch, active, background, memoryWarning, crashDelivery, hangDelivery
    case acceptanceCase, acceptanceSentinel
    case accountRouting, sessionCookies, vmLease, gatewayToken, noiseHandshake, gatewayPing, quotaResponse
    case noiseClientHello, noiseServerHello, noiseClientFinish
    case harkRouting, harkCookies, harkList, harkUnread, harkMain, harkSSE, harkPoll
    case harkLiveEvent, harkDedup, harkReconnect
    case harkListening, harkCompletionSeen, harkNetworkDown, harkNetworkRestored, harkTransportInterrupted
    case museHistory, museUnreadRead, museUnreadWrite, museSubscription, museLiveEvent
    case museListening, museHistoryCompletion, museHistorySameCompletion
    case proxyBinding, proxyReachability, proxyExit, proxyWebExit, proxyConfigurationRejection
    case proxySubscriptionRefresh
    case notificationSchedule, notificationSuppressedInForeground
    case fingerprintLiveTerminal, fingerprintHistoryTerminal, fingerprintSampleUnavailable
    case sendPreflight, sendLedgerPrepare, sendTargetAllocation, sendLedgerStart, sendOutcome
    case sendAcknowledgement, sendCompleteReply, sendReconcile, sendLedgerFinalize
    case networkDNS, networkConnect, networkTLS, networkRequest, networkResponse

    var feature: DiagnosticFeature {
        switch self {
        case .previewTapped, .readInput, .decodeInput, .validateInput, .cookieFixtureWrite, .cookieFixtureReadback,
             .cookieFixtureScopeRejection, .cookieFixtureIsolation, .cookieFixtureRollback: return .cookie
        case .backupPreviewDecode, .backupPreviewPlan, .backupRestoreDecode, .backupRestorePlan,
             .backupRestoreCredentials, .backupRestoreCommit, .backupRestoreReadback, .backupRestoreRollback,
             .backupRestoreStalePreview: return .backup
        case .acceptanceCase, .acceptanceSentinel: return .acceptance
        case .accountRouting, .sessionCookies, .vmLease, .gatewayToken: return .museAuth
        case .noiseHandshake, .noiseClientHello, .noiseServerHello, .noiseClientFinish, .gatewayPing: return .noise
        case .harkRouting, .harkCookies, .harkList, .harkUnread, .harkMain, .harkSSE, .harkPoll,
             .harkLiveEvent, .harkDedup, .harkReconnect, .harkListening, .harkCompletionSeen,
             .harkNetworkDown, .harkNetworkRestored, .harkTransportInterrupted: return .harkSync
        case .museHistory, .museUnreadRead, .museUnreadWrite, .museSubscription, .museLiveEvent,
             .museListening, .museHistoryCompletion, .museHistorySameCompletion: return .museSync
        case .quotaResponse: return .quota
        case .proxyBinding, .proxyReachability, .proxyExit, .proxyWebExit, .proxyConfigurationRejection: return .proxy
        case .proxySubscriptionRefresh: return .proxySubscription
        case .notificationSchedule, .notificationSuppressedInForeground: return .notification
        case .fingerprintLiveTerminal, .fingerprintHistoryTerminal, .fingerprintSampleUnavailable: return .fingerprint
        case .sendPreflight, .sendLedgerPrepare, .sendTargetAllocation, .sendLedgerStart, .sendOutcome,
             .sendAcknowledgement, .sendCompleteReply, .sendReconcile, .sendLedgerFinalize: return .send
        case .networkDNS, .networkConnect, .networkTLS, .networkRequest, .networkResponse: return .network
        default: return .platform
        }
    }

    var isProtocolEvent: Bool {
        switch self {
        case .noiseHandshake, .noiseClientHello, .noiseServerHello, .noiseClientFinish, .gatewayPing,
             .harkSSE, .harkPoll, .harkLiveEvent, .harkDedup, .harkReconnect, .harkListening,
             .harkCompletionSeen, .harkTransportInterrupted, .museSubscription, .museLiveEvent,
             .museListening, .museHistoryCompletion, .museHistorySameCompletion,
             .sendAcknowledgement, .sendCompleteReply:
            return true
        default:
            return false
        }
    }
}

enum DiagnosticKind: String, Codable {
    case observed, started, succeeded, failed, cancelled
}

enum DiagnosticCode: String, Codable {
    case inputRejected, domainOutsideProvider, snapshotUnavailable, acceptanceFailed
    case notificationScheduleRejected
    case backupOperationFailed, backupRollbackUnverified
    case operationFailed, observationRejected, requestTimedOut, transportUnavailable
    case proxyAccountStoreUnreadable, proxyAccountUnavailable, proxyBindingMissing, proxyBindingDisabled
    case proxyBindingInvalid, proxyProtocolMismatch, proxyCredentialUnavailable, proxyConfigurationUnsupported
    case sendInputInvalid, sendLedgerUnavailable, sendReconcileRequired, sendRouteChanged, sendOutcomeUncertain
}

struct DiagnosticProbe: Sendable {
    let traceID: UUID
    let context: AcceptanceContext?
    let account: UUID?

    @MainActor
    init(accountID: UUID?, context: AcceptanceContext? = nil) {
        self.traceID = context?.traceID ?? UUID()
        self.context = context
        self.account = DiagnosticRecorder.shared.accountAlias(accountID)
    }

    func record(_ stage: DiagnosticStage, _ kind: DiagnosticKind, code: DiagnosticCode? = nil,
                elapsed: Int? = nil) {
        DiagnosticRecorder.shared.record(stage, kind, traceID: traceID, account: account, elapsed: elapsed,
                                         code: code, runID: context?.runID, testID: context?.testID)
    }

    func step<T>(_ stage: DiagnosticStage, validates: (T) -> Bool = { _ in true },
                 failureCode: (Error) -> DiagnosticCode? = { _ in nil },
                 operation: () async throws -> T) async throws -> T {
        let start = ContinuousClock.now
        record(stage, .started)
        do {
            let result = try await operation()
            try Task.checkCancellation()
            let duration = start.duration(to: .now).components
            let elapsed = Int(duration.seconds * 1000 + duration.attoseconds / 1_000_000_000_000_000)
            if validates(result) { record(stage, .succeeded, elapsed: elapsed) }
            else { record(stage, .failed, code: .observationRejected, elapsed: elapsed) }
            return result
        } catch {
            if Task.isCancelled || error is CancellationError {
                record(stage, .cancelled)
                throw CancellationError()
            }
            let code = failureCode(error) ?? ((error as? URLError)?.code == .timedOut ? .requestTimedOut : .operationFailed)
            record(stage, .failed, code: code)
            throw error
        }
    }

    static func step<T>(_ probe: Self?, _ stage: DiagnosticStage, validates: (T) -> Bool = { _ in true },
                        operation: () async throws -> T) async throws -> T {
        guard let probe else { return try await operation() }
        return try await probe.step(stage, validates: validates, operation: operation)
    }
}

struct DiagnosticBuild: Codable, Equatable {
    let version: String
    let number: String
    let gitSHA: String?
    let bundleID: String
    let testCatalogVersion: Int

    static let current: Self = {
        let bundle = Bundle.main
        let sha = bundle.object(forInfoDictionaryKey: "DiehaoGitSHA") as? String
        let catalog = bundle.object(forInfoDictionaryKey: "DiehaoTestCatalogVersion") as? Int
        return Self(version: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
                    number: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown",
                    gitSHA: sha.flatMap { $0.range(of: "^[0-9a-f]{40}$", options: .regularExpression) == nil ? nil : $0 },
                    bundleID: bundle.bundleIdentifier ?? "unknown", testCatalogVersion: catalog ?? 1)
    }()
}

struct DiagnosticEvent: Codable, Equatable {
    let timestamp: Date
    let processID: UUID
    let traceID: UUID
    let runID: UUID?
    let testID: String?
    let account: UUID?
    let build: DiagnosticBuild
    let feature: DiagnosticFeature
    let stage: DiagnosticStage
    let kind: DiagnosticKind
    let elapsedMilliseconds: Int?
    let code: DiagnosticCode?
    let observedCount: Int?
}

@MainActor
final class DiagnosticTrace {
    private let recorder: DiagnosticRecorder
    private let id = UUID()
    private let account: UUID?
    private let acceptance: AcceptanceContext?
    private var check: (DiagnosticStage, ContinuousClock.Instant)?

    init(recorder: DiagnosticRecorder = .shared, accountID: UUID? = nil, acceptance: AcceptanceContext? = nil) {
        self.recorder = recorder
        self.account = recorder.accountAlias(accountID)
        self.acceptance = acceptance
    }

    func observed(_ stage: DiagnosticStage) {
        record(stage, .observed)
    }

    func start(_ stage: DiagnosticStage) {
        finish(.succeeded)
        check = (stage, .now)
        record(stage, .started)
    }

    func finish(_ kind: DiagnosticKind, code: DiagnosticCode? = nil) {
        guard let (stage, start) = check else { return }
        check = nil
        let elapsed = start.duration(to: .now).components
        let milliseconds = elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000
        record(stage, kind, elapsed: Int(milliseconds), code: code)
    }

    private func record(_ stage: DiagnosticStage, _ kind: DiagnosticKind, elapsed: Int? = nil, code: DiagnosticCode? = nil) {
        recorder.record(stage, kind, traceID: acceptance?.traceID ?? id, account: account, elapsed: elapsed,
                        code: code, runID: acceptance?.runID, testID: acceptance?.testID)
    }
}

final class DiagnosticRecorder: @unchecked Sendable {
    static let shared = DiagnosticRecorder(directory: URL.applicationSupportDirectory
        .appending(path: "Diagnostics-v1", directoryHint: .isDirectory))

    private let queue = DispatchQueue(label: "com.ldjx.accountmanager.diagnostics", qos: .utility)
    private let logger = Logger(subsystem: "com.ldjx.accountmanager", category: "diagnostics")
    private let directory: URL
    private let build: DiagnosticBuild
    private let processID = UUID()
    private let limit: Int
    private let retention: TimeInterval = 7 * 24 * 60 * 60
    private var events: [DiagnosticEvent]?
    private var persistenceIssue: PersistenceIssue?
    @MainActor private var aliases: [UUID: UUID] = [:]

    enum PersistenceIssue: String, Codable {
        case unavailable, unreadable
    }

    struct Snapshot {
        let events: [DiagnosticEvent]
        let persistenceIssue: PersistenceIssue?
    }

    init(directory: URL, build: DiagnosticBuild = .current, limit: Int = 512) {
        self.directory = directory
        self.build = build
        self.limit = limit
    }

    @MainActor
    func accountAlias(_ id: UUID?) -> UUID? {
        guard let id else { return nil }
        if let alias = aliases[id] { return alias }
        let alias = UUID()
        if aliases.count < 512 { aliases[id] = alias }
        return alias
    }

    func record(_ stage: DiagnosticStage, _ kind: DiagnosticKind, traceID: UUID = UUID(),
                account: UUID? = nil, elapsed: Int? = nil, code: DiagnosticCode? = nil, observedCount: Int? = nil,
                runID: UUID? = nil, testID: String? = nil) {
        let event = DiagnosticEvent(timestamp: .now, processID: processID, traceID: traceID,
                                    runID: runID, testID: testID, account: account, build: build,
                                    feature: stage.feature, stage: stage, kind: kind,
                                    elapsedMilliseconds: elapsed, code: code, observedCount: observedCount)
        queue.async {
            self.loadIfNeeded()
            self.events?.append(event)
            self.trim()
            self.persist()
        }
    }

    func snapshot() async -> Snapshot {
        await withCheckedContinuation { continuation in
            queue.async {
                self.loadIfNeeded()
                self.trim()
                continuation.resume(returning: Snapshot(events: self.events ?? [],
                                                        persistenceIssue: self.persistenceIssue))
            }
        }
    }

    private var journal: URL { directory.appending(path: "events.json") }

    private func loadIfNeeded() {
        guard events == nil else { return }
        do {
            let size = try journal.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
            guard size <= 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
            events = try JSONDecoder().decode([DiagnosticEvent].self, from: Data(contentsOf: journal))
        } catch CocoaError.fileReadNoSuchFile {
            events = []
        } catch CocoaError.fileNoSuchFile {
            events = []
        } catch {
            persistenceIssue = .unreadable
            events = []
        }
    }

    private func trim() {
        guard var retained = events else { return }
        let cutoff = Date().addingTimeInterval(-retention)
        retained.removeAll { $0.timestamp < cutoff }
        events = Array(retained.suffix(limit))
    }

    private func persist() {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var privateDirectory = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try privateDirectory.setResourceValues(values)
            let data = try JSONEncoder().encode(events ?? [])
            try data.write(to: journal, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            if persistenceIssue == nil { logger.error("Diagnostic journal unavailable") }
            persistenceIssue = .unavailable
        }
    }
}
