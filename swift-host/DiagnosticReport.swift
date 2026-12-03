import Foundation

struct DiagnosticStateSnapshot: Encodable, Sendable {
    struct AccountCounts: Encodable, Sendable {
        let muse: Int
        let hark: Int
        let authenticated: Int
        let configuredProxy: Int
        let cleanupReservations: Int
    }

    let capturedAt: Date
    let accounts: AccountCounts?
    let unresolvedSends: Int?

    @MainActor
    static func capture(accountFile: URL) -> Self {
        let now = Date.now
        let pending = ManagerSendLedger.unresolvedDiagnosticCount(accountFile: accountFile)
        guard let file = try? ManagerAccountFile.load(accountFile),
              (try? file.requireConsistentAccounts()) != nil else {
            return Self(capturedAt: now, accounts: nil, unresolvedSends: pending)
        }
        let rows = file.accounts.filter { ["muse", "hark"].contains($0["providerId"] as? String ?? "") }
        return Self(capturedAt: now, accounts: AccountCounts(
            muse: rows.filter { $0["providerId"] as? String == "muse" }.count,
            hark: rows.filter { $0["providerId"] as? String == "hark" }.count,
            authenticated: rows.filter { $0["authState"] as? String == "authenticated" }.count,
            configuredProxy: rows.filter { ($0["proxy"] as? [String: Any])?["enabled"] as? Bool == true }.count,
            cleanupReservations: file.pendingCleanup.count), unresolvedSends: pending)
    }
}

struct DiagnosticReport {
    struct Manifest: Encodable {
        let schemaVersion: Int
        let reportID: UUID
        let exportedAt: Date
        let build: DiagnosticBuild
        let deviceModel: String
        let systemVersion: String
        let executionEnvironment: String
        let scope: Scope
        let eventCount: Int
        let persistenceIssue: DiagnosticRecorder.PersistenceIssue?
        let missingEvidence: [String]
    }

    struct Scope: Encodable {
        let from: Date
        let through: Date
        let feature: DiagnosticFeature?
        let latestFailure: Bool
    }

    let manifest: Manifest
    let events: [DiagnosticEvent]
    let run: AcceptanceRun?
    let state: DiagnosticStateSnapshot?

    init(snapshot: DiagnosticRecorder.Snapshot, scope: Scope, build: DiagnosticBuild = .current,
         deviceModel: String, systemVersion: String, run: AcceptanceRun? = nil,
         state: DiagnosticStateSnapshot? = nil) {
        self.run = run
        self.state = state
        let matching = snapshot.events.filter {
            (scope.feature == nil || scope.feature == $0.feature) && $0.runID == run?.id
        }
        let selected: [DiagnosticEvent]
        let reportScope: Scope
        if let run {
            // A run's correlation ID remains valid across a wall-clock adjustment.
            let timestamps = matching.map(\.timestamp)
            let from = min(run.startedAt, timestamps.min() ?? run.startedAt)
            let through = max(max(scope.through, run.finishedAt ?? run.startedAt), timestamps.max() ?? from)
            selected = matching
            reportScope = Scope(from: from, through: through, feature: scope.feature, latestFailure: scope.latestFailure)
        } else {
            selected = matching.filter { scope.from <= $0.timestamp && $0.timestamp <= scope.through }
            reportScope = scope
        }
        let events: [DiagnosticEvent]
        if scope.latestFailure {
            let id = selected.last(where: { $0.kind == .failed })?.traceID
            events = snapshot.events.filter { $0.traceID == id }
        } else {
            events = selected
        }
        self.events = events
        var gaps = ["installationSignature"]
        if state?.accounts == nil { gaps.append("businessState") }
        if let state, state.unresolvedSends == nil { gaps.append("sendLedgerState") }
        if !events.contains(where: { $0.feature == .network }) { gaps.append("networkMetrics") }
        if !events.contains(where: { $0.stage.isProtocolEvent }) { gaps.append("protocolEvents") }
        if run == nil { gaps.insert("automatedRun", at: 0) }
        if let run, run.results.contains(where: { result in
            let trace = events.filter { $0.traceID == result.traceID && $0.stage == .acceptanceCase }
            return trace.isEmpty || (result.reason != .interruption && !trace.contains { $0.kind != .started })
        }) { gaps.append("incompleteRunEvents") }
        if build.gitSHA == nil { gaps.append("buildGitSHA") }
        if events.isEmpty { gaps.append("matchingEvents") }
        #if targetEnvironment(simulator)
        let environment = "simulator"
        #else
        let environment = "device"
        #endif
        manifest = Manifest(schemaVersion: run == nil ? 7 : 8, reportID: UUID(), exportedAt: .now, build: build,
                            deviceModel: deviceModel, systemVersion: systemVersion, executionEnvironment: environment, scope: reportScope,
                            eventCount: events.count, persistenceIssue: snapshot.persistenceIssue,
                            missingEvidence: gaps)
    }

    var summary: String {
        var output = """
        # Diehao diagnostics

        Build: \(manifest.build.version) (\(manifest.build.number))
        Git: \(manifest.build.gitSHA ?? "UNVERIFIED")
        Events: \(events.count)

        """
        for failure in events.filter({ $0.kind == .failed }).suffix(10) {
            output += "\n- \(failure.feature.rawValue) / \(failure.stage.rawValue) / \(failure.code?.rawValue ?? "unknown")"
        }
        for result in run?.results ?? [] {
            output += "\n- \(result.testID) · \(result.outcome?.rawValue ?? "UNVERIFIED")"
        }
        output += "\n\nRoot cause: UNVERIFIED\nMissing evidence: \(manifest.missingEvidence.joined(separator: ", "))\n"
        if let issue = manifest.persistenceIssue { output += "Journal: \(issue.rawValue)\n" }
        return output
    }

