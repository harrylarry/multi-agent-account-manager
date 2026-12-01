import Foundation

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
            guard let id, started.contains(id), finished.insert(id).inserted else { return }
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
