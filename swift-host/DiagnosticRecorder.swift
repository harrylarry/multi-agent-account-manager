import Foundation
import OSLog

enum DiagnosticFeature: String, Codable, CaseIterable {
    case cookie = "DH-COOKIE"
    case platform = "DH-PLATFORM"
    case proxySubscription = "DH-PROXY-SUB"
}

enum DiagnosticStage: String, Codable, CaseIterable {
    case previewTapped, readInput, decodeInput, validateInput, readAccountSnapshot
    case launch, active, background, memoryWarning, crashDelivery, hangDelivery
    case proxySubscriptionRefresh

    var feature: DiagnosticFeature {
        switch self {
        case .previewTapped, .readInput, .decodeInput, .validateInput: return .cookie
        case .proxySubscriptionRefresh: return .proxySubscription
        default: return .platform
        }
    }
}

enum DiagnosticKind: String, Codable {
    case observed, started, succeeded, failed, cancelled
}

enum DiagnosticCode: String, Codable {
    case inputRejected, domainOutsideProvider, snapshotUnavailable, operationFailed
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
    private var check: (DiagnosticStage, ContinuousClock.Instant)?

    init(recorder: DiagnosticRecorder = .shared, accountID: UUID? = nil) {
        self.recorder = recorder
        self.account = recorder.accountAlias(accountID)
    }

    func observed(_ stage: DiagnosticStage) {
        recorder.record(stage, .observed, traceID: id, account: account)
    }

    func start(_ stage: DiagnosticStage) {
        finish(.succeeded)
        check = (stage, .now)
        recorder.record(stage, .started, traceID: id, account: account)
    }

    func finish(_ kind: DiagnosticKind, code: DiagnosticCode? = nil) {
        guard let (stage, start) = check else { return }
        check = nil
        let elapsed = start.duration(to: .now).components
        let milliseconds = elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000
        recorder.record(stage, kind, traceID: id, account: account, elapsed: Int(milliseconds), code: code)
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
                account: UUID? = nil, elapsed: Int? = nil, code: DiagnosticCode? = nil, observedCount: Int? = nil) {
        let event = DiagnosticEvent(timestamp: .now, processID: processID, traceID: traceID,
                                    runID: nil, testID: nil, account: account, build: build,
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
