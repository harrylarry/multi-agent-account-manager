import Foundation

@main
struct SwiftSyncRegression {
    static func main() {
        verifyMuseLiveCompletionAfterEarlyTerminalEvent()
        verifyHarkRepeatedCompletionAndSnapshotEvidence()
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
