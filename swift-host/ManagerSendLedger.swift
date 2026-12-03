import CryptoKit
import Darwin
import Foundation

@MainActor
final class ManagerSendLedger {
    enum Status: String, Codable {
        case prepared = "PREPARED"
        case inFlight = "IN_FLIGHT"
        case confirmed = "CONFIRMED"
        case failed = "DEFINITIVELY_FAILED"
        case unknown = "UNKNOWN"
    }

    enum Kind: String, Codable {
        case message = "MESSAGE"
        case muse = "NEW_MUSE_CONVERSATION"
        case fingerprint = "FINGERPRINT_PROBE"
        case hark = "HARK_MESSAGE"
        case harkVerified = "HARK_VERIFIED_PROBE"
        case harkFingerprint = "HARK_FINGERPRINT_PROBE"
        case room = "ROOM_MESSAGE" // Read older journals before dropping retired room entries.
    }

    enum Failure: String, Error {
        case sessionPreparation = "session_preparation_failed"
        case routingChanged = "account_routing_changed"
        case cancelled = "cancelled_before_write"
        case timedOut = "timed_out_before_write"
    }

    struct Entry: Codable {
        let sendID: String
        let accountID: String
        var conversationID: String
        let digest: String
        let startedAt: UInt64
        var status: Status
        var error: String?
        let kind: Kind
        let missionID: String?
        let harkMainDigest: String?

        enum CodingKeys: String, CodingKey {
            case sendID = "send_id"
            case accountID = "account_uuid"
            case conversationID = "conversation_id"
            case digest, status, error, kind
            case startedAt = "started_at_ms"
            case missionID = "mission_id"
            case harkMainDigest = "hark_main_digest"
        }
    }

    private struct Journal: Codable {
        let version: Int
        var attempts: [Entry]
    }

    private let file: URL
    private var journal = Journal(version: 1, attempts: [])
    private(set) var unavailable = false

    init(accountFile: URL) {
        file = accountFile.deletingLastPathComponent().appending(path: "send-ledger.json")
        do {
            let data = try Data(contentsOf: file)
            journal = try JSONDecoder().decode(Journal.self, from: data)
            guard journal.version == 1, Set(journal.attempts.map(\.sendID)).count == journal.attempts.count else {
                throw SessionError(message: "发送台账版本或标识无效")
            }
            let originalCount = journal.attempts.count
            journal.attempts.removeAll { $0.kind == .room }
            var restored = journal.attempts.count != originalCount
            for index in journal.attempts.indices where [.prepared, .inFlight].contains(journal.attempts[index].status) {
                journal.attempts[index].status = .unknown
                journal.attempts[index].error = "进程中断，发送结果待核对"
                restored = true
            }
            if restored { try save(journal) }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return
        } catch {
            unavailable = true
        }
    }

    nonisolated static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func pending(account: String, kind: Kind, text: String) -> Entry? {
        let digest = Self.digest(text)
        return journal.attempts.last {
            $0.accountID == account && $0.kind == kind && $0.status == .unknown && $0.digest == digest
        }
    }

    func hasHarkIsolationProof(account: String, mainDigest: String) -> Bool {
        !unavailable && journal.attempts.contains {
            $0.accountID == account && $0.kind == .harkVerified && $0.status == .confirmed && $0.harkMainDigest == mainDigest
        }
    }

    func begin(account: String, kind: Kind, text: String, conversation: String, harkMainDigest: String? = nil) throws -> Entry {
        guard pending(account: account, kind: kind, text: text) == nil,
              !journal.attempts.contains(where: { $0.accountID == account && [.prepared, .inFlight].contains($0.status) }) else {
            throw SessionError(message: "该账号已有待核对的发送")
        }
        let entry = Entry(sendID: UUID().uuidString.lowercased(), accountID: account,
            conversationID: conversation, digest: Self.digest(text), startedAt: UInt64(Date.now.timeIntervalSince1970 * 1_000),
            status: .prepared, error: nil, kind: kind, missionID: nil, harkMainDigest: harkMainDigest)
        var next = journal
        next.attempts.append(entry)
        try save(next)
        return entry
    }

    func transition(_ sendID: String, to status: Status, conversation: String? = nil, failure: Failure? = nil) throws {
        var next = journal
        guard let index = next.attempts.lastIndex(where: { $0.sendID == sendID }) else {
            throw SessionError(message: "发送台账缺少当前记录")
        }
        let old = next.attempts[index].status
        let valid = switch (old, status) {
        case (.prepared, .inFlight), (.prepared, .failed), (.inFlight, .failed),
             (.inFlight, .unknown), (.inFlight, .confirmed), (.unknown, .confirmed): true
        default: false
        }
        guard valid else { throw SessionError(message: "发送台账状态无效") }
        next.attempts[index].status = status
        if let conversation { next.attempts[index].conversationID = conversation }
        next.attempts[index].error = switch status {
        case .unknown: "发送结果待核对，禁止自动重发"
        case .failed: (failure ?? .sessionPreparation).rawValue
        default: nil
        }
        try save(next)
    }

    private func save(_ next: Journal) throws {
        guard !unavailable else { throw SessionError(message: "发送台账不可写，已阻止新发送") }
        let skip = max(0, next.attempts.count - 500)
        let compact = Journal(version: next.version, attempts: next.attempts.enumerated().compactMap {
            $0.offset >= skip || [.prepared, .inFlight, .unknown].contains($0.element.status) ? $0.element : nil
        })
        let parent = file.deletingLastPathComponent()
        let temporary = parent.appending(path: ".send-ledger-\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: temporary) }
        do {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            try JSONEncoder().encode(compact).write(to: temporary,
                options: [.withoutOverwriting, .completeFileProtectionUntilFirstUserAuthentication])
            let handle = try FileHandle(forWritingTo: temporary)
            defer { try? handle.close() }
            try handle.synchronize()
            guard Darwin.rename(temporary.path, file.path) == 0 else {
                throw SessionError(message: "无法提交发送台账")
            }
            let directory = Darwin.open(parent.path, O_RDONLY)
            if directory >= 0 {
                _ = fsync(directory)
                _ = Darwin.close(directory)
            }
            journal = compact
        } catch {
            unavailable = true
            throw SessionError(message: "发送台账无法保存，已阻止新发送")
        }
    }
}
