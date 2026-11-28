import XCTest

final class ManagerTests: XCTestCase {
    @MainActor
    func testMuseAndHarkSwitchPreservesOnlyTheirOriginalStore() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["DIEHAO_SESSION_FIXTURE"] = UUID().uuidString
        app.launch()

        add("Muse A", provider: "Muse", in: app)
        assertFixtureState("当前账号未登录", in: app)
        app.buttons["session.fixture.login"].tap()
        assertFixtureState("已保留本账号登录态", in: app)
        returnToManager(app)

        add("Muse B", provider: "Muse", in: app)
        assertFixtureState("当前账号未登录", in: app)
        returnToManager(app)

        select("Hark", whileShowing: "Muse", in: app)
        add("Hark A", provider: "Hark", in: app)
        assertFixtureState("当前账号未登录", in: app)
        app.buttons["session.fixture.login"].tap()
        assertFixtureState("已保留本账号登录态", in: app)
        returnToManager(app)

        select("Muse", whileShowing: "Hark", in: app)
        open("Muse A", in: app)
        assertFixtureState("已保留本账号登录态", in: app)
        returnToManager(app)
        app.terminate()
        app.launch()

        open("Muse B", in: app)
        assertFixtureState("当前账号未登录", in: app)
        returnToManager(app)
        select("Hark", whileShowing: "Muse", in: app)
        open("Hark A", in: app)
        assertFixtureState("已保留本账号登录态", in: app)
        returnToManager(app)
        select("Muse", whileShowing: "Hark", in: app)
        open("Muse A", in: app)
        assertFixtureState("已保留本账号登录态", in: app)
    }

    @MainActor
    private func add(_ alias: String, provider: String, in app: XCUIApplication) {
        let picker = app.buttons["当前服务，\(provider)"]
        XCTAssertTrue(picker.waitForExistence(timeout: 20), app.debugDescription)
        picker.tap()
        app.buttons["新增账号"].firstMatch.tap()
        let name = app.webViews.textFields.firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 10), app.debugDescription)
        name.tap()
        name.typeText(alias)
        let create = app.webViews.buttons["创建并打开"].firstMatch
        if !create.isHittable { app.webViews.firstMatch.swipeUp() }
        if !create.isHittable { app.webViews.firstMatch.swipeUp() }
        XCTAssertTrue(create.isHittable, app.debugDescription)
        create.tap()
    }

    @MainActor
    private func open(_ alias: String, in app: XCUIApplication) {
        let row = app.webViews.buttons.containing(NSPredicate(format: "label CONTAINS %@", alias)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20), app.debugDescription)
        row.tap()
    }

    @MainActor
    private func select(_ provider: String, whileShowing current: String, in app: XCUIApplication) {
        let picker = app.buttons["当前服务，\(current)"]
        XCTAssertTrue(picker.waitForExistence(timeout: 12))
        picker.tap()
        app.buttons[provider].firstMatch.tap()
        XCTAssertTrue(app.buttons["当前服务，\(provider)"].waitForExistence(timeout: 12))
    }

    @MainActor
    private func assertFixtureState(_ text: String, in app: XCUIApplication) {
        let state = app.staticTexts["session.fixture.state"]
        let expected = NSPredicate(format: "label == %@", text)
        let observed = XCTNSPredicateExpectation(predicate: expected, object: state)
        XCTAssertEqual(XCTWaiter.wait(for: [observed], timeout: 20), .completed, app.debugDescription)
    }

    @MainActor
    private func returnToManager(_ app: XCUIApplication) {
        app.buttons["← 账号"].tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "manager-navigation-tabs").firstMatch
            .waitForExistence(timeout: 10))
    }

    @MainActor
    func testOriginalManagerAndNativeNavigation() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()

        // The tab strip and provider control come from the original UIKit source file.
        let museEmpty = app.webViews.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "暂无 Muse 账号")).firstMatch
        XCTAssertTrue(museEmpty.waitForExistence(timeout: 20), app.debugDescription)
        let tabs = app.descendants(matching: .any).matching(identifier: "manager-navigation-tabs").firstMatch
        XCTAssertTrue(tabs.waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["会话"].firstMatch.tap()
        XCTAssertTrue(app.webViews.staticTexts["最近会话"].waitForExistence(timeout: 10))
        app.buttons["账号"].firstMatch.tap()
        app.buttons["管理"].tap()
        XCTAssertTrue(app.webViews.buttons["备份与迁移"].waitForExistence(timeout: 10))
        app.buttons["返回"].tap()
        app.buttons["总览"].tap()
        XCTAssertTrue(app.webViews.staticTexts["总览"].waitForExistence(timeout: 10))
        app.buttons["返回"].tap()
        app.buttons["当前服务，Muse"].tap()
        app.buttons["Hark"].tap()
        XCTAssertTrue(app.webViews.staticTexts["暂无 Hark 账号"].waitForExistence(timeout: 10))
    }
}
