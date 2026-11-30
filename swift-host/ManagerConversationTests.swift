import XCTest
import UIKit
@testable import DiehaoManager

final class ManagerConversationTests: XCTestCase {
    private let thread = "9473b732-2493-40c2-b2de-6e45a1813116"
    private let other = "8915f479-4e7e-42b3-b313-83430010883d"

    private func decode(_ body: [String: Any], envelope: [String: Any] = [:]) throws -> ManagerConversation {
        var root = envelope
        root["result"] = body
        return try ManagerConversation.museHistory(JSONSerialization.data(withJSONObject: root), thread: thread)
    }

    private func body(_ messages: [[String: Any]]) -> [String: Any] {
        ["session_id": thread, "has_more": false, "messages": messages]
    }

    private func rejects(_ body: [String: Any], as expected: ManagerConversation.Failure,
                         envelope: [String: Any] = [:], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try decode(body, envelope: envelope), file: file, line: line) { error in
            XCTAssertEqual(error as? ManagerConversation.Failure, expected, file: file, line: line)
        }
    }

    func testUsesExistingHistoryPathAndStableID() throws {
        XCTAssertEqual(try ManagerConversation.museHistoryPath(thread.uppercased()),
            "/chat/history?limit=30&transcript_mode=messages&session_id=" + thread)
        for invalid in ["", "title only", "../other", thread + "?extra=1"] {
            XCTAssertThrowsError(try ManagerConversation.museHistoryPath(invalid))
        }
    }

    func testWebURLsMatchExistingProviderRoutes() throws {
        XCTAssertEqual(try ManagerConversation.webURL(provider: "muse", thread: thread.uppercased()),
            "https://muse.ai/thread/" + thread)
        XCTAssertEqual(try ManagerConversation.webURL(provider: "hark", thread: "fixture-project_2", harkMain: true),
            "https://hark.com/chat")
        XCTAssertEqual(try ManagerConversation.webURL(provider: "hark", thread: "fixture-project_2", harkMain: false),
            "https://hark.com/project/fixture-project_2")
        XCTAssertThrowsError(try ManagerConversation.webURL(provider: "hark", thread: "fixture-project_2"))
        for invalid in ["", "../other", "a/b", "a?b", "a#b", "a%2Fb", String(repeating: "a", count: 129)] {
            XCTAssertThrowsError(try ManagerConversation.webURL(provider: "hark", thread: invalid, harkMain: false))
        }
        XCTAssertThrowsError(try ManagerConversation.webURL(provider: "unknown", thread: thread))
        XCTAssertThrowsError(try ManagerConversation.webURL(provider: "muse", thread: "title"))
    }

    func testEventTranscriptIncludesBothRolesInSequenceWithoutTrimmingBody() throws {
        let text = "  原样保留\n" + String(repeating: "长正文", count: 10_000)
        let events: [[String: Any]] = [
            ["seq": 2, "event_name": "message.assistant", "visibility": "public", "message_id": "a",
             "payload": ["session_id": thread, "status": "completed", "content": [["type": "text", "text": text]]]],
            ["seq": 1, "event_name": "message.user", "message_id": "u", "payload": ["text": "用户正文"]],
        ]
        let result = try decode(["session_id": thread.uppercased(), "has_more": false, "chat_events": events])
        XCTAssertEqual(result.messages.map(\.id), ["u", "a"])
        XCTAssertEqual(result.messages.map(\.role), [.user, .assistant])
        XCTAssertEqual(result.messages.map(\.text), ["用户正文", text])
    }

    func testMessageArrayRetainsOrderAndJoinsEveryTextPart() throws {
        let result = try decode(body([
            ["id": "u", "role": "user", "content": "question"],
            ["id": "a", "role": "assistant", "content": [["type": "text", "text": "one\n"], ["type": "text", "text": "two"]]],
        ]))
        XCTAssertEqual(result.messages.map(\.text), ["question", "one\ntwo"])
    }

    func testEmptyTranscriptIsDifferentFromMissingMessagesOrTitleOnly() throws {
        XCTAssertTrue(try decode(body([])).messages.isEmpty)
        rejects(["session_id": thread, "has_more": false, "title": "not a body"], as: .invalidResponse)
        rejects(["has_more": false, "messages": []], as: .wrongConversation)
    }

    func testPartialAndUnknownHistoryRemainUsefulWithoutClaimingCompleteness() throws {
        XCTAssertEqual(try decode(body([])).completeness, .complete)
        XCTAssertEqual(try decode(["session_id": thread, "messages": []]).completeness, .unknown)
        let partial = try decode(["session_id": thread, "has_more": true, "messages": [
            ["id": "u", "role": "user", "text": "real returned text"],
        ]])
        XCTAssertEqual(partial.completeness, .partial)
        XCTAssertEqual(partial.messages.first?.text, "real returned text")
        XCTAssertEqual(try decode(body([]), envelope: ["has_more": true]).completeness, .partial)
        // A request limit is not a documented event count limit; never silently truncate a valid response.
        XCTAssertEqual(try decode(body((0..<31).map { ["id": "\($0)", "role": "user", "text": "fixture"] })).messages.count, 31)
        for marker in [0, "false", NSNull()] as [Any] {
            rejects(["session_id": thread, "has_more": marker, "messages": []], as: .invalidResponse)
        }
    }

    func testAllExplicitConversationScopesMustAgree() {
        let row: [String: Any] = ["id": "u", "role": "user", "text": "fixture", "session_id": other]
        rejects(body([row]), as: .wrongConversation)
        rejects(body([]), as: .wrongConversation, envelope: ["session_id": other])
        rejects(["has_more": false, "messages": [["id": "u", "role": "user", "text": "fixture"]]], as: .wrongConversation)
        rejects(["session_id": "malformed", "has_more": false, "messages": []], as: .wrongConversation)
        rejects(["session_id": thread, "has_more": false, "chat_events": [
            ["message_id": "u", "seq": 1, "event_name": "message.user", "session_id": other,
             "payload": ["session_id": thread, "text": "fixture"]],
        ]], as: .wrongConversation)
    }

    func testUnknownEventsAndRichContentAreOmittedWithAVisibleFlag() throws {
        // An unknown event name is skipped; the transcript text around it is kept and only flagged.
        let mixedEvents = try decode(["session_id": thread, "has_more": false, "chat_events": [
            ["seq": 1, "message_id": "u", "event_name": "message.user",
             "payload": ["session_id": thread, "text": "用户正文"]],
            ["seq": 2, "event_name": "message.tool_result", "payload": ["session_id": thread, "text": "tool output"]],
            ["seq": 3, "message_id": "a", "event_name": "message.assistant", "visibility": "public",
             "payload": ["session_id": thread, "content": [["type": "text", "text": "助手正文"]]]],
        ]])
        XCTAssertEqual(mixedEvents.messages.map(\.id), ["u", "a"])
        XCTAssertEqual(mixedEvents.messages.map(\.text), ["用户正文", "助手正文"])
        XCTAssertTrue(mixedEvents.hasOmittedContent)

        // A text part next to an unsupported part keeps its text and reports the omitted part.
        let mixedParts = try decode(body([
            ["id": "u", "role": "user", "content": [
                ["type": "text", "text": "保留文本"],
                ["type": "image", "url": "https://example.invalid/private"],
            ]],
            ["id": "a", "role": "assistant", "content": [
                ["type": "text", "text": "one"],
                ["type": "unknown"],
            ]],
        ]))
        XCTAssertEqual(mixedParts.messages.map(\.text), ["保留文本", "one"])
        XCTAssertTrue(mixedParts.hasOmittedContent)

        // A message made only of attachments or an unsupported part becomes the explicit placeholder.
        let attachmentOnly = try decode(body([
            ["id": "u", "role": "user", "content": [["type": "image", "url": "https://example.invalid/private"]]],
            ["id": "a", "role": "assistant", "files": [["name": "fixture.pdf"]]],
            ["id": "e", "role": "assistant", "content": ["type": "file"]],
        ]))
        XCTAssertEqual(attachmentOnly.messages.map(\.text),
            Array(repeating: ManagerConversation.omittedContentPlaceholder, count: 3))
        XCTAssertTrue(attachmentOnly.hasOmittedContent)

        // A text-only transcript claims nothing was omitted.
        XCTAssertFalse(try decode(body([["id": "u", "role": "user", "text": "fixture"]])).hasOmittedContent)
    }

    func testWrongConversationAndUnsupportedShapesStillFailClosed() {
        // Conversation scope mismatches remain a hard failure, in both response shapes.
        rejects(body([["id": "u", "role": "user", "text": "fixture", "session_id": other]]), as: .wrongConversation)
        rejects(["session_id": thread, "has_more": false, "chat_events": [
            ["seq": 1, "message_id": "u", "event_name": "message.user", "session_id": other,
             "payload": ["session_id": thread, "text": "fixture"]],
        ]], as: .wrongConversation)

        // Messages that would hide or contradict content still fail instead of being previewed partially.
        rejects(body([["id": "u", "role": "user", "content": [Any]()]]), as: .unsupportedContent)
        rejects(body([["id": "s", "role": "system", "text": "private"]]), as: .unsupportedContent)
        rejects(body([["id": "u", "role": "user", "text": "one", "content": "different"]]), as: .unsupportedContent)
        rejects(body([["id": "u", "role": "user", "text": "private", "visibility": "private"]]), as: .unsupportedContent)
        rejects(["session_id": thread, "has_more": false, "chat_events": [
            ["seq": 1, "message_id": "a", "event_name": "message.assistant", "visibility": "private",
             "payload": ["text": "private"]],
        ]], as: .unsupportedContent)
    }

    func testMalformedEnvelopesAndDuplicateMessagesAreRejected() throws {
        let row: [String: Any] = ["id": "u", "role": "user", "text": "fixture"]
        rejects(body([row, row]), as: .invalidResponse)
        rejects(["session_id": thread, "has_more": false, "messages": [], "chat_events": []], as: .invalidResponse)
        rejects(body([]), as: .invalidResponse, envelope: ["success": false])
        rejects(body([]), as: .invalidResponse, envelope: ["error": "do not display this server text"])
        XCTAssertThrowsError(try ManagerConversation.museHistory(Data("<html>login</html>".utf8), thread: thread))
        let event: [String: Any] = ["seq": true, "event_name": "message.user", "message_id": "u", "payload": ["text": "fixture"]]
        rejects(["session_id": thread, "has_more": false, "chat_events": [event]], as: .invalidResponse)
    }

    @MainActor
    func testHarkPreviewStopsBeforeReadingAccountDataOrUsingReplySnapshot() async {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + "/accounts.json")
        let sessions = ManagerSessions(presenter: UIViewController(), accountFile: file,
            onUpdate: { _, _, _, _ in }, onEvent: { _, _ in })
        do {
            _ = try await sessions.conversation(provider: "hark", uuid: other, thread: "fixture-project")
            XCTFail("Unverified Hark history must not become a transcript")
        } catch {
            XCTAssertEqual(error as? ManagerConversation.Failure, .harkHistoryUnverified)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testCancelledRequestCannotRestoreBodyOrError() throws {
        var state = ManagerConversationPreviewState()
        let key = ManagerConversationPreviewState.Key(provider: "muse", account: "A", thread: thread, context: "route")
        let request = try XCTUnwrap(state.begin(key))
        XCTAssertEqual(state.phase, .loading)
        state.cancel(request)
        XCTAssertEqual(state.phase, .idle)
        XCTAssertFalse(state.finish(.success(try decode(body([]))), for: request))
        XCTAssertFalse(state.finish(.failure(ManagerConversation.Failure.invalidResponse), for: request))
        XCTAssertNil(state.key)
    }

    func testRetryIgnoresOldCompletionAndOldCancellation() throws {
        var state = ManagerConversationPreviewState()
        let key = ManagerConversationPreviewState.Key(provider: "muse", account: "A", thread: thread, context: "route")
        let first = try XCTUnwrap(state.begin(key))
        let retry = try XCTUnwrap(state.begin(key))
        XCTAssertNotEqual(first.id, retry.id)
        state.cancel(first)
        XCTAssertFalse(state.finish(.failure(ManagerConversation.Failure.invalidResponse), for: first))
        XCTAssertEqual(state.phase, .loading)
        let conversation = try decode(body([]))
        XCTAssertTrue(state.finish(.success(conversation), for: retry))
        XCTAssertEqual(state.phase, .loaded(conversation))
        XCTAssertFalse(state.finish(.failure(ManagerConversation.Failure.capacity), for: retry))
    }

    func testSameThreadAcrossAccountsProvidersAndRoutesDoesNotReuseBody() throws {
        let variants: [ManagerConversationPreviewState.Key] = [
            .init(provider: "muse", account: "A", thread: thread, context: "route"),
            .init(provider: "muse", account: "B", thread: thread, context: "route"),
            .init(provider: "hark", account: "B", thread: thread, context: "route"),
            .init(provider: "muse", account: "A", thread: thread, context: "new-auth-or-proxy"),
            .init(provider: "muse", account: "A", thread: other, context: "route"),
        ]
        for key in variants.dropFirst() {
            var state = ManagerConversationPreviewState()
            let first = try XCTUnwrap(state.begin(variants[0]))
            XCTAssertTrue(state.finish(.success(try decode(body([]))), for: first))
            let next = try XCTUnwrap(state.begin(key))
            XCTAssertEqual(state.phase, .loading)
            XCTAssertEqual(state.key, key)
            XCTAssertFalse(state.finish(.success(try decode(body([]))), for: first))
            state.cancel(next)
            XCTAssertNil(state.key)
        }
    }

    func testUnavailableAndBackgroundInvalidationDropLoadedBody() throws {
        var state = ManagerConversationPreviewState()
        let key = ManagerConversationPreviewState.Key(provider: "muse", account: "A", thread: thread, context: "route")
        let request = try XCTUnwrap(state.begin(key))
        XCTAssertTrue(state.finish(.success(try decode(body([]))), for: request))
        state.invalidate()
        XCTAssertEqual(state.phase, .idle)
        XCTAssertNil(state.key)
        XCTAssertNil(state.begin(nil))
        XCTAssertNil(state.request)
    }

    func testFailureStateDoesNotExposeArbitraryErrorDescriptions() throws {
        let key = ManagerConversationPreviewState.Key(provider: "muse", account: "A", thread: thread, context: "route")
        var state = ManagerConversationPreviewState()
        let request = try XCTUnwrap(state.begin(key))
        XCTAssertTrue(state.finish(.failure(NSError(domain: "fixture", code: 1,
            userInfo: [NSLocalizedDescriptionKey: "private body and cookie must not render"])), for: request))
        guard case .failed(let message) = state.phase else { return XCTFail("Expected sanitized error") }
        XCTAssertEqual(message, "对话读取失败，请检查网络、登录状态或账号代理后重试。")
        let next = try XCTUnwrap(state.begin(key))
        XCTAssertTrue(state.finish(.failure(ManagerConversation.Failure.harkHistoryUnverified), for: next))
        XCTAssertEqual(state.phase, .failed(ManagerConversation.Failure.harkHistoryUnverified.errorDescription!))
    }

    @MainActor
    func testSessionContextInvalidatesOnAccountWorkAndRoutingChangeWithoutNetwork() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "accounts.json")
        var accounts: [[String: Any]] = [other, thread].map { id in
            ["uuid": id, "providerId": "muse", "alias": "synthetic", "authState": "authenticated"]
        }
        func save() throws {
            try JSONSerialization.data(withJSONObject: ["version": 2, "accounts": accounts]).write(to: file)
        }
        try save()
        let sessions = ManagerSessions(presenter: UIViewController(), accountFile: file,
            onUpdate: { _, _, _, _ in }, onEvent: { _, _ in })
        let original = try sessions.conversationContext(provider: "muse", uuid: other)
        let untouched = try sessions.conversationContext(provider: "muse", uuid: thread)
        sessions.cancelAccountWork(other)
        let cancelled = try sessions.conversationContext(provider: "muse", uuid: other)
        XCTAssertNotEqual(original, cancelled)
        XCTAssertEqual(try sessions.conversationContext(provider: "muse", uuid: thread), untouched)
        try sessions.beginProfileWork(other)
        XCTAssertThrowsError(try sessions.conversationContext(provider: "muse", uuid: other))
        sessions.endProfileWork(other)
        let replaced = try sessions.conversationContext(provider: "muse", uuid: other)
        XCTAssertNotEqual(cancelled, replaced)
        accounts[0]["timezone"] = "Asia/Shanghai"
        try save()
        let rerouted = try sessions.conversationContext(provider: "muse", uuid: other)
        XCTAssertNotEqual(replaced, rerouted)
        XCTAssertFalse(rerouted.contains("Asia/Shanghai"))
        accounts[0]["authState"] = "logged_out"
        try save()
        XCTAssertThrowsError(try sessions.conversationContext(provider: "muse", uuid: other))
    }

    func testCapacityRejectsInsteadOfReturningATruncatedBody() {
        rejects(body([["id": "u", "role": "user", "text": String(repeating: "x", count: 1024 * 1024 + 1)]]), as: .capacity)
        XCTAssertThrowsError(try ManagerConversation.museHistory(Data(repeating: 32, count: 4 * 1024 * 1024 + 1), thread: thread)) { error in
            XCTAssertEqual(error as? ManagerConversation.Failure, .capacity)
        }
    }
}
