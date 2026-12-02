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
        for conflicting: [String: Any] in [["destination_domain": "other.example"], ["tool_id": "delete_account"],
                                             ["target": ["host": "docs.example/path"]], ["target": NSNull()]] {
            precondition(!decision.stillMatches(row.merging(conflicting) { _, new in new }, now: 100))
        }
    }
}
