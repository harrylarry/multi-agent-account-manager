import CoreFoundation
import Foundation

enum MuseApprovals {
    struct ScopeBinding: Codable, Equatable {
        let tool: String
        let target: String

        init(tool: String, target: String) {
            self.tool = tool
            self.target = target
        }

        init?(_ row: [String: Any], scope: String) {
            guard let tool = Self.bound([row["tool_id"] ?? row["tool_name"]], pattern: #"^[A-Za-z0-9_.:@-]{1,128}$"#) else { return nil }
            let fields = Self.targets(in: row, scope: scope)
            let destination: String?
            switch scope {
            case "entity":
                destination = Self.bound(fields,
                                         pattern: #"^[A-Za-z0-9_.:@-]{1,128}$"#)
            case "destination_domain":
                destination = Self.bound(fields,
                                         pattern: #"^(?=.{1,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$"#,
                                         lowercase: true)
            default: return nil
            }
            guard let destination else { return nil }
            self.tool = tool
            self.target = destination
        }

        func matchesReceiptEcho(_ row: [String: Any], scope: String) -> Bool {
            let tools = [row["tool_id"] ?? row["tool_name"]].compactMap { $0 }
            let scopes = [row["allow_always_scope"], row["always_scope"]].compactMap { $0 }
            return tools.allSatisfy { ($0 as? String) == tool } && scopes.allSatisfy { ($0 as? String) == scope } &&
                Self.targets(in: row, scope: scope).compactMap { $0 }.allSatisfy { value in
                    guard let text = value as? String else { return false }
                    return (scope == "destination_domain" ? text.lowercased() : text) == target
                }
        }

        private static func targets(in row: [String: Any], scope: String) -> [Any?] {
            let target = row["target"] as? [String: Any] ?? [:]
            let envelope = row["scope"] as? [String: Any] ?? [:]
            if scope == "entity" { return [target["entity_id"], target["entity"], envelope["entity_id"], row["entity_id"]] }
            return [target["host"], envelope["destination_domain"], row["destination_domain"]]
        }

        private static func bound(_ fields: [Any?], pattern: String, lowercase: Bool = false) -> String? {
            let evidence = fields.compactMap { $0 }
            let values = evidence.compactMap { ($0 as? String).map { lowercase ? $0.lowercased() : $0 } }
            guard let first = values.first, values.count == evidence.count, values.allSatisfy({ $0 == first }),
                  first.range(of: pattern, options: .regularExpression) == (first.startIndex..<first.endIndex) else { return nil }
            return first
        }
    }

    struct Choice: Codable {
        let decision: String
        let scope: String?
        let binding: ScopeBinding?
    }

    struct Item: Codable {
        private static let hardDenyPattern = #"delete (?:my |user )?account|account (?:delete|deletion)|log\s*out|sign\s*out|payment|pay (?:invoice|bill)|purchase|change (?:my )?password|reset (?:my )?password|password (?:change|reset)|删除(?:账号|账户)|退出登录|登出|付款|支付|购买|修改密码|重置密码"#

        let id: String
        let kind: String
        let displayName: String
        let requestedAtMs: Int64
        let expiresAtMs: Int64
        let status: String
        let sessionScopeId: String
        let choices: [Choice]

        init(_ row: [String: Any]) {
            func text(_ row: [String: Any], _ key: String) -> String {
                (row[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            }
            func milliseconds(_ key: String) -> Int64 {
                guard let value = row[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return 0 }
                return Int64(value.stringValue) ?? 0
            }
            id = text(row, "approval_id")
            let category = text(row, "approval_type")
            kind = category.isEmpty ? text(row, "action_label") : category
            displayName = text(row["display"] as? [String: Any] ?? row, "display_name")
            requestedAtMs = milliseconds("requested_at_ms")
            let expiry = milliseconds("request_expires_at_ms")
            expiresAtMs = expiry > 0 ? expiry : milliseconds("expires_at_ms")
            let state = text(row, "status")
            status = state.isEmpty ? "pending" : state
            let scopes = MuseApprovals.sessionScopes(row)
            let scope = scopes.first as? String ?? ""
            let scopeValid = !scope.isEmpty && scopes.allSatisfy { ($0 as? String) == scope }
            sessionScopeId = scopeValid ? scope : ""
            let display = row["display"] as? [String: Any] ?? [:]
            let labels = [row["approval_type"], row["tool_id"], row["tool_name"], row["action_label"],
                          display["action_label"], display["display_name"], row["display_name"]]
                .compactMap { $0 as? String }
            let normalized = labels.joined(separator: " ").lowercased()
                .replacingOccurrences(of: #"[_-]+"#, with: " ", options: .regularExpression)
            let blocked = normalized.range(of: Self.hardDenyPattern, options: .regularExpression) != nil
            let offered = (row["decision_options"] as? [Any] ?? []).compactMap { option -> Choice? in
                let fields = option as? [String: Any] ?? [:]
                switch option as? String ?? fields["kind"] as? String {
                case "allow_once" where !blocked: return Choice(decision: "allow_once", scope: nil, binding: nil)
                case "deny": return Choice(decision: "deny", scope: nil, binding: nil)
                case "allow_always" where !blocked:
                    guard let scope = (fields["label"] as? [String: Any])?["scope"] as? String,
                          let binding = ScopeBinding(row, scope: scope) else { return nil }
                    return Choice(decision: "allow_always", scope: scope, binding: binding)
                default: return nil
                }
            }
            let hasUniqueBinding = offered.filter { $0.binding != nil }.count == 1
            choices = scopeValid ? offered.filter { $0.binding == nil || hasUniqueBinding } : []
        }
    }

    struct BudgetScope: Equatable, Sendable {
        let run: String
        let tool: String
    }

    struct Decision: Decodable {
        let approvalId: String
        let sessionScopeId: String
        let expiresAtMs: Int64
        let decision: String
        let scope: String?
        let binding: ScopeBinding?
        let permanentConfirmed: Bool

        func validate() throws {
            guard !approvalId.isEmpty, approvalId.utf8.count <= 128,
                  approvalId.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) ||
                      (48...57).contains($0) || $0 == 45 || $0 == 95 }),
                  !sessionScopeId.isEmpty, sessionScopeId.utf8.count <= 128,
                  ["allow_once", "deny", "allow_always"].contains(decision),
                  decision == "allow_always" ? (permanentConfirmed && binding != nil && ["destination_domain", "entity"].contains(scope ?? "")) : (scope == nil && binding == nil) else {
                throw SessionError(message: "审批选择或标识无效")
            }
        }

        func stillMatches(_ raw: [String: Any], now: Int64) -> Bool {
            guard matchesEnvelope(raw) else { return false }
            let row = MuseApprovals.detail(raw)
            let item = Item(row)
            return row["status"] as? String == "pending" && item.id == approvalId &&
                item.sessionScopeId == sessionScopeId && item.expiresAtMs == expiresAtMs && expiresAtMs > now &&
                item.choices.contains { $0.decision == decision && $0.scope == scope && $0.binding == binding }
        }

        func budgetScope(in raw: [String: Any]) throws -> BudgetScope? {
            guard decision != "deny" else { return nil }
            let row = MuseApprovals.detail(raw)
            let scope = row["scope"] as? [String: Any] ?? [:]
            let runs = [row["run_id"], row["task_id"], scope["run_id"], scope["task_id"]].compactMap { $0 }
                .filter { !($0 is NSNull) }
            guard !runs.isEmpty else { return nil }
            func identity(_ values: [Any]) -> String? {
                guard let value = values.first as? String,
                      value.range(of: #"^[A-Za-z0-9_.:@-]{1,128}$"#, options: .regularExpression) != nil,
                      values.allSatisfy({ ($0 as? String) == value }) else { return nil }
                return value
            }
            // A canonical tool ID takes precedence over a display name.
            let toolIdentity = [row["tool_id"], row["tool_name"]].compactMap { $0 }.first { !($0 is NSNull) }
            guard let run = identity(runs), let toolIdentity, let tool = identity([toolIdentity]) else {
                throw SessionError(message: "无法核对该任务的工具预算，尚未提交审批")
            }
            return BudgetScope(run: run, tool: tool)
        }

        var payload: [String: Any] {
            var row: [String: Any] = ["approval_id": approvalId, "decision": decision,
                "notification_channel": "ui", "reason": NSNull(), "expires_at_ms": NSNull(), "expected_message_revision": NSNull()]
            if let scope {
                row["allow_always_scope"] = scope
                row["always_scope"] = scope
            }
            return row
        }

        func acknowledges(_ raw: [String: Any]) -> Bool {
            guard matchesEnvelope(raw) else { return false }
            let rows = MuseApprovals.receiptRows(raw)
            guard rows.compactMap({ $0["decision"] }).allSatisfy({ ($0 as? String) == decision }) else { return false }
            let row = MuseApprovals.detail(raw)
            guard row["approval_id"] as? String == approvalId, row["decision"] as? String == decision else { return false }
            if let binding, let scope,
               !rows.allSatisfy({ binding.matchesReceiptEcho($0, scope: scope) }) { return false }
            let expectedStatus = decision == "deny" ? "denied" : "approved"
            let decisionStates = ["pending", "approved", "denied", "decided", "expired", "rejected", "cancelled", "canceled"]
            guard rows.compactMap({ $0["status"] as? String }).allSatisfy({
                !decisionStates.contains($0) || $0 == expectedStatus || $0 == "decided"
            }) else { return false }
            return [expectedStatus, "decided"].contains(row["status"] as? String ?? "")
        }

        private func matchesEnvelope(_ raw: [String: Any]) -> Bool {
            MuseApprovals.validEnvelope(raw) &&
                MuseApprovals.matchesEnvelopeScope(raw, session: sessionScopeId) &&
                MuseApprovals.receiptRows(raw).compactMap { $0["approval_id"] }.allSatisfy { ($0 as? String) == approvalId }
        }
    }

    static func pending(_ raw: [String: Any]) -> [Item]? {
        guard validEnvelope(raw) else { return nil }
        let root = raw["result"] as? [String: Any] ?? raw
        guard let items = (root["pending_approvals"] ?? root["pending"]) as? [[String: Any]] else { return nil }
        var seen = Set<String>()
        var result: [Item] = []
        for row in items {
            let item = Item(row)
            guard !item.id.isEmpty, seen.insert(item.id).inserted else { return nil }
            result.append(item)
        }
        return result
    }

    private static func detail(_ raw: [String: Any]) -> [String: Any] {
        let root = detailEnvelope(raw)
        return root["approval"] as? [String: Any] ?? root
    }

    private static func detailEnvelope(_ raw: [String: Any]) -> [String: Any] {
        (raw["approval"] ?? raw["result"]) as? [String: Any] ?? raw
    }

    private static func sessionScopes(_ row: [String: Any]) -> [Any] {
        [row["session_scope_id"], (row["scope"] as? [String: Any])?["session_scope_id"]].compactMap { $0 }
    }

    private static func matchesEnvelopeScope(_ raw: [String: Any], session: String) -> Bool {
        receiptRows(raw).flatMap(sessionScopes).allSatisfy { ($0 as? String) == session }
    }

    private static func receiptRows(_ raw: [String: Any]) -> [[String: Any]] {
        [raw, raw["result"] as? [String: Any], detailEnvelope(raw), detail(raw)].compactMap { $0 }
    }

    private static func validEnvelope(_ raw: [String: Any]) -> Bool {
        receiptRows(raw).allSatisfy { row in
            row["ok"] as? Bool != false && (row["error"] == nil || row["error"] is NSNull)
        }
    }
}
