import Foundation

@main
struct MuseFingerprintReplay {
    static func main() throws {
        let complete: [String: Any] = ["type": "event", "event": "message.assistant", "message_id": "reply",
            "session_id": "fixture", "status": "completed", "reply_to_message_id": "ack",
            "payload": ["content": [["type": "text", "text": "full "], ["type": "text", "text": "reply"]]]]
        func text(_ rows: [[String: Any]]) throws -> String? {
            let lines = try rows.map { try JSONSerialization.data(withJSONObject: $0) }
            return MuseFingerprintLiveReply.text(from: lines, conversation: "fixture", requestID: "ack")
        }
        func changing(_ fields: [String: Any]) -> [String: Any] {
            complete.merging(fields) { _, new in new }
        }
        let duplicate = try text([complete, complete])
        precondition(duplicate == "full reply")
        let delta = changing(["event": "delta.text_append", "payload": ["text": "partial"]])
        let foreign = changing(["reply_to_message_id": "older-ack", "message_id": "older-reply"])
        let mixed = try text([foreign, delta, complete])
        precondition(mixed == "full reply")
        for invalid in [
            [delta],
            [foreign],
            [changing(["payload": ["text": "full reply", "session_id": "other"]])],
            [changing(["payload": ["text": "full reply", "parent_message_id": "older-ack"]])],
            [changing(["payload": ["text": "full reply", "status": "running"]])],
            [changing(["event": "delta.message_done", "payload": ["delta": "tail only"]])],
            [complete, changing(["message_id": "different-reply"])],
            [complete, changing(["payload": ["text": "different terminal body"]])],
        ] {
            let rejected = try text(invalid)
            precondition(rejected == nil, "Ambiguous or incomplete Muse text is ineligible for fingerprint scoring")
        }
    }
}
