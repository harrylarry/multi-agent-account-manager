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

        var proof = HarkReplyTracker(conversation: "fixture", requiresScopedCompletion: true)
        let unscoped = snapshot.replacingOccurrences(of: #""conversationId":"fixture","#, with: "")
        proof.apply(Data(unscoped.utf8), polling: true)
        precondition(!proof.sawOwnedReply("reply"))
        for frame in emitted { proof.apply(Data(frame.utf8), polling: false) }
        precondition(proof.sawOwnedReply("reply") && proof.completedText("reply") == nil)
        let scopedCompletion = #"{"type":"patches","conversationId":"fixture","data":[{"op":"message_update","id":"reply","fields":{"content":"complete reply","jobStatus":"completed"}}]}"#
        proof.apply(Data(scopedCompletion.utf8), polling: true)
        precondition(proof.completedText("reply") == "complete reply")
        proof.apply(Data(scopedCompletion.replacingOccurrences(of: "fixture", with: "foreign").utf8), polling: true)
        precondition(!proof.sawOwnedReply("reply") && proof.completedText("reply") == nil)
        precondition(proof.fingerprintSample(polled: "complete reply", responseID: "reply") == nil)

        var live = HarkReplyTracker(conversation: "fixture", requiresScopedCompletion: true)
        live.apply(Data(snapshot.utf8), polling: false)
        precondition(live.fingerprintSample(polled: "complete reply", responseID: "reply")?.source == .poll)
        live.apply(Data(scopedCompletion.utf8), polling: false)
        precondition(live.fingerprintSample(polled: "complete reply", responseID: "reply")?.source == .stream)
        precondition(live.fingerprintSample(polled: "contradiction", responseID: "reply") == nil)
        precondition(live.fingerprintSample(polled: nil, responseID: "reply") == nil)
        let initialTerminal = snapshot.replacingOccurrences(of: #""content":"draft""#,
            with: #""content":"complete reply","jobStatus":"completed""#)
        var baseline = HarkReplyTracker(conversation: "fixture", requiresScopedCompletion: true)
        baseline.apply(Data(initialTerminal.utf8), polling: false)
        precondition(baseline.completedText("reply") == "complete reply")
        precondition(baseline.fingerprintSample(polled: "complete reply", responseID: "reply")?.source == .poll)

        for oversized in ["data: 12345678901234567\n\n", String(repeating: "data: 12345\n", count: 4) + "\n"] {
            do {
                _ = try frames(oversized, limit: 16)
                preconditionFailure("Oversized frames must never count as complete")
            } catch HarkSSEFrames.LimitExceeded.frame {}
        }
    }
}
