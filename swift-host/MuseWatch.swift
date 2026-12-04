import Foundation
import CoreFoundation

enum MuseFingerprintReplyEvidence {
    private static func claims(_ keys: [String], in row: [String: Any], payload: [String: Any]) -> [Any] {
        let contexts = [row, payload] + [row, payload].compactMap { $0["chat_context"] as? [String: Any] }
        return contexts.flatMap { context in keys.compactMap { context[$0] } }
    }

    private static func sessionClaims(_ row: [String: Any], _ payload: [String: Any]) -> [Any] {
        claims(["session_id", "thread_id"], in: row, payload: payload)
    }

    private static func parentClaims(_ row: [String: Any], _ payload: [String: Any]) -> [Any] {
        claims(["reply_to_message_id", "parent_message_id", "user_message_id"], in: row, payload: payload)
    }
    private static func replyEvent(_ line: Data) -> (String, [String: Any])? {
        guard let row = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              row["type"] as? String == "event",
              let event = row["event"] as? String ?? row["event_name"] as? String,
              ["message.user", "delta.message_start", "delta.text_append", "message.assistant", "delta.message_done"].contains(event) else { return nil }
        return (event, row)
    }

    static func isReplyEvent(_ line: Data) -> Bool { replyEvent(line) != nil }

    static func text(from lines: [Data], conversation: String, requestID: String) -> String? {
        var reply: (id: String, text: String)?
        var started: String?
        var sawRequest = false
        var chunks = ""
        var chunkBytes = 0
        var streamSequence: UInt64?
        var previousChunk: String?
        for line in lines {
            guard let (event, row) = replyEvent(line) else { continue }
            let payload = row["payload"] as? [String: Any] ?? [:]
            let parents = parentClaims(row, payload)
            let scopes = sessionClaims(row, payload)
            let identifiers = claims(["message_id", "assistant_message_id"], in: row, payload: payload)
            if event == "message.user" {
                guard identifiers.contains(where: { ($0 as? String) == requestID }) else {
                    if sawRequest || started != nil || reply != nil { return nil }
                    continue
                }
                guard identifiers.allSatisfy({ ($0 as? String) == requestID }),
                      scopes.allSatisfy({ ($0 as? String) == conversation }) else { return nil }
                sawRequest = true
                continue
            }
            let explicitParent = parents.contains(where: { ($0 as? String) == requestID })
            let bound = identifiers.contains { value in started.map { (value as? String) == $0 } ?? false }
            guard explicitParent || bound || (sawRequest && event == "delta.message_start") else { continue }
            if event == "delta.text_append", !bound { continue }
            guard parents.allSatisfy({ ($0 as? String) == requestID }),
                  scopes.allSatisfy({ ($0 as? String) == conversation }),
                  let id = identifiers.first as? String, !id.isEmpty, id != requestID, id.utf8.count <= 256,
                  identifiers.allSatisfy({ ($0 as? String) == id }),
                  started == nil || started == id,
                  row["visibility"].map({ ($0 as? String) == "public" }) ?? true,
                  payload["visibility"].map({ ($0 as? String) == "public" }) ?? true else { return nil }
            if event == "delta.message_start" {
                guard reply == nil else { return nil }
                started = id
                continue
            }
            if event == "delta.text_append" {
                guard reply == nil,
                      let chunk = payload["text"] as? String ?? payload["delta"] as? String else { return nil }
                if let raw = payload["stream_seq"] ?? row["stream_seq"] {
                    guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                          let seq = UInt64(number.stringValue), seq > 0 else { return nil }
                    if let streamSequence {
                        if seq == streamSequence, previousChunk == chunk { continue }
                        guard seq > streamSequence, seq - streamSequence == 1 else { return nil }
                    } else if chunkBytes != 0 { return nil }
                    streamSequence = seq
                    previousChunk = chunk
                } else if streamSequence != nil { return nil }
                chunkBytes += chunk.utf8.count
                guard chunkBytes <= 64 * 1024 else { return nil }
                chunks += chunk
                continue
            }
            let statuses = [row["status"], payload["status"]].compactMap { $0 }
            let terminal = ["complete", "completed", "done", "finished", "ok", "success", "succeeded"]
            if row["display_text_ready"] as? Bool == false || payload["display_text_ready"] as? Bool == false {
                guard bound, event == "message.assistant", reply == nil else { return nil }
                continue
            }
            guard bound || !scopes.isEmpty,
                  !statuses.isEmpty || (bound && event == "delta.message_done"),
                  statuses.allSatisfy({ terminal.contains($0 as? String ?? "") }) else { return nil }
            let text: String
            if payload["text"] != nil || payload["content"] != nil || payload["transcript"] != nil {
                guard let complete = finalText(payload, id: id, conversation: conversation, requestID: requestID),
                      chunks.isEmpty || complete.hasPrefix(chunks) else { return nil }
                text = complete
            } else if bound && event == "delta.message_done" && payload["delta"] == nil {
                text = chunks
            } else { return nil }
            guard !text.isEmpty, text.utf8.count <= 64 * 1024 else { return nil }
            if let reply, reply.id != id || reply.text != text { return nil }
            reply = (id, text)
        }
        return reply?.text
    }

