import CryptoKit
import Foundation

struct ManagerApprovalAudit: Codable {
    struct Entry: Codable {
        let decisionDigest: String
        let reservedAt: Int64
        var confirmedAt: Int64?
        let accountTag: String?
        let runTag: String?
        let toolTag: String?
    }

    struct PendingReview: Identifiable {
        let id: String
        let reservedAt: Int64
    }

    private struct Payload: Codable {
        let version: Int
        let entries: [String: Entry]
    }

    private let version: Int
    private var entries: [String: Entry]
    private var tag: Data

    private static let field = "approvalAuditV1"
    private static let keychainSlot = "approval-audit-v1"
    private static let runLimit = 20
    private static let toolLimit = 5

    static func key(for document: [String: Any]) throws -> SymmetricKey {
        if let encoded = try ManagerKeychain.get(keychainSlot) {
            guard let bytes = Data(base64Encoded: encoded), bytes.count == 32 else { throw invalid }
            return SymmetricKey(data: bytes)
        }
        guard document[field] == nil else { throw invalid }
        let key = SymmetricKey(size: .bits256)
        try ManagerKeychain.set(keychainSlot, key.withUnsafeBytes { Data($0).base64EncodedString() })
        return key
    }

    static func record(document: inout [String: Any], key: SymmetricKey, account: UUID, attempt: String,
                       decision: MuseApprovals.Decision, confirm: Bool,
                       budget: MuseApprovals.BudgetScope?) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var audit = try load(document: document, key: key, encoder: encoder) ?? .init(version: 1, entries: [:], tag: Data())
        var intent: [Any] = ["approval-intent-v1", decision.approvalId, decision.sessionScopeId, decision.expiresAtMs,
                             decision.decision, decision.scope as Any? ?? NSNull()]
        if let binding = decision.binding {
            intent[0] = "approval-intent-v2"
            intent.append(contentsOf: [binding.tool, binding.target])
        }
        let digest = Data(HMAC<SHA256>.authenticationCode(for: try JSONSerialization.data(withJSONObject: intent),
                                                        using: key)).base64EncodedString()
        let budgetTags = try budget.map { scope in
            let run = try digestFields(["approval-budget-run-v1", account.uuidString, decision.sessionScopeId, scope.run], key: key)
            let tool = try digestFields(["approval-budget-tool-v1", run, scope.tool], key: key)
            return (run: run, tool: tool)
        }
        let runTag = budgetTags?.run
        let toolTag = budgetTags?.tool
        let now = Int64(Date.now.timeIntervalSince1970 * 1_000)
        if confirm {
            guard var entry = audit.entries[attempt], entry.confirmedAt == nil, entry.decisionDigest == digest,
                  entry.runTag == runTag, entry.toolTag == toolTag else { throw invalid }
            entry.confirmedAt = now
            audit.entries[attempt] = entry
        } else {
            guard audit.entries[attempt] == nil else { throw invalid }
            if let runTag, let toolTag {
                let reserved = audit.entries.values.filter { $0.runTag == runTag }
                guard reserved.count < runLimit, reserved.filter({ $0.toolTag == toolTag }).count < toolLimit else {
                    throw SessionError(message: "任务或工具审批次数已达上限，尚未提交审批")
                }
            }
            audit.entries[attempt] = Entry(decisionDigest: digest, reservedAt: now, confirmedAt: nil,
                                           accountTag: accountTag(account, key: key), runTag: runTag, toolTag: toolTag)
        }
        audit.tag = Data(HMAC<SHA256>.authenticationCode(for: try audit.payload(using: encoder), using: key))
        document[field] = try JSONSerialization.jsonObject(with: encoder.encode(audit))
    }

    static func verifyDisplay(document: [String: Any], key: SymmetricKey? = nil) throws {
        _ = try verifiedAudit(document: document, key: key)
    }

    static func pendingReviews(document: [String: Any], account: UUID,
                               key: SymmetricKey? = nil) throws -> [PendingReview] {
        guard let (audit, verificationKey) = try verifiedAudit(document: document, key: key) else { return [] }
        let tag = accountTag(account, key: verificationKey)
        return audit.entries.compactMap { id, entry in
            guard entry.confirmedAt == nil, entry.accountTag == tag else { return nil }
            return PendingReview(id: id, reservedAt: entry.reservedAt)
        }.sorted { ($0.reservedAt, $0.id) > ($1.reservedAt, $1.id) }
    }

    private static func verifiedAudit(document: [String: Any], key: SymmetricKey?) throws -> (Self, SymmetricKey)? {
        guard document[field] != nil else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let verificationKey = try (key ?? Self.key(for: document))
        return try load(document: document, key: verificationKey, encoder: encoder).map { ($0, verificationKey) }
    }

    private static func accountTag(_ account: UUID, key: SymmetricKey) -> String {
        let input = Data("approval-review-account-v1:\(account.uuidString)".utf8)
        return Data(HMAC<SHA256>.authenticationCode(for: input, using: key)).base64EncodedString()
    }

    private static func digestFields(_ fields: [String], key: SymmetricKey) throws -> String {
        let data = try JSONEncoder().encode(fields)
        return Data(HMAC<SHA256>.authenticationCode(for: data, using: key)).base64EncodedString()
    }

    private static func load(document: [String: Any], key: SymmetricKey, encoder: JSONEncoder) throws -> Self? {
        guard let stored = document[field] else { return nil }
        let attempts = document["approvalAttempts"] as? [String: Bool] ?? [:]
        guard let data = try? JSONSerialization.data(withJSONObject: stored, options: [.fragmentsAllowed]),
              let audit = try? JSONDecoder().decode(Self.self, from: data), audit.version == 1,
              let payload = try? audit.payload(using: encoder),
              HMAC<SHA256>.isValidAuthenticationCode(audit.tag, authenticating: payload, using: key),
              audit.entries.allSatisfy({ attempts[$0.key] == ($0.value.confirmedAt != nil) }) else { throw invalid }
        return audit
    }

    private func payload(using encoder: JSONEncoder) throws -> Data {
        try encoder.encode(Payload(version: version, entries: entries))
    }

    private static var invalid: SessionError {
        SessionError(message: "审批审计记录无法验证，请在服务页面核对")
    }
}
