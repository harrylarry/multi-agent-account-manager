import XCTest

final class ManagerTests: XCTestCase {
    @MainActor
    func testAcceptanceCenterRunsCookieCasesAndKeepsHistory() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["DIEHAO_SESSION_FIXTURE"] = UUID().uuidString
        app.launch()
        func openCenter() {
            let manage = app.buttons["管理"]
            XCTAssertTrue(manage.waitForExistence(timeout: 30))
            manage.tap()
            let center = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "开发者验收")).firstMatch
            XCTAssertTrue(center.waitForExistence(timeout: 10))
            center.tap()
        }
        openCenter()
        app.buttons["运行 Cookie 预览验收"].tap()
        XCTAssertTrue(app.buttons["导出验收 ZIP"].firstMatch.waitForExistence(timeout: 15))
        app.terminate()
        app.launch()
        openCenter()
        XCTAssertTrue(app.buttons["导出验收 ZIP"].firstMatch.waitForExistence(timeout: 15))
        let results = app.descendants(matching: .any)
        XCTAssertTrue(results["acceptance-result-DH-COOKIE-PREVIEW-01-PASS"].firstMatch.exists)
        XCTAssertTrue(results["acceptance-result-DH-COOKIE-PREVIEW-REJECTION-01-PASS"].firstMatch.exists)
    }

    @MainActor
    func testNativeDiagnosticPreview() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["DIEHAO_SESSION_FIXTURE"] = UUID().uuidString
        app.launch()
        let manage = app.buttons["管理"]
        XCTAssertTrue(manage.waitForExistence(timeout: 30))
        manage.tap()
        let pane = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "日常故障诊断")).firstMatch
        XCTAssertTrue(pane.waitForExistence(timeout: 10))
        pane.tap()
        let preview = app.buttons["diagnostics-cookie-preview"]
        let input = app.textFields["diagnostics-cookie-input"]
        if !input.isHittable { app.swipeUp() }
        XCTAssertTrue(input.isHittable)
        preview.tap()
        let result = app.staticTexts["diagnostics-cookie-result"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertTrue(result.label.contains("请先粘贴"))
        input.tap()
        input.typeText("sample=synthetic\n")
        if !preview.isHittable { app.swipeUp() }
        preview.tap()
        XCTAssertTrue(result.label.contains("预览通过"))
    }

    @MainActor
    func testManagerLocalStorageSurvivesProcessRestart() {
        let app = XCUIApplication()
        app.launchEnvironment["DIEHAO_MANAGER_STORAGE_FIXTURE"] = "write"
        app.launch()
        let cached = app.webViews.staticTexts["管理页缓存已保留"]
        XCTAssertTrue(cached.waitForExistence(timeout: 20), app.debugDescription)
        app.terminate()
        app.launchEnvironment["DIEHAO_MANAGER_STORAGE_FIXTURE"] = "read"
        app.launch()
        XCTAssertTrue(cached.waitForExistence(timeout: 20), app.debugDescription)
    }
    @MainActor
    func testMuseAndHarkSwitchPreservesOnlyTheirOriginalStore() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["DIEHAO_SESSION_FIXTURE"] = UUID().uuidString
        app.launch()

        open("Muse A", in: app)
        assertFixtureState("当前账号未登录", in: app)
        signIn(in: app)
        assertFixtureState("已保留本账号登录态", in: app)
        returnToManager(app)

        open("Muse B", in: app)
        assertFixtureState("当前账号未登录", in: app)
        returnToManager(app)

        select("Hark", whileShowing: "Muse", in: app)
        open("Hark A", in: app)
        assertFixtureState("当前账号未登录", in: app)
        signIn(in: app)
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
    func testOriginalSessionsCacheAndForegroundUnread() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["DIEHAO_SESSION_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["DIEHAO_HISTORY_FIXTURE"] = "online"
        app.launch()
        open("Muse A", in: app)
        assertFixtureState("当前账号未登录", in: app)
        signIn(in: app)
        assertFixtureState("已保留本账号登录态", in: app)
        returnToManager(app)
        app.buttons["会话"].firstMatch.tap()
        let muse = app.webViews.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Muse 缓存会话")).firstMatch
        let hark = app.webViews.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Hark 缓存会话")).firstMatch
        XCTAssertTrue(muse.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(hark.exists)
        app.buttons["账号"].firstMatch.tap()
        select("Hark", whileShowing: "Muse", in: app)
        open("Hark A", in: app)
        assertFixtureState("当前账号未登录", in: app)
        signIn(in: app)
        assertFixtureState("已保留本账号登录态", in: app)
        returnToManager(app)
        app.buttons["会话"].firstMatch.tap()
        XCTAssertTrue(hark.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(muse.exists)

        app.buttons["账号"].firstMatch.tap()
        select("Muse", whileShowing: "Hark", in: app)
        XCUIDevice.shared.press(.home)
        app.activate()
        app.buttons["总览"].tap()
        let unread = app.webViews.staticTexts["未读回复"]
        XCTAssertTrue(unread.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.webViews.buttons["Muse A"].exists, app.debugDescription)
        XCTAssertFalse(app.webViews.buttons["Muse B"].exists)
        app.terminate()
        app.launchEnvironment["DIEHAO_HISTORY_FIXTURE"] = "offline"
        app.launch()

        XCTAssertTrue(app.buttons["当前服务，Hark"].waitForExistence(timeout: 15), app.debugDescription)
        app.buttons["会话"].firstMatch.tap()
        XCTAssertTrue(hark.waitForExistence(timeout: 15), app.debugDescription)
        app.webViews.buttons["刷新"].tap()
        XCTAssertTrue(app.webViews.buttons["重试失败账号"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(hark.exists)
        XCTAssertFalse(muse.exists)
        app.buttons["账号"].firstMatch.tap()
        app.buttons["总览"].tap()
        XCTAssertFalse(unread.exists)
        app.buttons["返回"].tap()
        open("Hark A", in: app)
        assertFixtureState("已保留本账号登录态", in: app)
        XCTAssertEqual(app.buttons["← 账号"].value as? String, "有未读回复")
        returnToManager(app)
        select("Muse", whileShowing: "Hark", in: app)
        app.buttons["总览"].tap()
        XCTAssertTrue(unread.waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["返回"].tap()
        app.buttons["会话"].firstMatch.tap()
        XCTAssertTrue(muse.waitForExistence(timeout: 15), app.debugDescription)
        app.webViews.buttons["刷新"].tap()
        XCTAssertTrue(app.webViews.buttons["重试失败账号"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(muse.exists)
        muse.tap()
        assertFixtureState("已保留本账号登录态", in: app)
        let cleared = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value != %@", "有未读回复"), object: app.buttons["← 账号"])
        XCTAssertEqual(XCTWaiter.wait(for: [cleared], timeout: 5), .completed)
        returnToManager(app)
        app.buttons["账号"].firstMatch.tap()
        XCUIDevice.shared.press(.home)
        app.activate()
        app.buttons["总览"].tap()
        XCTAssertTrue(app.webViews.staticTexts["总览"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(unread.waitForExistence(timeout: 2))
    }

    @MainActor
    func testHarkUnreadUsesOriginalAccountRefresh() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["DIEHAO_SESSION_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["DIEHAO_HISTORY_FIXTURE"] = "online"
        app.launch()
        XCTAssertTrue(app.buttons["当前服务，Muse"].waitForExistence(timeout: 45), app.debugDescription)
        select("Hark", whileShowing: "Muse", in: app)
        open("Hark A", in: app)
        assertFixtureState("当前账号未登录", in: app)
        signIn(in: app)
        assertFixtureState("已保留本账号登录态", in: app)
        returnToManager(app)
        let row = app.webViews.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Hark A")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 12), app.debugDescription)
        let top = row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        top.press(forDuration: 0.05, thenDragTo: top.withOffset(CGVector(dx: 0, dy: 200)))
        let updated = app.webViews.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "未读检查 1/1")).firstMatch
        XCTAssertTrue(updated.waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["总览"].tap()
        let unread = app.webViews.staticTexts["未读回复"]
        XCTAssertTrue(unread.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(app.webViews.buttons["Hark A"].exists, app.debugDescription)
        app.buttons["返回"].tap()
        open("Hark A", in: app)
        assertFixtureState("已保留本账号登录态", in: app)
        returnToManager(app)
        app.buttons["总览"].tap()
        XCTAssertTrue(app.webViews.staticTexts["当前没有需要跟进的事项"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(unread.exists)
    }

    @MainActor
    func testNewConversationUsesReceiptAndReadOnlyReconciliation() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["DIEHAO_SESSION_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["DIEHAO_SEND_FIXTURE"] = "1"
        app.launch()
        XCTAssertTrue(app.buttons["当前服务，Muse"].waitForExistence(timeout: 30), app.debugDescription)

        open("Muse A", in: app)
        signIn(in: app)
        assertFixtureState("已保留本账号登录态", in: app)
        returnToManager(app)
        compose("Fixture Muse", account: "Muse A", in: app).doubleTap()
        assertFixtureState("已保留本账号登录态", in: app)
        XCTAssertEqual(app.staticTexts["session.fixture.destination"].label, "/thread/9473b732-2493-40c2-b2de-6e45a1813116")
        returnToManager(app)

        select("Hark", whileShowing: "Muse", in: app)
        open("Hark A", in: app)
        signIn(in: app)
        assertFixtureState("已保留本账号登录态", in: app)
        returnToManager(app)
        let send = compose("Fixture Hark", account: "Hark A", in: app)
        send.tap()
        let check = app.webViews.buttons["检查发送结果"]
        XCTAssertTrue(check.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(send.isEnabled)
        check.tap()
        XCTAssertTrue(check.waitForExistence(timeout: 10))
        XCTAssertFalse(send.isEnabled)
        check.tap()
        assertFixtureState("已保留本账号登录态", in: app)
        XCTAssertEqual(app.staticTexts["session.fixture.destination"].label, "/project/hark-fixture")
    }

    @MainActor
    func testQuotaSourcesAndApprovalFailureUseOriginalManager() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["DIEHAO_SESSION_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["DIEHAO_SERVICES_FIXTURE"] = "1"
        app.launch()
        XCTAssertTrue(app.buttons["当前服务，Muse"].waitForExistence(timeout: 30), app.debugDescription)
        open("Muse A", in: app)
        signIn(in: app)
        assertFixtureState("已保留本账号登录态", in: app)
        returnToManager(app)
        let web = app.webViews.firstMatch
        func openQuota(_ alias: String) {
            let detail = web.buttons["\(alias)详情"]
            let quota = web.buttons["账号额度"]
            XCTAssertTrue(detail.waitForExistence(timeout: 12), app.debugDescription)
            detail.tap()
            // The legacy page can ignore navigation while applying an account update.
            if !quota.waitForExistence(timeout: 4), detail.isHittable {
                detail.tap()
            }
            XCTAssertTrue(quota.waitForExistence(timeout: 12), app.debugDescription)
            quota.tap()
        }
        openQuota("Muse A")
        let refresh = web.buttons["刷新额度"]
        refresh.tap()
        XCTAssertTrue(web.staticTexts["额度已更新。"].waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(web.staticTexts["原生接口"].exists)
        XCTAssertTrue(web.staticTexts["27%"].exists)
        refresh.tap()
        XCTAssertTrue(web.staticTexts["额度未更新，请保留上次记录。"].waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(web.staticTexts["上次记录，待刷新"].exists)
        XCTAssertTrue(web.staticTexts["27%"].exists)
        app.buttons["manager-back"].tap()
        XCTAssertTrue(web.staticTexts["账号操作"].waitForExistence(timeout: 10), app.debugDescription)
        let approvalEntry = web.buttons["审批"]
        let approval = web.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "测试审批")).firstMatch
        approvalEntry.tap()
        if !approval.waitForExistence(timeout: 4), approvalEntry.isHittable {
            approvalEntry.tap()
        }
        XCTAssertTrue(approval.waitForExistence(timeout: 12), app.debugDescription)
        approval.tap()
        web.buttons["拒绝"].tap()
        let confirmation = web.buttons["拒绝"].firstMatch
        XCTAssertTrue(confirmation.waitForExistence(timeout: 10), app.debugDescription)
        confirmation.tap()
        let unknown = web.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "审批结果未知")).firstMatch
        XCTAssertTrue(unknown.waitForExistence(timeout: 12), app.debugDescription)
        web.buttons["刷新待审批"].tap()
        XCTAssertTrue(web.staticTexts["审批响应格式无法识别，请打开账号核对。"].waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["manager-back"].tap()
        app.buttons["返回"].tap()

        select("Hark", whileShowing: "Muse", in: app)
        open("Hark A", in: app)
        signIn(in: app)
        assertFixtureState("已保留本账号登录态", in: app)
        returnToManager(app)
        let row = web.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Hark A")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 12), app.debugDescription)
        let top = row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        top.press(forDuration: 0.05, thenDragTo: top.withOffset(CGVector(dx: 0, dy: 200)))
        let updated = web.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "额度 1/1")).firstMatch
        XCTAssertTrue(updated.waitForExistence(timeout: 12), app.debugDescription)
        openQuota("Hark A")
        XCTAssertTrue(web.staticTexts["网页"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(web.staticTexts["已同步"].exists)
    }

    @MainActor
    func testTaskMonitoringAndNotificationApprovalUseOriginalManager() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["DIEHAO_SESSION_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["DIEHAO_TASK_FIXTURE"] = "1"
        app.launch()
        XCTAssertTrue(app.buttons["当前服务，Muse"].waitForExistence(timeout: 30), app.debugDescription)
        open("Muse A", in: app)
        signIn(in: app)
        assertFixtureState("已保留本账号登录态", in: app)
        returnToManager(app)
        let web = app.webViews.firstMatch
        web.buttons["Muse A详情"].tap()
        web.buttons["任务与通知"].tap()
        let toggle = web.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "启用任务监测和通知")).firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(web.staticTexts["当前没有生成任务"].waitForExistence(timeout: 12), app.debugDescription)
        toggle.tap()
        let pending = web.staticTexts["等待审批"]
        XCTAssertTrue(web.staticTexts["2 项"].waitForExistence(timeout: 15), app.debugDescription)
        if !pending.waitForExistence(timeout: 3) {
            web.buttons["检查任务"].tap()
        }
        XCTAssertTrue(pending.waitForExistence(timeout: 15), app.debugDescription)
        app.buttons["manager-back"].tap()
        app.buttons["manager-back"].tap()
        let note = web.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "审批结果未知")).firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 14), app.debugDescription)
        XCTAssertFalse(note.label.contains("通知选择无效"))
        XCTAssertTrue(note.label.contains("通知审批已允许一次"))
        XCTAssertEqual(note.label.components(separatedBy: "通知审批已允许一次").count, 3)
        XCTAssertEqual(note.label.components(separatedBy: "审批结果未知").count, 2)

        select("Hark", whileShowing: "Muse", in: app)
        open("Hark A", in: app)
        signIn(in: app)
        assertFixtureState("已保留本账号登录态", in: app)
        returnToManager(app)
        web.buttons["Hark A详情"].tap()
        web.buttons["任务与通知"].tap()
        XCTAssertTrue(web.staticTexts["正在生成回复"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(web.staticTexts["原生接口"].exists)
        web.buttons["检查任务"].tap()
        XCTAssertTrue(web.staticTexts["暂时无法确认任务状态"].waitForExistence(timeout: 15), app.debugDescription)
    }

    @MainActor
    private func compose(_ text: String, account: String, in app: XCUIApplication) -> XCUIElement {
        let compose = app.buttons["新建对话"].firstMatch
        XCTAssertTrue(compose.waitForExistence(timeout: 12), app.debugDescription)
        compose.tap()
        let choices = app.webViews.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", account))
        XCTAssertTrue(choices.firstMatch.waitForExistence(timeout: 12), app.debugDescription)
        guard let choice = choices.allElementsBoundByIndex.first(where: \.isHittable) else {
            XCTFail("找不到可点击的发送账号。\(app.debugDescription)")
            return app.webViews.buttons["发送并打开"]
        }
        choice.tap()
        let input = app.webViews.textViews.firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 12), app.debugDescription)
        input.tap()
        input.typeText(text)
        // With the software keyboard open the fixed WebKit composer can report an
        // accessible frame under the keyboard. Close it before testing the send tap.
        app.webViews.staticTexts["今天想聊些什么？"].tap()
        let send = app.webViews.buttons["发送并打开"]
        XCTAssertTrue(send.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(send.isEnabled, app.debugDescription)
        return send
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
    private func signIn(in app: XCUIApplication) {
        let button = app.buttons["session.fixture.login"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND enabled == true AND hittable == true"), object: button)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 35), .completed, app.debugDescription)
        button.tap()
    }

    @MainActor
    private func assertFixtureState(_ text: String, in app: XCUIApplication) {
        let state = app.staticTexts["session.fixture.state"]
        let expected = NSPredicate(format: "label == %@", text)
        let observed = XCTNSPredicateExpectation(predicate: expected, object: state)
        XCTAssertEqual(XCTWaiter.wait(for: [observed], timeout: 35), .completed, app.debugDescription)
    }

    @MainActor
    private func returnToManager(_ app: XCUIApplication) {
        app.buttons["← 账号"].tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "manager-navigation-tabs").firstMatch
            .waitForExistence(timeout: 10))
    }

    @MainActor
    func testOriginalProxyAndDualDomainCookieRecovery() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["DIEHAO_SESSION_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["DIEHAO_CREDENTIALS_FIXTURE"] = "write"
        app.launch()

        let status = app.webViews.staticTexts.matching(NSPredicate(
            format: "label BEGINSWITH %@ OR label BEGINSWITH %@", "代理与双域 Cookie", "模拟器代理和 Cookie 自检失败"
        )).firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 95), app.debugDescription)
        XCTAssertEqual(status.label, "代理与双域 Cookie 验证通过")
        open("Muse A", in: app)
        assertFixtureState("已保留本账号登录态", in: app)
        returnToManager(app)
        open("Muse B", in: app)
        assertFixtureState("当前账号未登录", in: app)
        returnToManager(app)
        select("Hark", whileShowing: "Muse", in: app)
        open("Hark A", in: app)
        assertFixtureState("当前账号未登录", in: app)
        returnToManager(app)
        select("Muse", whileShowing: "Hark", in: app)
        open("Muse A", in: app)
        assertFixtureState("已保留本账号登录态", in: app)
        returnToManager(app)
        XCUIDevice.shared.press(.home)
        let backgrounded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.state == .runningBackground || app.state == .runningBackgroundSuspended
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [backgrounded], timeout: 12), .completed)
        app.terminate()

        app.launchEnvironment["DIEHAO_CREDENTIALS_FIXTURE"] = "read"
        app.launch()
        XCTAssertTrue(status.waitForExistence(timeout: 45), app.debugDescription)
        XCTAssertEqual(status.label, "代理与双域 Cookie 重启复验通过")
        app.buttons["管理"].tap()
        let pool = app.webViews.buttons["代理池"]
        XCTAssertTrue(pool.waitForExistence(timeout: 10), app.debugDescription)
        pool.tap()
        XCTAssertTrue(app.webViews.buttons["导入代理"].waitForExistence(timeout: 10), app.debugDescription)
    }

    @MainActor
    func testNativeMigratesTauriLocalStorageAndKeepsItAfterOfflineRestart() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["DIEHAO_SESSION_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["DIEHAO_HISTORY_FIXTURE"] = "offline"
        app.launchEnvironment["DIEHAO_LEGACY_CACHE_FIXTURE"] = "write"
        app.launch()
        XCTAssertTrue(app.staticTexts["旧会话测试缓存已写入"].waitForExistence(timeout: 40), app.debugDescription)

        func checkSessions() {
            let tab = app.buttons["会话"].firstMatch
            XCTAssertTrue(tab.waitForExistence(timeout: 20), app.debugDescription)
            tab.tap()
            func session(_ text: String) -> XCUIElement {
                app.buttons.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
            }
            XCTAssertTrue(session("旧 Tauri 会话缓存").waitForExistence(timeout: 45), app.debugDescription)
            XCTAssertTrue(session("Swift 现有缓存").exists)
            XCTAssertFalse(session("早期重复缓存").exists)
        }

        app.terminate()
        app.launchEnvironment["DIEHAO_LEGACY_CACHE_FIXTURE"] = "read"
        app.launch()
        checkSessions()

        app.terminate()
        app.launchEnvironment["DIEHAO_LEGACY_CACHE_FIXTURE"] = "clear"
        app.launch()
        XCTAssertTrue(app.staticTexts["旧会话测试缓存已清除"].waitForExistence(timeout: 40), app.debugDescription)
        checkSessions()
    }

    @MainActor
    func testNativeManagerEditsOriginalAccountFile() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["DIEHAO_SESSION_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["DIEHAO_NATIVE_MANAGER_FIXTURE"] = "1"
        app.launch()

        let detail = app.buttons["Muse A详情"]
        XCTAssertTrue(detail.waitForExistence(timeout: 45), app.debugDescription)
        XCTAssertEqual(app.webViews.count, 0)
        detail.tap()
        app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "备注、分组与时区")).firstMatch.tap()
        let alias = app.textFields["备注"]
        XCTAssertTrue(alias.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["account-editor-group"].firstMatch.exists)
        XCTAssertTrue(app.descendants(matching: .any)["account-editor-timezone"].firstMatch.exists)
        alias.tap()
        alias.typeText(" revised")
        let save = app.buttons["保存"]
        XCTAssertTrue(save.waitForExistence(timeout: 15), app.debugDescription)
        save.tap()
        XCTAssertTrue(app.staticTexts["Muse A revised"].waitForExistence(timeout: 15), app.debugDescription)

        app.terminate()
        app.launch()
        let revised = app.buttons["Muse A revised详情"]
        XCTAssertTrue(revised.waitForExistence(timeout: 45), app.debugDescription)
        XCTAssertTrue(app.buttons["Muse B详情"].exists)
        XCTAssertEqual(app.webViews.count, 0)
    }

    @MainActor
    func testNativeAccountRefreshProgressQuotaAndUnread() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["DIEHAO_SESSION_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["DIEHAO_NATIVE_MANAGER_FIXTURE"] = "1"
        app.launchEnvironment["DIEHAO_ACCOUNT_REFRESH_FIXTURE"] = "1"
        app.launch()

        let detail = app.buttons["Muse A详情"]
        XCTAssertTrue(detail.waitForExistence(timeout: 30))
        let progress = app.staticTexts["accounts.refresh.status"]
        XCTAssertEqual(progress.label, "下拉刷新")
        func pullToRefresh() {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.80))
            start.press(forDuration: 0.10, thenDragTo: end)
        }
        pullToRefresh()
        let running = XCTNSPredicateExpectation(predicate: NSPredicate(format:
            "label BEGINSWITH %@ AND label CONTAINS %@", "正在刷新", "额度 1/1"), object: progress)
        XCTAssertEqual(XCTWaiter.wait(for: [running], timeout: 10), .completed, progress.label)
        let partial = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let label = progress.label
            return label.hasPrefix("刷新完成，部分未成功") && label.contains("未读检查 0/1") &&
                label.contains("服务未返回可核验的计数")
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [partial], timeout: 35), .completed, progress.label)
        XCTAssertTrue(progress.label.contains("跳过 1"))

        detail.tap()
        let unread = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "刷新未读")).firstMatch
        XCTAssertTrue(unread.waitForExistence(timeout: 10))
        unread.tap()
        XCTAssertTrue(app.staticTexts["未读回复 3 条"].waitForExistence(timeout: 10))

        let quota = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "账号额度")).firstMatch
        quota.tap()
        let refresh = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "刷新额度")).firstMatch
        XCTAssertTrue(refresh.waitForExistence(timeout: 10))
        refresh.tap()
        XCTAssertTrue(app.staticTexts["额度已更新。"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["已用 27%"].exists)
        let syncStatus = app.descendants(matching: .any).matching(identifier: "account.quota.syncStatus").firstMatch
        XCTAssertTrue(syncStatus.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(syncStatus.value as? String, "已同步")
        refresh.tap()
        XCTAssertTrue(app.staticTexts["本次未观测到额度使用量。"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["已用 27%"].exists)
        let stale = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "上次记录，待刷新"),
            object: syncStatus)
        XCTAssertEqual(XCTWaiter.wait(for: [stale], timeout: 10), .completed, syncStatus.debugDescription)

        app.buttons["返回"].tap()
        app.buttons["返回"].tap()
        XCTAssertTrue(progress.waitForExistence(timeout: 10))
        pullToRefresh()
        let complete = XCTNSPredicateExpectation(predicate: NSPredicate(format:
            "label BEGINSWITH %@ AND label CONTAINS %@", "刷新完成 ·", "未读检查 1/1"), object: progress)
        XCTAssertEqual(XCTWaiter.wait(for: [complete], timeout: 15), .completed, progress.label)
    }

    @MainActor
    func testNativeNavigationAndSettings() {
        let app = XCUIApplication()
        app.launchEnvironment["DIEHAO_SESSION_FIXTURE"] = UUID().uuidString
        app.launch()
        XCTAssertTrue(app.buttons["Muse A详情"].waitForExistence(timeout: 30), app.debugDescription)
        app.buttons["管理"].tap()
        let network = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "网络设置")).firstMatch
        XCTAssertTrue(network.waitForExistence(timeout: 10), app.debugDescription)
        network.tap()
        let toggle = app.switches["强隔离模式"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["保存设置"].exists)
        app.buttons["返回"].tap()
        XCTAssertTrue(network.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(app.webViews.count, 0)
    }

    @MainActor
    func testNativeSearchReadsBothServicesWithoutOpeningSessionLists() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["DIEHAO_SESSION_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["DIEHAO_HISTORY_FIXTURE"] = "online"
        app.launchEnvironment["DIEHAO_SEARCH_FIXTURE"] = "1"
        app.launch()

        XCTAssertTrue(app.buttons["manager.open.Muse A"].waitForExistence(timeout: 30), app.debugDescription)
        select("Hark", whileShowing: "Muse", in: app)

        app.buttons["全局搜索"].tap()
        let query = app.textFields["全局搜索"]
        XCTAssertTrue(query.waitForExistence(timeout: 10), app.debugDescription)
        query.tap()
        query.typeText("a")
        for title in ["Muse 缓存会话", "Hark 缓存会话"] {
            let hit = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
            XCTAssertTrue(hit.waitForExistence(timeout: 15), app.debugDescription)
        }
        app.buttons["Hark A详情"].tap()
        let back = app.buttons["返回"]
        XCTAssertTrue(back.waitForExistence(timeout: 10), app.debugDescription)
        back.tap()
        XCTAssertTrue(query.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(query.value as? String, "a")
        app.buttons["取消搜索"].tap()
        XCTAssertTrue(app.buttons["manager.open.Hark A"].waitForExistence(timeout: 10), app.debugDescription)
    }

    @MainActor
    func testMuseStopOpensOnlyTheSelectedOfficialThread() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["DIEHAO_SESSION_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["DIEHAO_HISTORY_FIXTURE"] = "online"
        app.launchEnvironment["DIEHAO_SEARCH_FIXTURE"] = "1"
        app.launch()

        let muse = app.buttons["manager.open.Muse A"]
        XCTAssertTrue(muse.waitForExistence(timeout: 30), app.debugDescription)
        muse.tap()
        let store = app.staticTexts["session.fixture.store"]
        XCTAssertTrue(store.waitForExistence(timeout: 15), app.debugDescription)
        let museStore = store.label
        XCTAssertNotNil(UUID(uuidString: museStore))
        returnToManager(app)
        let otherMuse = app.buttons["manager.open.Muse B"]
        XCTAssertTrue(otherMuse.waitForExistence(timeout: 15), app.debugDescription)
        otherMuse.tap()
        XCTAssertTrue(store.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertNotNil(UUID(uuidString: store.label))
        XCTAssertNotEqual(store.label, museStore)
        returnToManager(app)
        app.buttons["全局搜索"].tap()
        let query = app.textFields["全局搜索"]
        XCTAssertTrue(query.waitForExistence(timeout: 10))
        query.tap()
        query.typeText("a")
        let hark = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Hark 缓存会话")).firstMatch
        XCTAssertTrue(hark.waitForExistence(timeout: 15), app.debugDescription)
        let stopEntries = app.buttons.matching(identifier: "在 Muse 停止生成")
        let stop = stopEntries.firstMatch
        XCTAssertTrue(stop.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(stopEntries.count, 1)
        if !stop.isHittable { app.swipeUp() }
        stop.tap()
        let alert = app.alerts["在 Muse 停止生成"]
        let context = alert.staticTexts.containing(NSPredicate(
            format: "label CONTAINS %@ AND label CONTAINS %@", "Muse A", "Muse 缓存会话"
        )).firstMatch
        XCTAssertTrue(context.exists)
        let destination = app.staticTexts["session.fixture.destination"]
        XCTAssertFalse(destination.exists)
        alert.buttons["返回"].tap()
        XCTAssertFalse(destination.exists)

        stop.tap()
        alert.buttons["打开该会话"].tap()
        XCTAssertTrue(destination.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(destination.label, "/thread/9473b732-2493-40c2-b2de-6e45a1813116")
        XCTAssertEqual(store.label, museStore)
    }

    @MainActor
    func testNativeComposerUsesReceiptAndReadOnlyReconciliation() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["DIEHAO_SESSION_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["DIEHAO_SEND_FIXTURE"] = "1"
        app.launch()

        func signInAndCompose(_ alias: String, text: String) -> XCUIElement {
            let row = app.buttons["manager.open.\(alias)"]
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true"), object: row)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 30), .completed, app.debugDescription)
            row.tap()
            signIn(in: app)
            assertFixtureState("已保留本账号登录态", in: app)
            returnToManager(app)
            let compose = app.buttons["新建对话"].firstMatch
            XCTAssertTrue(compose.waitForExistence(timeout: 12))
            compose.tap()
            let input = app.textViews["今天想聊些什么？"]
            XCTAssertTrue(input.waitForExistence(timeout: 10), app.debugDescription)
            input.tap()
            input.typeText(text)
            let send = app.buttons["发送并打开"]
            XCTAssertTrue(send.waitForExistence(timeout: 10), app.debugDescription)
            if !send.isHittable { app.swipeUp() }
            return send
        }

        signInAndCompose("Muse A", text: "Fixture Muse").tap()
        assertFixtureState("已保留本账号登录态", in: app)
        XCTAssertEqual(app.staticTexts["session.fixture.destination"].label, "/thread/9473b732-2493-40c2-b2de-6e45a1813116")
        returnToManager(app)

        select("Hark", whileShowing: "Muse", in: app)
        let send = signInAndCompose("Hark A", text: "Fixture Hark")
        send.tap()
        let check = app.buttons["检查发送结果"]
        XCTAssertTrue(check.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(send.exists)
        app.buttons["返回"].tap()
        app.buttons["新建对话"].firstMatch.tap()
        XCTAssertTrue(check.waitForExistence(timeout: 10), app.debugDescription)
        check.tap()
        XCTAssertTrue(check.waitForExistence(timeout: 10))
        check.tap()
        assertFixtureState("已保留本账号登录态", in: app)
        XCTAssertEqual(app.staticTexts["session.fixture.destination"].label, "/project/hark-fixture")
    }

    @MainActor
    func testNativeProxyAndDualDomainCookieRecovery() {
        let app = XCUIApplication()
        app.launchEnvironment["DIEHAO_SESSION_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["DIEHAO_CREDENTIALS_FIXTURE"] = "write"
        app.launch()
        let first = app.staticTexts["代理与双域 Cookie 验证通过"]
        XCTAssertTrue(first.waitForExistence(timeout: 95), app.debugDescription)
        let account = app.buttons["manager.open.Muse A"]
        XCTAssertTrue(account.waitForExistence(timeout: 10), app.debugDescription)
        account.tap()
        assertFixtureState("已保留本账号登录态", in: app)
        returnToManager(app)
        XCUIDevice.shared.press(.home)
        let backgrounded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.state == .runningBackground || app.state == .runningBackgroundSuspended
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [backgrounded], timeout: 12), .completed)
        app.terminate()
        app.launchEnvironment["DIEHAO_CREDENTIALS_FIXTURE"] = "read"
        app.launch()
        XCTAssertTrue(app.staticTexts["代理与双域 Cookie 重启复验通过"].waitForExistence(timeout: 60), app.debugDescription)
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
