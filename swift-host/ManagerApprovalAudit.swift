import CryptoKit
import Foundation

struct ManagerApprovalAudit: Codable {
    struct Entry: Codable {
        let decisionDigest: String
        let reservedAt: Int64
        var confirmedAt: Int64?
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

    static func record(document: inout [String: Any], key: SymmetricKey, attempt: String,
                       decision: MuseApprovals.Decision, confirm: Bool) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var audit: Self
        if let stored = document[field] {
            guard let data = try? JSONSerialization.data(withJSONObject: stored, options: [.fragmentsAllowed]),
                  let previous = try? JSONDecoder().decode(Self.self, from: data), previous.version == 1,
                  let payload = try? previous.payload(using: encoder),
                  HMAC<SHA256>.isValidAuthenticationCode(previous.tag, authenticating: payload, using: key) else { throw invalid }
            audit = previous
        } else {
            audit = .init(version: 1, entries: [:], tag: Data())
        }
        let intent: [Any] = ["approval-intent-v1", decision.approvalId, decision.sessionScopeId, decision.expiresAtMs,
                             decision.decision, decision.scope as Any? ?? NSNull()]
        let digest = Data(HMAC<SHA256>.authenticationCode(for: try JSONSerialization.data(withJSONObject: intent),
                                                        using: key)).base64EncodedString()
        let now = Int64(Date.now.timeIntervalSince1970 * 1_000)
        if confirm {
            guard var entry = audit.entries[attempt], entry.confirmedAt == nil, entry.decisionDigest == digest else { throw invalid }
            entry.confirmedAt = now
            audit.entries[attempt] = entry
        } else {
            guard audit.entries[attempt] == nil else { throw invalid }
            audit.entries[attempt] = Entry(decisionDigest: digest, reservedAt: now, confirmedAt: nil)
        }
        audit.tag = Data(HMAC<SHA256>.authenticationCode(for: try audit.payload(using: encoder), using: key))
        document[field] = try JSONSerialization.jsonObject(with: encoder.encode(audit))
    }

    private func payload(using encoder: JSONEncoder) throws -> Data {
        try encoder.encode(Payload(version: version, entries: entries))
    }

    private static var invalid: SessionError {
        SessionError(message: "审批审计记录无法验证，请在服务页面核对")
    }
}
