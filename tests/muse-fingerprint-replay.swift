import Foundation

@main
struct MuseFingerprintReplay {
    static func main() throws {
        let complete: [String: Any] = ["type": "event", "event": "message.assistant", "message_id": "reply",
            "session_id": "fixture", "status": "completed", "reply_to_message_id": "ack",
            "payload": ["content": [["type": "text", "text": "full "], ["type": "text", "text": "reply"]]]]
        func text(_ rows: [[String: Any]]) throws -> String? {
            let lines = try rows.map { try JSONSerialization.data(withJSONObject: $0) }
            return MuseFingerprintReplyEvidence.text(from: lines, conversation: "fixture", requestID: "ack")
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
            [changing(["payload": ["text": "full reply", "chat_context": ["thread_id": "other"]]])],
            [changing(["payload": ["text": "full reply", "status": "running"]])],
            [changing(["event": "delta.message_done", "payload": ["delta": "tail only"]])],
            [complete, changing(["message_id": "different-reply"])],
            [complete, changing(["payload": ["text": "different terminal body"]])],
        ] {
            let rejected = try text(invalid)
            precondition(rejected == nil, "Ambiguous or incomplete Muse text is ineligible for fingerprint scoring")
        }

        let start = changing(["event": "delta.message_start", "payload": [:]])
        let firstChunk: [String: Any] = ["type": "event", "event": "delta.text_append", "message_id": "reply",
            "payload": ["stream_seq": 1, "text": "full "]]
        let secondChunk = firstChunk.merging(["payload": ["stream_seq": 2, "delta": "reply"]]) { _, new in new }
        let done: [String: Any] = ["type": "event", "event": "delta.message_done", "message_id": "reply"]
        let preview: [String: Any] = ["type": "event", "event": "message.assistant", "message_id": "reply",
            "payload": ["display_text_ready": false]]
        let streamed = try text([start, firstChunk, firstChunk, preview, secondChunk, done])
        precondition(streamed == "full reply")
        let skippedChunk = secondChunk.merging(["payload": ["stream_seq": 3, "text": "reply"]]) { _, new in new }
        let otherSession = secondChunk.merging(["session_id": "other"]) { _, new in new }
        for invalid in [[firstChunk, secondChunk, done], [start, firstChunk, secondChunk],
                        [start, firstChunk, skippedChunk, done], [start, firstChunk, otherSession, done]] {
            let rejected = try text(invalid)
            precondition(rejected == nil, "The stream must be bounded, complete and owned by the acknowledged request")
        }

        let user: [String: Any] = ["event_name": "message.user", "seq": 1, "message_id": "ack"]
        let historical = changing(["event_name": "message.assistant", "seq": 2, "visibility": "public"])
        func history(_ reply: [String: Any], hasMore: Any = false) throws -> String? {
            let body: [String: Any] = ["result": ["session_id": "fixture", "has_more": hasMore,
                                                  "chat_events": [user, reply]]]
            let bytes = try JSONSerialization.data(withJSONObject: body)
            guard let envelope = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else { return nil }
            return MuseFingerprintReplyEvidence.historyText(envelope, conversation: "fixture", requestID: "ack")
        }
        let confirmedHistory = try history(historical)
        precondition(confirmedHistory == "full reply")
        let transcript = historical.merging(["payload": ["transcript": ["messages": [
            ["role": "user", "id": "ack", "content": "probe"],
            ["role": "assistant", "id": "reply", "content": "full reply"],
        ]]]]) { _, new in new }
        let recoveredTranscript = try history(transcript)
        precondition(recoveredTranscript == "full reply")
        let pagedHistory = try history(historical, hasMore: true)
        let malformedPaging = try history(historical, hasMore: "false")
        precondition(pagedHistory == nil && malformedPaging == nil)
        for context in [
            ["thread_id": "other"],
            ["parent_message_id": "older-ack"],
            ["user_message_id": "older-ack"],
            ["message_id": "different-reply"],
        ] {
            let conflicting = historical.merging(["payload": ["text": "full reply", "chat_context": context]]) { _, new in new }
            let rejected = try history(conflicting)
            precondition(rejected == nil, "Conflicting history ownership is ineligible for fingerprint scoring")
        }
    }
}
