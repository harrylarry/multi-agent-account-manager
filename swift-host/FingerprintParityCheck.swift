import Foundation

// macOS command-line check against the original lmfpd 0.2.0 scorer.
@main
struct FingerprintParityCheck {
    static func main() throws {
        let paths = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0) }
        guard paths.count == 2 else { throw SessionError(message: "Expected bank JSON and verified detector paths") }
        let detector = try FingerprintDetector(bank: Data(contentsOf: paths[0]), binary: Data(contentsOf: paths[1]))
        var replies: [(text: String, expected: Int)] = []
        for sample in 0..<3 {
            let count = 300 + sample
            let values = (0..<count).map { index -> String in
                if index.isMultiple(of: 2) { return String(20 + (index * 17 + sample * 7) % 83) }
                return String(220 + (index * 29 + sample * 11) % 135)
            }
            let text = values.joined(separator: ", ")
            let conversation = UUID().uuidString
            let request = "request-\(sample)"
            let reply = "reply-\(sample)"
            let recovered: String?
            if sample == 1 {
                recovered = MuseFingerprintReplyEvidence.historyText(["result": ["session_id": conversation, "has_more": false,
                    "chat_events": [
                        ["event_name": "message.user", "seq": 1, "message_id": request],
                        ["event_name": "message.assistant", "seq": 2, "visibility": "public", "status": "completed",
                         "message_id": reply, "reply_to_message_id": request, "payload": ["text": text]],
                    ]]], conversation: conversation, requestID: request)
            } else {
                let split = text.index(text.startIndex, offsetBy: text.count / 2)
                let events: [[String: Any]] = [
                    ["type": "event", "event": "delta.message_start", "session_id": conversation,
                     "message_id": reply, "parent_message_id": request],
                    ["type": "event", "event": "delta.text_append", "message_id": reply,
                     "payload": ["stream_seq": 1, "text": String(text[..<split])]],
                    ["type": "event", "event": "delta.text_append", "message_id": reply,
                     "payload": ["stream_seq": 2, "delta": String(text[split...])]],
                    ["type": "event", "event": "delta.message_done", "message_id": reply],
                ]
                let lines = try events.map { try JSONSerialization.data(withJSONObject: $0) }
                recovered = MuseFingerprintReplyEvidence.text(from: lines, conversation: conversation, requestID: request)
            }
            guard let recovered, recovered == text else {
                throw SessionError(message: "Could not recover complete probe sample \(sample + 1)")
            }
            replies.append((recovered, count))
        }
        let partial = try detector.score(Array(replies.prefix(2)))
        guard partial.samples == 2, partial.status == "partial", partial.probabilityPPM == nil else {
            throw SessionError(message: "Partial samples unexpectedly produced a calibrated result")
        }
        let result = try detector.score(replies)
        guard result.status == "scored", result.samples == 3, result.model == "seed-2.1-turbo",
              result.family == "seed", let ppm = result.probabilityPPM, abs(ppm - 271_785) <= 3 else {
            throw SessionError(message: "Scorer differs from lmfpd 0.2.0: \(result)")
        }
        print("lmfpd 0.2.0 reference vector passed: \(ppm) probability PPM, \(result.samples) samples")
    }
}

struct SessionError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