    static func historyText(_ object: [String: Any], conversation: String, requestID: String) -> String? {
        let body = object["result"] as? [String: Any] ?? object
        let scopes = sessionClaims(object, body)
        guard [object, body].allSatisfy({ envelope in
            guard let flag = envelope["has_more"] else { return true }
            guard let number = flag as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return false }
            return !number.boolValue
        }), scopes.allSatisfy({ ($0 as? String) == conversation }),
            let rows = body["chat_events"] as? [[String: Any]] else { return nil }
        func sequence(_ row: [String: Any]) -> UInt64? {
            guard let number = row["seq"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  let value = UInt64(number.stringValue), value > 0 else { return nil }
            return value
        }
        var requestSequence: UInt64?
        var completion: (id: String, text: String)?
        for row in rows.sorted(by: { (sequence($0) ?? 0) < (sequence($1) ?? 0) }) {
            guard let event = row["event_name"] as? String,
                  ["message.user", "message.assistant"].contains(event) else { continue }
            let fields = row["payload"] as? [String: Any] ?? [:]
            let rowScopes = scopes + sessionClaims(row, fields)
            guard !rowScopes.isEmpty, rowScopes.allSatisfy({ ($0 as? String) == conversation }),
                  let sequence = sequence(row) else { return nil }
            if event == "message.assistant", row["visibility"] as? String != "public" { continue }
            let ids = claims(["message_id"], in: row, payload: fields)
            guard let id = ids.first as? String, !id.isEmpty, id.utf8.count <= 256,
                  ids.allSatisfy({ ($0 as? String) == id }) else { return nil }
            if event == "message.user" {
                guard id == requestID, requestSequence == nil || requestSequence == sequence else { return nil }
                requestSequence = sequence
                continue
            }
            let terminal = ["complete", "completed", "done", "finished"]
            let statuses = [row["status"], fields["status"]].compactMap { $0 }
            guard let requestSequence, sequence > requestSequence, !statuses.isEmpty,
                  statuses.allSatisfy({ terminal.contains($0 as? String ?? "") }),
                  parentClaims(row, fields).allSatisfy({ ($0 as? String) == requestID }),
                  fields["visibility"].map({ ($0 as? String) == "public" }) ?? true,
                  row["display_text_ready"] as? Bool != false, fields["display_text_ready"] as? Bool != false,
                  id != requestID,
                  let text = finalText(fields, id: id, conversation: conversation, requestID: requestID), !text.isEmpty,
                  text.utf8.count <= 64 * 1024 else { return nil }
            if let completion, completion.id != id || completion.text != text { return nil }
            completion = (id, text)
        }
        return completion?.text
    }

    private static func finalText(_ fields: [String: Any], id: String, conversation: String, requestID: String) -> String? {
        guard let transcript = fields["transcript"] else { return completeText(fields) }
        guard let envelope = transcript as? [String: Any], let rows = envelope["messages"] as? [[String: Any]] else { return nil }
        let assistants = rows.filter { ($0["role"] as? String) == "assistant" }
        guard assistants.count == 1, let assistant = assistants.first else { return nil }
        let ids = claims(["message_id", "id"], in: assistant, payload: [:])
        guard !ids.isEmpty, ids.allSatisfy({ ($0 as? String) == id }),
              sessionClaims(assistant, [:]).allSatisfy({ ($0 as? String) == conversation }),
              parentClaims(assistant, [:]).allSatisfy({ ($0 as? String) == requestID }),
              assistant["visibility"].map({ ($0 as? String) == "public" }) ?? true,
              assistant["display_text_ready"] as? Bool != false,
              let text = completeText(assistant) else { return nil }
        if fields["text"] != nil || fields["content"] != nil {
            guard completeText(fields) == text else { return nil }
        }
        return text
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
