import Foundation

struct SessionError: Error {
    let message: String
}

@main
struct MuseApprovalScopeReplay {
    static func main() throws {
        let row: [String: Any] = ["approval_id": "fixture", "status": "pending", "session_scope_id": "scope",
            "request_expires_at_ms": 200, "tool_id": "browse", "target": ["host": "Docs.Example"],
            "decision_options": [["kind": "allow_always", "label": ["scope": "destination_domain"]]]]
        let decision = try JSONDecoder().decode(MuseApprovals.Decision.self, from: Data("""
        {"approvalId":"fixture","sessionScopeId":"scope","expiresAtMs":200,"decision":"allow_always",
         "permanentConfirmed":true,"scope":"destination_domain","binding":{"tool":"browse","target":"docs.example"}}
        """.utf8))
        try decision.validate()
        precondition(decision.stillMatches(row, now: 100))
        let consistent = row.merging(["scope": ["session_scope_id": "scope"]]) { _, new in new }
        precondition(decision.stillMatches(consistent, now: 100))
        for conflicting: [String: Any] in [["destination_domain": "other.example"], ["tool_id": "delete_account"],
                                             ["target": ["host": "docs.example/path"]], ["target": NSNull()],
                                             ["scope": ["session_scope_id": "foreign"]], ["session_scope_id": 12]] {
            precondition(!decision.stillMatches(row.merging(conflicting) { _, new in new }, now: 100))
        }
        let foreign = row.merging(["scope": ["session_scope_id": "foreign"]]) { _, new in new }
        precondition(MuseApprovals.pending(["pending": [foreign]])?.first?.choices.isEmpty == true)
        precondition(!decision.stillMatches(["session_scope_id": "foreign", "result": ["approval": row]], now: 100))
        precondition(!decision.stillMatches(["approval_id": "other", "result": ["approval": row]], now: 100))
        let receipt = ["approval_id": "fixture", "decision": "allow_always", "status": "approved"]
        precondition(decision.acknowledges(["result": receipt]))
        precondition(decision.acknowledges(["status": "success", "result": receipt]))
        for status in ["denied", "pending", "expired", "cancelled"] {
            precondition(!decision.acknowledges(["status": status, "result": ["approval": receipt]]))
        }
        precondition(!decision.acknowledges(["scope": ["session_scope_id": "foreign"], "result": receipt]))
        precondition(!decision.acknowledges(["approval_id": "other", "result": receipt]))
        precondition(!decision.acknowledges(["result": ["decision": "deny", "approval": receipt]]))
        precondition(!decision.acknowledges(["result": ["decision": NSNull(), "approval": receipt]]))
        precondition(decision.acknowledges(["approval_id": "fixture", "decision": "allow_always", "result": receipt]))
        let once = try JSONDecoder().decode(MuseApprovals.Decision.self, from: Data("""
        {"approvalId":"fixture","sessionScopeId":"scope","expiresAtMs":200,"decision":"allow_once","permanentConfirmed":false}
        """.utf8))
        try once.validate()
        let noTask = try once.budgetScope(in: row)
        precondition(noTask == nil)
        let withTask = row.merging(["run_id": "run-fixture", "tool_name": "Browse documents"]) { _, new in new }
        let budget = try once.budgetScope(in: ["result": ["approval": withTask]])
        precondition(budget == .init(run: "run-fixture", tool: "browse"))
        for ambiguous: [String: Any] in [["run_id": "run-a", "task_id": "run-b", "tool_id": "browse"],
                                             ["run_id": "run-a"], ["run_id": 123, "tool_id": "browse"]] {
            do {
                _ = try once.budgetScope(in: ambiguous)
                preconditionFailure("An ambiguous task budget must fail closed")
            } catch is SessionError {}
        }
        let onceReceipt = ["approval_id": "fixture", "decision": "allow_once", "status": "approved"]
        precondition(once.acknowledges(["result": onceReceipt]))
        precondition(!once.acknowledges(["decision": "deny", "result": onceReceipt]))
        precondition(!once.acknowledges(["result": ["status": "denied", "approval": onceReceipt]]))
        let echoed: [String: Any] = ["tool_id": "browse", "target": ["host": "DOCS.Example"],
                                    "allow_always_scope": "destination_domain", "approval": receipt]
        precondition(decision.acknowledges(["result": echoed]))
        for contradiction: [String: Any] in [["tool_id": "other"], ["target": ["host": "other.example"]],
                                                ["always_scope": "entity"], ["destination_domain": 3]] {
            precondition(!decision.acknowledges(["result": echoed.merging(contradiction) { _, new in new }]))
        }
    }
}
