import XCTest

/// Simulator-only synthetic fixtures; these tests never call a real account or provider API.
final class NativeConversationPreviewUITests: XCTestCase {
    @MainActor
    private func launch(_ mode: String) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["DIEHAO_SESSION_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["DIEHAO_NATIVE_MANAGER_FIXTURE"] = "1"
        app.launchEnvironment["DIEHAO_CONVERSATION_PREVIEW_FIXTURE"] = mode
        app.launch()
        XCTAssertTrue(app.buttons["Muse A详情"].waitForExistence(timeout: 30), app.debugDescription)
        app.buttons["会话"].firstMatch.tap()
        return app
    }

    @MainActor
    private func row(_ action: String, _ alias: String, in app: XCUIApplication) -> XCUIElement {
        let element = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", action, alias)).firstMatch
        XCTAssertTrue(element.waitForExistence(timeout: 15), app.debugDescription)
        return element
    }

    @MainActor
    func testBodyIsNativeAccountScopedAndArrowResolvesAccountBoundRoute() {
        let app = launch("complete")
        for alias in ["Muse A", "Muse B"] {
            row("预览对话：", alias, in: app).tap()
            XCTAssertTrue(app.staticTexts["合成用户正文 · " + alias].waitForExistence(timeout: 10))
            XCTAssertTrue(app.staticTexts["合成助手正文 · " + alias].exists)
            XCTAssertFalse(app.staticTexts["合成用户正文 · " + (alias == "Muse A" ? "Muse B" : "Muse A")].exists)
            XCTAssertEqual(app.webViews.count, 0)
            app.buttons["conversation.close"].tap()
        }
        XCTAssertFalse(app.buttons["conversation.close"].exists)
        row("在网页打开对话：", "Muse B", in: app).tap()
        let routeB = app.staticTexts["native.fixture.status"]
        XCTAssertTrue(routeB.waitForExistence(timeout: 15))
        let partsB = routeB.label.components(separatedBy: "|")
        XCTAssertEqual(partsB.count, 4)
        XCTAssertEqual(partsB[0...1].joined(separator: "|"), "conversation-route|muse")
        XCTAssertNotNil(UUID(uuidString: partsB[2]))
        XCTAssertTrue(partsB[3].hasPrefix("https://muse.ai/thread/"))
        XCTAssertTrue(partsB[3].hasSuffix("9473b732-2493-40c2-b2de-6e45a1813116"))
        XCTAssertEqual(app.webViews.count, 0) // Route gate is exercised without loading a real website.
        row("在网页打开对话：", "Muse A", in: app).tap()
        let routeA = app.staticTexts["native.fixture.status"]
        let updated = XCTNSPredicateExpectation(predicate: NSPredicate(format:
            "label CONTAINS %@ AND NOT (label CONTAINS %@)", "conversation-route|muse|", partsB[2]), object: routeA)
        XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 10), .completed)
        let partsA = routeA.label.components(separatedBy: "|")
        XCTAssertEqual(partsA.count, 4)
        XCTAssertNotEqual(partsA[2], partsB[2])
        XCTAssertEqual(app.webViews.count, 0)
    }

    @MainActor
    func testFailureRetryDisplaysRealFixtureBodyWithoutPrivateError() {
        let app = launch("retry")
        row("预览对话：", "Muse A", in: app).tap()
        XCTAssertTrue(app.buttons["conversation.retry"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["synthetic private server detail must not render"].exists)
        app.buttons["conversation.retry"].tap()
        XCTAssertTrue(app.staticTexts["合成用户正文 · Muse A"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.webViews.count, 0)
    }

    @MainActor
    func testEmptyBodyHasAnExplicitEmptyState() {
        let app = launch("empty")
        row("预览对话：", "Muse A", in: app).tap()
        XCTAssertTrue(app.staticTexts["conversation.empty"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["conversation.empty"].label, "此对话暂无消息。")
        XCTAssertFalse(app.buttons["conversation.retry"].exists)
    }

    @MainActor
    func testPartialHistoryShowsTextAndDoesNotClaimCompleteness() {
        let app = launch("partial")
        row("预览对话：", "Muse A", in: app).tap()
        XCTAssertTrue(app.staticTexts["合成用户正文 · Muse A"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["conversation.completeness"].label.contains("历史未取全"))
    }

    @MainActor
    func testMissingCompletenessMarkerIsExplicitlyUnknown() {
        let app = launch("unknown")
        row("预览对话：", "Muse A", in: app).tap()
        XCTAssertTrue(app.staticTexts["合成助手正文 · Muse A"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["conversation.completeness"].label.contains("完整性未知"))
    }

    @MainActor
    func testClosingAnInflightReadDoesNotPopulateTheNextAccount() {
        let app = launch("slow")
        row("预览对话：", "Muse A", in: app).tap()
        XCTAssertTrue(app.progressIndicators["conversation.loading"].waitForExistence(timeout: 10))
        app.buttons["conversation.close"].tap()
        row("预览对话：", "Muse B", in: app).tap()
        XCTAssertTrue(app.staticTexts["合成用户正文 · Muse B"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["合成用户正文 · Muse A"].exists)
    }

    @MainActor
    func testHarkUnverifiedSnapshotHasClearGuidanceAndSeparateWebRoute() {
        let app = launch("complete")
        app.buttons["当前服务，Muse"].tap()
        app.buttons["Hark"].firstMatch.tap()
        row("预览对话：", "Hark A", in: app).tap()
        XCTAssertTrue(app.staticTexts["conversation.error"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["conversation.error"].label.contains("同步快照"))
        XCTAssertEqual(app.webViews.count, 0)
        app.buttons["conversation.close"].tap()
        row("在网页打开对话：", "Hark A", in: app).tap()
        let destination = app.staticTexts["native.fixture.status"]
        XCTAssertTrue(destination.waitForExistence(timeout: 15))
        let route = destination.label.components(separatedBy: "|")
        XCTAssertEqual(route.count, 4)
        XCTAssertEqual(route[0...1].joined(separator: "|"), "conversation-route|hark")
        XCTAssertNotNil(UUID(uuidString: route[2]))
        XCTAssertTrue(route[3].hasPrefix("https://hark.com/project/"))
        XCTAssertTrue(route[3].hasSuffix("/project/hark-fixture"))
        XCTAssertEqual(app.webViews.count, 0) // No real provider network call in synthetic navigation tests.
    }
}
