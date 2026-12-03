import Foundation

@main
struct HarkSSEReplay {
    static func main() throws {
        func frames(_ data: String, limit: Int = 1_048_576) throws -> [String] {
            var framer = HarkSSEFrames(limit: limit)
            var output: [String] = []
            for byte in data.utf8 {
                if let frame = try framer.consume(byte) { output.append(String(decoding: frame, as: UTF8.self)) }
            }
            return output
        }

        for newline in ["\n", "\r", "\r\n"] {
            let fixture = ["\u{feff}data: {", ": keep-alive", "event: update", "data: }", "",
                           "data", "data: second", "", "data: truncated", ""].joined(separator: newline)
            let observed = try frames(fixture)
            precondition(observed == ["{\n}", "\nsecond"])
        }
        let mixed = try frames("data: first\r\r\ndata: second\n\ndata: trailing")
        precondition(mixed == ["first", "second"])
        let withoutBlank = try frames("data: incomplete\r")
        precondition(withoutBlank.isEmpty)

        let snapshot = #"{"type":"snapshot","data":{"conversationId":"fixture","messages":{"reply":{"role":"assistant","content":"draft"}}}}"#
        let completion = #"{"type":"patches","data":[{"op":"message_update","id":"reply","fields":{"content":"complete reply","jobStatus":"completed"}}]}"#
        let emitted = try frames("data: \(snapshot)\r\rdata: \(completion)\r\rdata: \(completion)\r")
        var tracker = HarkReplyTracker(conversation: "fixture")
        for frame in emitted { tracker.apply(Data(frame.utf8), polling: false) }
        tracker.apply(Data(completion.utf8), polling: true)
        precondition(emitted.count == 2 && tracker.completed == ["reply"] && tracker.completedText("reply") == "complete reply")

        for oversized in ["data: 12345678901234567\n\n", String(repeating: "data: 12345\n", count: 4) + "\n"] {
            do {
                _ = try frames(oversized, limit: 16)
                preconditionFailure("Oversized frames must never count as complete")
            } catch HarkSSEFrames.LimitExceeded.frame {}
        }
    }
}