    func export() throws -> URL {
        try Self.saveArchive(archive(), prefix: "diehao-diagnostic", id: manifest.reportID)
    }

    private func archive() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        var lines = Data()
        var protocolLines = Data()
        var networkLines = Data()
        for event in events {
            let line = try encoder.encode(event)
            lines.append(line)
            lines.append(0x0a)
            if event.stage.isProtocolEvent {
                protocolLines.append(line)
                protocolLines.append(0x0a)
            }
            if event.feature == .network {
                networkLines.append(line)
                networkLines.append(0x0a)
            }
        }
        var entries = [
            ("manifest.json", try encoder.encode(manifest)),
            ("summary.md", Data(summary.utf8)),
            ("events.jsonl", lines),
            ("protocol-events.jsonl", protocolLines),
            ("network-metrics.jsonl", networkLines),
            ("state-snapshot.json", try encoder.encode(state))
        ]
        if let run { entries.append(("test-results.json", try encoder.encode(run))) }
        return DiagnosticZIP.make(entries, date: manifest.exportedAt)
    }

    static func exportBatch(_ runs: [AcceptanceRun], snapshot: DiagnosticRecorder.Snapshot,
                            deviceModel: String, systemVersion: String,
                            state: DiagnosticStateSnapshot? = nil) throws -> URL {
        guard let batch = runs.first?.batch, !runs.isEmpty, runs.count <= 9,
              runs.allSatisfy({ $0.batch?.id == batch.id && $0.finishedAt != nil }) else {
            throw AcceptanceEngineError.missingRun
        }
        struct Index: Encodable {
            let schemaVersion = 1
            let batchID: UUID
            let planned: [AcceptanceScenario]
            let runIDs: [UUID]
        }
        let through = Date()
        let index = Index(batchID: batch.id, planned: batch.planned, runIDs: runs.map(\.id))
        var entries = [("batch.json", try JSONEncoder().encode(index))]
        for run in runs {
            let scope = Scope(from: run.startedAt, through: through, feature: nil, latestFailure: false)
            let report = Self(snapshot: snapshot, scope: scope, deviceModel: deviceModel,
                              systemVersion: systemVersion, run: run, state: state)
            entries.append(("run-\(run.id.uuidString).zip", try report.archive()))
        }
        return try saveArchive(DiagnosticZIP.make(entries, date: through), prefix: "diehao-batch", id: UUID())
    }

    private static func saveArchive(_ archive: Data, prefix: String, id: UUID) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: "DiehaoDiagnosticExports")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: directory,
                      includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where (file.lastPathComponent.hasPrefix("diehao-diagnostic-") ||
            file.lastPathComponent.hasPrefix("diehao-batch-")) && file.pathExtension == "zip" {
            if let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               modified < Date().addingTimeInterval(-86_400) {
                try? FileManager.default.removeItem(at: file)
            }
        }
        let url = directory.appending(path: "\(prefix)-\(id.uuidString).zip")
        try archive.write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }
}

// ZIP method 0 (stored). Reports have three short ASCII names and a bounded journal,
// so all entry sizes and offsets fit in ZIP32.
enum DiagnosticZIP {
    static func make(_ entries: [(String, Data)], date: Date) -> Data {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = min(2107, max(1980, parts.year ?? 1980))
        let yearBits = UInt16(year - 1980) << 9
        let monthBits = UInt16(parts.month ?? 1) << 5
        let dayBits = UInt16(parts.day ?? 1)
        let hourBits = UInt16(parts.hour ?? 0) << 11
        let minuteBits = UInt16(parts.minute ?? 0) << 5
        let secondBits = UInt16(parts.second ?? 0) / 2
        let zipDate = yearBits | monthBits | dayBits
        let zipTime = hourBits | minuteBits | secondBits
        var data = Data()
        var index = Data()
        for (name, bytes) in entries {
            let nameBytes = Data(name.utf8)
            let size = UInt32(bytes.count)
            let offset = UInt32(data.count)
            var header = Data()
            header.le(UInt16(20)) // Extractor version
            header.le(UInt16(0)) // Flags
            header.le(UInt16(0)) // Stored
            header.le(zipTime)
            header.le(zipDate)
            header.le(checksum(bytes))
            header.le(size)
            header.le(size)
            header.le(UInt16(nameBytes.count))
            header.le(UInt16(0)) // Extra length

            data.le(UInt32(0x04034b50))
            data.append(header)
            data.append(nameBytes)
            data.append(bytes)

            index.le(UInt32(0x02014b50))
            index.le(UInt16(20)) // Creator version
            index.append(header)
            index.le(UInt16(0)) // Comment length
            index.le(UInt16(0)) // Disk
            index.le(UInt16(0)) // Internal attributes
            index.le(UInt32(0)) // External attributes
            index.le(offset)
            index.append(nameBytes)
        }
        let indexOffset = UInt32(data.count)
        data.append(index)
        data.le(UInt32(0x06054b50))
        data.le(UInt16(0))
        data.le(UInt16(0))
        data.le(UInt16(entries.count))
        data.le(UInt16(entries.count))
        data.le(UInt32(index.count))
        data.le(indexOffset)
        data.le(UInt16(0))
        return data
    }

    private static let crcTable: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 {
            value = (value >> 1) ^ (value & 1 == 0 ? 0 : 0xedb88320)
        }
        return value
    }

    private static func checksum(_ bytes: Data) -> UInt32 {
        ~bytes.reduce(UInt32.max) { ($0 >> 8) ^ crcTable[Int(($0 ^ UInt32($1)) & 0xff)] }
    }
}

private extension Data {
    mutating func le<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
