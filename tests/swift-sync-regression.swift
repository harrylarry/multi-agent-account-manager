import Foundation

@main
struct SwiftSyncRegression {
    static func main() async throws {
        verifyMuseLiveCompletionAfterEarlyTerminalEvent()
        verifyHarkRepeatedCompletionAndSnapshotEvidence()
        verifyHarkProofRequiresOwnedCompleteText()
        try await verifyBoundedHarkRecoveryRead()
    }

    private static func verifyHarkProofRequiresOwnedCompleteText() {
        var tracker = HarkReplyTracker(conversation: "sample", requiresScopedCompletion: true)
        let unscoped = #"{"type":"snapshot","data":{"messages":{"r":{"role":"assistant","jobStatus":"completed","text":"sample text"}}}}"#
        tracker.apply(Data(unscoped.utf8), polling: true)
        precondition(tracker.completedText("r") == nil)
        let empty = #"{"type":"snapshot","conversationId":"sample","data":{"messages":{"r":{"role":"assistant","jobStatus":"completed"}}}}"#
        tracker.apply(Data(empty.utf8), polling: true)
        precondition(tracker.completedText("r") == nil)
        let complete = unscoped.replacingOccurrences(of: #""data":{"messages""#, with: #""conversationId":"sample","data":{"messages""#)
        tracker.apply(Data(complete.utf8), polling: true)
        precondition(tracker.completedText("r") == "sample text" && tracker.completedText("another-send") == nil)
        for field in [#""conversation_id":"another""#, #""isStreaming":true"#, #""messageId":"another-send""#] {
            var contradicted = tracker
            let frame = complete.replacingOccurrences(of: #""role":"assistant""#,
                                                       with: #""role":"assistant","# + field)
            contradicted.apply(Data(frame.utf8), polling: true)
            precondition(contradicted.rejectedFrame && contradicted.completedText("r") == nil,
                         "A contradictory message row left an earlier completion usable as proof")
        }
        var conflictingTerminal = tracker
        conflictingTerminal.apply(Data(complete.replacingOccurrences(of: #""completed""#, with: #""failed""#).utf8), polling: true)
        precondition(conflictingTerminal.rejectedFrame && conflictingTerminal.completedText("r") == nil,
                     "A conflicting terminal state left the earlier completion usable as proof")
        conflictingTerminal.apply(Data(complete.utf8), polling: true)
        precondition(conflictingTerminal.rejectedFrame && conflictingTerminal.completedText("r") == nil,
                     "A later clean observation cannot replace contradictory evidence")
        tracker.apply(Data(complete.replacingOccurrences(of: "sample text", with: "changed text").utf8), polling: true)
        precondition(tracker.completedText("r") == nil)
    }

    private static func verifyBoundedHarkRecoveryRead() async throws {
        enum Rejection: Error { case authorization }
        var attempts = 0
        let result = try await HarkRecoveryRead.poll(pause: {}) {
            attempts += 1
            if attempts == 1 { throw URLError(.notConnectedToInternet) }
            return 200
        }
        precondition(result == 200 && attempts == 2)

        attempts = 0
        do {
            let _: Int = try await HarkRecoveryRead.poll(pause: {}) {
                attempts += 1
                throw URLError(.timedOut)
            }
            preconditionFailure("A persistent network failure was treated as success")
        } catch let error as URLError { precondition(error.code == .timedOut && attempts == 2) }

        attempts = 0
        do {
            let _: Int = try await HarkRecoveryRead.poll(pause: {}) {
                attempts += 1
                throw Rejection.authorization
            }
            preconditionFailure("An authorization failure was treated as success")
        } catch Rejection.authorization { precondition(attempts == 1) }

        attempts = 0
        do {
            let _: Int = try await HarkRecoveryRead.poll(pause: { throw CancellationError() }) {
                attempts += 1
                return 200
            }
            preconditionFailure("A cancelled recovery issued a request")
        } catch is CancellationError { precondition(attempts == 0) }
    }

    private static func verifyMuseLiveCompletionAfterEarlyTerminalEvent() {
        var watcher = MuseWatchTracker()
        let early = #"{"type":"event","event":"message.assistant","seq":1,"message_id":"sample","status":"completed"}"#
        let start = #"{"type":"event","event":"delta.message_start","seq":2,"message_id":"sample"}"#
        let finish = #"{"type":"event","event":"delta.message_done","seq":3,"message_id":"sample","status":"completed"}"#
        watcher.observe(Data(early.utf8))
        precondition(watcher.completed.isEmpty, "Historical terminal event counted as live completion")
        watcher.observe(Data(start.utf8))
        watcher.observe(Data(finish.utf8))
        watcher.observe(Data(finish.utf8))
        precondition(watcher.completed == ["sample"], "Later live completion missing after early terminal event")
    }

    private static func verifyHarkRepeatedCompletionAndSnapshotEvidence() {
        var tracker = HarkReplyTracker(conversation: "sample")
        tracker.collectsReplies = false
        let incomplete = #"{"type":"snapshot","data":{}}"#
        tracker.apply(Data(incomplete.utf8), polling: true)
        precondition(!tracker.sawMessageSnapshot, "Missing message collection accepted as poll evidence")
        let snapshot = #"{"type":"snapshot","conversationId":"sample","data":{"messages":{"r":{"role":"assistant","jobStatus":"running"}}}}"#
        let complete = #"{"type":"patches","data":[{"op":"message_update","id":"r","fields":{"jobStatus":"completed"}}]}"#
        tracker.apply(Data(snapshot.utf8), polling: false)
        precondition(tracker.sawMessageSnapshot, "Valid message snapshot missing")
        tracker.apply(Data(complete.utf8), polling: false)
        tracker.apply(Data(complete.utf8), polling: true)
        precondition(tracker.completed == ["r"], "SSE and poll repeated the completion")
        precondition(tracker.terminalCompletions == ["r"], "Completed ID unavailable for cross-transport comparison")
        let conflicting = #"{"type":"snapshot","conversationId":"sample","data":{"conversationId":"other","messages":[]}}"#
        tracker.apply(Data(conflicting.utf8), polling: true)
        precondition(tracker.rejectedFrame, "Conflicting embedded conversation was accepted")
    }
}
