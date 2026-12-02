import Foundation

enum MuseFingerprintLiveReply {
    private static func terminalEvent(_ line: Data) -> [String: Any]? {
        guard let row = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              row["type"] as? String == "event",
              let event = row["event"] as? String ?? row["event_name"] as? String,
              ["message.assistant", "delta.message_done"].contains(event) else { return nil }
        return row
    }

    static func isTerminal(_ line: Data) -> Bool { terminalEvent(line) != nil }

    static func text(from lines: [Data], conversation: String, requestID: String) -> String? {
        var reply: (id: String, text: String)?
        for line in lines {
            guard let row = terminalEvent(line) else { continue }
            let payload = row["payload"] as? [String: Any] ?? [:]
            let parents = [row["reply_to_message_id"], payload["reply_to_message_id"],
                           row["parent_message_id"], payload["parent_message_id"]].compactMap { $0 }
            guard parents.contains(where: { ($0 as? String) == requestID }) else { continue }
            let scopes = [row["session_id"], payload["session_id"]].compactMap { $0 }
            let identifiers = [row["message_id"], payload["message_id"]].compactMap { $0 }
            let statuses = [row["status"], payload["status"]].compactMap { $0 }
            let terminal = ["complete", "completed", "done", "finished", "ok", "success", "succeeded"]
            guard parents.allSatisfy({ ($0 as? String) == requestID }),
                  !scopes.isEmpty, scopes.allSatisfy({ ($0 as? String) == conversation }),
                  let id = identifiers.first as? String, !id.isEmpty, id != requestID, id.utf8.count <= 256,
                  identifiers.allSatisfy({ ($0 as? String) == id }),
                  !statuses.isEmpty, statuses.allSatisfy({ terminal.contains($0 as? String ?? "") }),
                  row["display_text_ready"] as? Bool != false, payload["display_text_ready"] as? Bool != false,
                  row["visibility"].map({ ($0 as? String) == "public" }) ?? true,
                  payload["visibility"].map({ ($0 as? String) == "public" }) ?? true,
                  let text = completeText(payload), !text.isEmpty, text.utf8.count <= 64 * 1024 else { return nil }
            if let reply, reply.id != id || reply.text != text { return nil }
            reply = (id, text)
        }
        return reply?.text
    }

    static func completeText(_ fields: [String: Any]) -> String? {
        let inline = fields["text"] as? String
        if fields["text"] != nil, inline == nil { return nil }
        guard let content = fields["content"] else { return inline }
        let complete: String
        if let text = content as? String {
            complete = text
        } else {
            guard let parts = content as? [[String: Any]], !parts.isEmpty else { return nil }
            let text = parts.compactMap { part in
                part["type"] as? String == "text" ? part["text"] as? String : nil
            }
            guard text.count == parts.count else { return nil }
            complete = text.joined()
        }
        guard inline == nil || inline == complete else { return nil }
        return complete
    }
}

struct MuseWatchTracker {
    private struct Sequence: Hashable {
        let name: String
        let value: Int64
    }
    private var events = Set<Sequence>()
    private var started = Set<String>()
    private var finished = Set<String>()
    private(set) var completed = Set<String>()
    private(set) var activity: String?

    mutating func observe(_ line: Data) {
        guard var row = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              row["type"] as? String == "event",
              let name = row["event"] as? String ?? row["event_name"] as? String else { return }
        if let sequence = row["seq"] as? Int64, sequence > 0,
           !events.insert(Sequence(name: name, value: sequence)).inserted { return }
        if let payload = row["payload"] as? [String: Any] { row.merge(payload) { _, new in new } }
        let id = [row["message_id"], row["id"]].compactMap { value -> String? in
            let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return !text.isEmpty && text.utf8.count <= 256 ? text : nil
        }.first
        switch name {
        case "delta.message_start", "delta.text_append", "delta.placeholder":
            if let id { started.insert(id) }
        case "delta.message_done", "message.assistant":
            guard let id, finished.insert(id).inserted, started.contains(id) else { return }
            let status = (row["status"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            if status.isEmpty || ["complete", "completed", "done", "success", "succeeded"].contains(status) {
                completed.insert(id)
            }
        case "agent.status":
            let code = (row["activity_code"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            switch code {
            case "needs_approval": activity = "approval"
            case "responding", "composing", "making_something", "working", "waiting_for_subagents", "compacting":
                activity = "working"
            case "online", "idle": activity = "idle"
            default: activity = nil
            }
        default: break
        }
    }
}
