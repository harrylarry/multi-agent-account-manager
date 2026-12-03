import SwiftUI
import WebKit
import MetricKit

@main
struct DiehaoManagerApp: App {
    @UIApplicationDelegateAdaptor(ManagerAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            ManagerScreen().ignoresSafeArea()
                    .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                        DiagnosticRecorder.shared.record(.active, .observed)
                    }
                    .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                        DiagnosticRecorder.shared.record(.background, .observed)
                    }
                    .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                        DiagnosticRecorder.shared.record(.memoryWarning, .observed)
                    }
        }
    }
}

@MainActor
private final class ManagerAppDelegate: NSObject, UIApplicationDelegate, MXMetricManagerSubscriber {
    func application(_ application: UIApplication, willFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        ApprovalNotificationDelegate.configure()
        DiagnosticRecorder.shared.record(.launch, .observed)
        MXMetricManager.shared.add(self)
        return true
    }

    nonisolated func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            if let count = payload.crashDiagnostics?.count, count > 0 {
                DiagnosticRecorder.shared.record(.crashDelivery, .observed, observedCount: count)
            }
            if let count = payload.hangDiagnostics?.count, count > 0 {
                DiagnosticRecorder.shared.record(.hangDelivery, .observed, observedCount: count)
            }
        }
    }
}

struct ManagerScreen: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> ManagerController { ManagerController() }
    func updateUIViewController(_ controller: ManagerController, context: Context) {}
}

@MainActor
final class ManagerController: UIViewController {
    private let glass = ManagerGlassNavigation()
    private var snapshot: ManagerSnapshot?
    private var nativeManager: NativeManager?
    private var startupError: UILabel?
    #if DIEHAO_ORIGINAL_MANAGER
    private var webView: WKWebView?
    private var startupCheck: Task<Void, Never>?
    private lazy var bridge = ManagerMessageHandler(controller: self)
    #endif
    private lazy var sessions = ManagerSessions(presenter: self, accountFile: accountFile, onUpdate: { [weak self] payload, spec, committed, notice in
        self?.applySession(payload, spec: spec, committed: committed, notice: notice)
    }, onEvent: { [weak self] name, payload in self?.publish(name, payload: payload) })
    private var accountFile: URL {
        #if DEBUG && targetEnvironment(simulator)
        if let fixture = ProcessInfo.processInfo.environment["DIEHAO_SESSION_FIXTURE"], let id = UUID(uuidString: fixture) {
            return URL.applicationSupportDirectory.appending(path: "ManagerTests/\(id.uuidString)/accounts.json")
        }
        #endif
        return ManagerSnapshot.accountFile
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        do {
            #if DEBUG && targetEnvironment(simulator) && DIEHAO_SESSION_TESTS
            if ProcessInfo.processInfo.environment["DIEHAO_SESSION_FIXTURE"].flatMap(UUID.init(uuidString:)) != nil,
               !FileManager.default.fileExists(atPath: accountFile.path) {
                try ManagerSnapshot.editFile(accountFile) { file in
                    for (provider, alias) in [("muse", "Muse A"), ("muse", "Muse B"), ("hark", "Hark A")] {
                        let id = try file.reserveAccount(provider: provider)
                        try file.addProfile(provider: provider, id: id, options: ["alias": alias], route: nil)
                        let env = ProcessInfo.processInfo.environment
                        if (env["DIEHAO_LEGACY_CACHE_FIXTURE"] == "write" && provider == "muse") ||
                            (env["DIEHAO_SEARCH_FIXTURE"] == "1" && alias != "Muse B") ||
                            (env["DIEHAO_ACCOUNT_REFRESH_FIXTURE"] == "1" && alias == "Muse A") {
                            let index = try file.index(provider: provider, id: id)
                            file.accounts[index]["authState"] = "authenticated"
                        }
                    }
                }
            }
            #endif
            let trace = DiagnosticTrace()
            trace.start(.readAccountSnapshot)
            do {
                snapshot = try ManagerSnapshot.load(from: accountFile)
                trace.finish(.succeeded)
            } catch {
                trace.finish(.failed, code: .snapshotUnavailable)
                throw error
            }
        } catch {
            showError("无法读取原版账号资料。资料未修改。")
            return
        }
        do {
            try sessions.migrateRetiredRoomData()
        } catch {
            snapshot?.setNotice("无法清理旧房间资料或迁移发送台账")
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let file = try ManagerAccountFile.load(self.accountFile)
                guard !file.pendingCleanup.isEmpty else { return }
                try await self.sessions.resumePendingCleanup()
                self.sessions.publishAccountChanges()
            } catch {
                self.snapshot?.setNotice(error.localizedDescription)
            }
        }
        #if DIEHAO_ORIGINAL_MANAGER
        if ProcessInfo.processInfo.environment["DIEHAO_NATIVE_MANAGER_FIXTURE"] == "1" {
            if let snapshot { showNativeManager(snapshot) }
            return
        }
        guard let bundle = Bundle.main.url(forResource: "Assets", withExtension: nil) else {
            showError("缺少原版界面资源。")
            return
        }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.setURLSchemeHandler(ManagerAssets(directory: bundle), forURLScheme: ManagerAssets.scheme)
        configuration.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: "diehaoManager")
        #if DEBUG && targetEnvironment(simulator) && DIEHAO_SESSION_TESTS
        if let action = ProcessInfo.processInfo.environment["DIEHAO_MANAGER_STORAGE_FIXTURE"],
           ["write", "read"].contains(action) {
            let operation = action == "write" ? "localStorage.setItem(key, 'saved');" : ""
            let script = """
                try {
                    const key = 'diehao.test.manager-cache';
                    \(operation)
                    const status = document.createElement('div');
                    status.textContent = localStorage.getItem(key) === 'saved' ? '管理页缓存已保留' : '管理页缓存缺失';
                    document.body.prepend(status);
                    if ('\(action)' === 'read') localStorage.removeItem(key);
                } catch {
                    document.body.prepend('管理页缓存不可用');
                }
                """
            configuration.userContentController.addUserScript(
                WKUserScript(source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        #endif
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.navigationDelegate = self
        self.webView = webView
        pin(webView)
        pin(glass)
        if let snapshot { sessions.updateUnreadBadge(from: snapshot.payload) }
        NotificationCenter.default.addObserver(self, selector: #selector(cancelForegroundHistory),
                                               name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(synchronizeForegroundQuota),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
        ApprovalNotificationDelegate.onAction = { [weak self] in
            self?.publish("approval-notification-action", payload: [:])
        }
        TaskWatcher.shared.start()
        webView.load(URLRequest(url: ManagerAssets.entry))
        #else
        if let snapshot { showNativeManager(snapshot) }
        #endif
    }

    private func showNativeManager(_ snapshot: ManagerSnapshot) {
        let manager = NativeManager(sessions: sessions)
        nativeManager = manager
        let host = UIHostingController(rootView: NativeManagerView(manager: manager).ignoresSafeArea())
        addChild(host)
        pin(host.view)
        host.didMove(toParent: self)
        pin(glass)
        manager.updateNavigation = { [weak self, weak manager] in
            guard let self, let manager else { return }
            self.glass.apply(ManagerGlassLayout(page: manager.glassPage, provider: manager.provider,
                composeEnabled: manager.visibleAccounts.contains(where: \.authenticated),
                backEnabled: !manager.busy, query: manager.query), events: nil)
        }
        glass.apply(ManagerGlassLayout(page: .accounts, provider: manager.provider, composeEnabled: false,
            backEnabled: true, query: ""), events: { [weak manager] in manager?.handleNavigation($0) })
        manager.apply(snapshot.payload, selectProvider: true)
        sessions.updateUnreadBadge(from: snapshot.payload)
        NotificationCenter.default.addObserver(self, selector: #selector(cancelForegroundHistory),
            name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(synchronizeForegroundQuota),
            name: UIApplication.didBecomeActiveNotification, object: nil)
        ApprovalNotificationDelegate.onAction = { [weak manager] in manager?.processApprovalActions() }
        TaskWatcher.shared.start()
        manager.foreground()
        #if DEBUG && targetEnvironment(simulator) && DIEHAO_SESSION_TESTS
        if ProcessInfo.processInfo.environment["DIEHAO_SESSION_FIXTURE"].flatMap(UUID.init(uuidString:)) != nil,
           let stage = ProcessInfo.processInfo.environment["DIEHAO_LEGACY_CACHE_FIXTURE"] {
            Task {
                if stage == "write" {
                    manager.fixtureStatus = await writeLegacyCacheFixture(manager) ? "旧会话测试缓存已写入" : "旧会话测试缓存写入失败"
                } else if stage == "clear" {
                    manager.fixtureStatus = await ManagerSessionCache.legacyFixture(nil) ? "旧会话测试缓存已清除" : "旧会话测试缓存清除失败"
                }
            }
        }
        if let fixture = ProcessInfo.processInfo.environment["DIEHAO_CREDENTIALS_FIXTURE"],
           ["write", "read"].contains(fixture) {
            Task {
                do { manager.fixtureStatus = try await ManagerCredentialsFixture.run(fixture, sessions: sessions) }
                catch { manager.fixtureStatus = "模拟器代理和 Cookie 自检失败 · " + error.localizedDescription }
            }
        }
        #endif
    }

    #if DEBUG && targetEnvironment(simulator) && DIEHAO_SESSION_TESTS
    private func writeLegacyCacheFixture(_ manager: NativeManager) async -> Bool {
        guard let a = manager.accounts.first(where: { $0.alias == "Muse A" }),
              let b = manager.accounts.first(where: { $0.alias == "Muse B" }),
              await ManagerSessionCache.legacyFixture(nil) else { return false }
        let cache = ManagerSessionCache(nextTo: accountFile)
        let id = "9473b732-2493-40c2-b2de-6e45a1813116"
        cache.replace(key: a.key, items: [["id": id, "title": "Swift 现有缓存"]])
        let keys: Set<String> = [a.key, b.key]
        await cache.migrateLegacy(eligible: { keys }, known: { keys })
        let rows: [[Any]] = [[a.key, ["items": [["id": id, "title": "早期重复缓存"]], "fetchedAt": 1_700_000_000_000]],
                             [b.key, ["items": [["id": id, "title": "旧 Tauri 会话缓存"]], "fetchedAt": 1_700_000_000_000]]]
        guard let data = try? JSONSerialization.data(withJSONObject: rows) else { return false }
        return await ManagerSessionCache.legacyFixture(String(decoding: data, as: UTF8.self))
    }
    #endif

    @objc private func synchronizeForegroundQuota() {
        if let nativeManager {
            nativeManager.foreground()
            return
        }
        sessions.triggerQuotaSync(force: false)
        publish("approval-notification-action", payload: [:])
    }

    @objc private func cancelForegroundHistory() {
        nativeManager?.background()
        sessions.cancelCatchUp()
        sessions.stopAutomaticTaskObservations()
        sessions.lanBackup.stop()
    }

    private func pin(_ child: UIView) {
        child.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(child)
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            child.topAnchor.constraint(equalTo: view.topAnchor),
            child.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func showError(_ message: String) {
        startupError?.removeFromSuperview()
        let label = UILabel()
        label.text = message
        label.accessibilityIdentifier = "manager.host.error"
        label.textAlignment = .center
        label.numberOfLines = 0
        label.backgroundColor = .systemBackground
        view.backgroundColor = .systemBackground
        pin(label)
        startupError = label
        #if (DEBUG || DIEHAO_DIAGNOSTICS) && !DIEHAO_ORIGINAL_MANAGER
        let diagnostics = UIButton(type: .system, primaryAction: UIAction(title: "日常故障诊断") { [weak self] _ in
            self?.present(UIHostingController(rootView: DiagnosticView()), animated: true)
        })
        diagnostics.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(diagnostics)
        NSLayoutConstraint.activate([
            diagnostics.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            diagnostics.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -32),
        ])
        #endif
    }

    private func applySession(_ payload: [String: Any]?, spec: IosAccountSessionSpec?, committed: Bool, notice: String?) {
        guard let previous = snapshot else { return }
        var current = payload.map(ManagerSnapshot.init(payload:)) ?? previous
        current.restoreTransientState(from: previous)
        if let spec { current.selectProvider(spec.providerId) }
        current.setSession(spec, committed: committed, notice: notice)
        snapshot = current
        nativeManager?.apply(current.payload)
        guard payload != nil || spec == nil else { return }
        publish("manager-state-changed", payload: current.payload)
    }

    private func publish(_ name: String, payload: Any) {
        if name == "proxy-pool-binding-changed", let count = payload as? Int {
            nativeManager?.notice = "\(count) 个账号的原代理池条目已变化。当前保留原账号代理配置。"
        }
#if DIEHAO_ORIGINAL_MANAGER
        webView?.callAsyncJavaScript("globalThis.diehaoManagerEvent?.(name, payload)",
                                     arguments: ["name": name, "payload": payload], in: nil, in: .page, completionHandler: nil)
        #endif
    }
}

#if DIEHAO_ORIGINAL_MANAGER
extension ManagerController: WKNavigationDelegate {

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.targetFrame?.isMainFrame == true && action.request.url == ManagerAssets.entry ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        startupCheck?.cancel()
        showError("管理页资源加载失败（\((error as NSError).code)）。")
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        self.webView(webView, didFailProvisionalNavigation: navigation, withError: error)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        #if DEBUG && targetEnvironment(simulator) && DIEHAO_SESSION_TESTS
        if let fixture = ProcessInfo.processInfo.environment["DIEHAO_CREDENTIALS_FIXTURE"],
           ["write", "read"].contains(fixture) {
            Task {
                let result: String
                do { result = try await ManagerCredentialsFixture.run(fixture, sessions: sessions) }
                catch { result = "模拟器代理和 Cookie 自检失败 · " + error.localizedDescription }
                webView.callAsyncJavaScript(
                    "const marker = document.createElement('div'); marker.textContent = result; document.body.prepend(marker);",
                    arguments: ["result": result], in: nil, in: .page, completionHandler: nil)
            }
        }
        #endif
        startupCheck?.cancel()
        startupCheck = Task { @MainActor [weak self, weak webView] in
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            guard let self, let webView else { return }
            let hasPage = try? await webView.evaluateJavaScript("Boolean(document.querySelector('.iphone-shell'))") as? Bool
            if !Task.isCancelled, hasPage != true {
                let hasBridge = try? await webView.evaluateJavaScript("Boolean(window.webkit?.messageHandlers?.diehaoManager)") as? Bool
                guard !Task.isCancelled else { return }
                self.showError(hasBridge == true ? "管理页脚本未完成启动。" : "管理页消息桥不可用。")
            }
        }
    }

    fileprivate func request(_ message: WKScriptMessage, reply: @escaping (Any?, String?) -> Void) {
        guard message.webView === webView, message.frameInfo.isMainFrame,
              webView?.url == ManagerAssets.entry,
              let data = message.body as? [String: Any],
              let command = data["command"] as? String,
              let args = data["args"] as? [String: Any],
              var snapshot else {
            reply(nil, "无效的管理页请求。")
            return
        }
        switch command {
        case "update_iphone_glass":
            guard let input = args["layout"], JSONSerialization.isValidJSONObject(input),
                  let json = try? JSONSerialization.data(withJSONObject: input),
                  let layout = try? JSONDecoder().decode(ManagerGlassLayout.self, from: json) else {
                reply(nil, "无法读取导航状态。")
                return
            }
            let events: (([String: String]) -> Void)? = (args["events"] as? Bool) == true ? { [weak self] event in
                self?.webView?.callAsyncJavaScript(
                    "globalThis.diehaoManagerNavigation?.(event)", arguments: ["event": event],
                    in: nil, in: .page, completionHandler: nil
                )
            } : nil
            view.layoutIfNeeded()
            glass.apply(layout, events: events)
            startupCheck?.cancel()
            startupError?.removeFromSuperview()
            startupError = nil
            reply(["ready": true], nil)
            return
        case "is_spike_build":
            reply(ManagerPlatform.isSpike, nil)
            return
        case "select_provider":
            guard let provider = args["providerId"] as? String, snapshot.providers.contains(provider) else {
                reply(nil, "未知服务。")
                return
            }
            snapshot.selectProvider(provider)
        case "set_modal_active":
            guard let active = args["active"] as? Bool else {
                reply(nil, "无效的弹窗状态。")
                return
            }
            snapshot.setModalActive(active)
        case "get_manager_state":
            break
        case "ios_network_preferences":
            let minutes = args["quotaMinutes"] as? Int
            guard minutes.map({ [0, 5, 15, 30].contains($0) }) != false else {
                reply(nil, "额度同步间隔无效。")
                return
            }
            reply(RecentAccountPages.networkPreferences(isolate: args["isolate"] as? Bool, quotaMinutes: minutes), nil)
            return
        case "dismiss_notice":
            snapshot.setNotice(nil)
        case "rename_account", "reorder_accounts", "delete_account_group", "resolve_uuid_conflict":
            do {
                try ManagerSnapshot.editFile(accountFile) { file in
                    let provider = args["providerId"] as? String ?? ""
                    switch command {
                    case "rename_account":
                        try file.edit(provider: provider, id: args["uuid"] as? String ?? "",
                                      alias: args["alias"] as? String ?? "", group: args["group"] as? String,
                                      timezone: args["timezone"] as? String, language: args["language"] as? String)
                    case "reorder_accounts":
                        guard let ids = args["uuids"] as? [String] else { throw SessionError(message: "排序列表无效。") }
                        try file.reorder(provider: provider, ids: ids)
                    case "delete_account_group":
                        try file.deleteGroup(provider: provider, name: args["group"] as? String ?? "")
                    default:
                        try file.resolveConflict(provider: args["keepProviderId"] as? String ?? "",
                                                 id: args["uuid"] as? String ?? "")
                    }
                }
                var next = try ManagerSnapshot.load(from: accountFile)
                next.restoreTransientState(from: snapshot)
                snapshot = next
            } catch {
                reply(nil, error.localizedDescription)
                return
            }
        case "remove_account":
            guard let provider = args["providerId"] as? String, let id = args["uuid"] as? String else {
                reply(nil, "账号或服务标识无效。")
                return
            }
            Task {
                do {
                    try await sessions.removeAccount(provider: provider, id: id)
                    var next = try ManagerSnapshot.load(from: accountFile)
                    if let previous = self.snapshot { next.restoreTransientState(from: previous) }
                    self.snapshot = next
                    sessions.updateUnreadBadge(from: next.payload)
                    reply(next.payload, nil)
                } catch { reply(nil, error.localizedDescription) }
            }
            return
        case "local_data_protection":
            do { reply(try ManagerPlatform.protectAccountFiles(accountFile), nil) }
            catch { reply(nil, error.localizedDescription) }
            return
        case "open_external_url", "open_official_site":
            let addresses = ["muse": "https://muse.ai/", "hark": "https://hark.com/"]
            let url = command == "open_official_site" ? addresses[args["providerId"] as? String ?? ""] : args["url"] as? String
            guard let url else { reply(nil, "无效的链接地址"); return }
            Task { @MainActor in
                do {
                    try await ManagerPlatform.openExternal(url)
                    if command == "open_official_site" { reply(self.snapshot?.payload, nil) }
                    else { reply(NSNull(), nil) }
                } catch { reply(nil, error.localizedDescription) }
            }
            return
        case "check_for_updates":
            Task {
                do {
                    let update = try await ManagerPlatform.checkUpdate()
                    reply(try JSONSerialization.jsonObject(with: JSONEncoder().encode(update)), nil)
                } catch { reply(nil, error.localizedDescription) }
            }
            return
        case "download_and_install_update":
            guard let request = args["request"] as? [String: Any],
                  let url = request["downloadUrl"] as? String, ManagerPlatform.updateURL(url) != nil else {
                reply(nil, "无效的更新包下载地址")
                return
            }
            reply(["status": "manual_install", "message": "请从发布页下载新版 IPA 并重新侧载"], nil)
            return
        case "trigger_quota_sync":
            sessions.triggerQuotaSync(force: args["force"] as? Bool ?? true)
        case "refresh_iphone_quotas":
            guard let provider = args["providerId"] as? String, snapshot.providers.contains(provider) else {
                reply(nil, "服务标识无效。")
                return
            }
            Task { @MainActor in
                do { reply(try await sessions.refreshPageQuotas(provider: provider, fresh: true), nil) }
                catch { reply(nil, error.localizedDescription) }
            }
            return
        case "muse_native_quota_probe", "muse_native_approvals_probe", "decide_muse_approval":
            guard let uuid = args["uuid"] as? String,
                  command == "decide_muse_approval" || args["providerId"] as? String == "muse" else {
                reply(nil, "需要 Muse 账号。")
                return
            }
            Task { @MainActor in
                do {
                    switch command {
                    case "muse_native_quota_probe":
                        reply(try await sessions.nativeQuota(uuid: uuid), nil)
                    case "muse_native_approvals_probe":
                        reply(try await sessions.approvals(uuid: uuid), nil)
                    default:
                        guard let request = args["request"] as? [String: Any] else {
                            throw SessionError(message: "审批选择无效。")
                        }
                        try await sessions.decideApproval(uuid: uuid, decision: request)
                        reply(NSNull(), nil)
                    }
                } catch {
                    reply(nil, error.localizedDescription)
                }
            }
            return
        case "stop_foreground_task_watch":
            sessions.stopAutomaticTaskObservations()
            reply(NSNull(), nil)
            return
        case "process_approval_notification_actions":
            Task { @MainActor in
                let messages = await sessions.processApprovalNotificationActions()
                if !messages.isEmpty { self.snapshot?.setNotice(messages.joined(separator: " · ")) }
                reply(messages, nil)
            }
            return
        case "observe_account_tasks":
            guard let provider = args["providerId"] as? String, snapshot.providers.contains(provider),
                  let uuid = args["uuid"] as? String, let timezone = args["timezone"] as? String else {
                reply(nil, "账号或时区无效。")
                return
            }
            let tier = args["tier"] as? String ?? "watch"
            let automatic = args["automatic"] as? Bool ?? false
            Task { @MainActor in
                do { reply(try await sessions.observeTasks(provider: provider, uuid: uuid, timezone: timezone, tier: tier, automatic: automatic), nil) }
                catch { reply(nil, error.localizedDescription) }
            }
            return
        case "set_account_task_notifications":
            guard let provider = args["providerId"] as? String, snapshot.providers.contains(provider),
                  let uuid = args["uuid"] as? String, let enabled = args["enabled"] as? Bool else {
                reply(nil, "任务通知设置无效。")
                return
            }
            Task { @MainActor in
                do {
                    let payload = try await sessions.setTaskNotifications(provider: provider, uuid: uuid, enabled: enabled)
                    if let previous = self.snapshot {
                        var current = ManagerSnapshot(payload: payload)
                        current.restoreTransientState(from: previous)
                        self.snapshot = current
                    }
                    reply(self.snapshot?.payload, nil)
                } catch {
                    reply(nil, error.localizedDescription)
                }
            }
            return
        case "refresh_account_unread":
            guard let provider = args["providerId"] as? String, snapshot.providers.contains(provider),
                  let uuid = args["uuid"] as? String, let timezone = args["timezone"] as? String else {
                reply(nil, "账号或时区无效。")
                return
            }
            Task { @MainActor in
                do {
                    reply(try await sessions.refreshUnread(provider: provider, uuid: uuid, timezone: timezone), nil)
                } catch {
                    reply(nil, error.localizedDescription)
                }
            }
            return
        case "send_new_muse_conversation", "check_new_muse_conversation", "send_new_hark_conversation":
            guard let uuid = args["uuid"] as? String, let text = args["text"] as? String else {
                reply(nil, "账号或首条消息无效。")
                return
            }
            let provider = command == "send_new_hark_conversation" ? "hark" : "muse"
            let verify = command == "check_new_muse_conversation" || (provider == "hark" && args["verify"] as? Bool == true)
            Task { @MainActor in
                do {
                    reply(try await sessions.sendConversation(provider: provider, uuid: uuid, text: text, verify: verify), nil)
                } catch {
                    reply(nil, error.localizedDescription)
                }
            }
            return
        case "hark_recover_replies":
            guard let uuid = args["uuid"] as? String else { reply(nil, "账号标识无效"); return }
            Task {
                do { reply(try await sessions.harkRecovery(uuid: uuid, timezone: args["timezone"] as? String ?? "UTC"), nil) }
                catch { reply(nil, error.localizedDescription) }
            }
            return
        case "list_hark_thread_artifacts", "list_muse_thread_artifacts":
            guard let uuid = args["uuid"] as? String, let thread = args["threadId"] as? String else {
                reply(nil, "账号或会话标识无效。")
                return
            }
            Task {
                do { reply(try await sessions.threadArtifacts(provider: command.contains("_muse_") ? "muse" : "hark",
                    uuid: uuid, thread: thread), nil) }
                catch { reply(nil, error.localizedDescription) }
            }
            return
        case "list_muse_sessions", "list_hark_sessions", "open_muse_thread", "open_hark_thread":
            guard let uuid = args["uuid"] as? String else {
                reply(nil, "账号标识无效。")
                return
            }
            let provider = command.contains("_muse_") ? "muse" : "hark"
            Task { @MainActor in
                do {
                    if command.hasPrefix("list_") {
                        reply(try await sessions.list(provider: provider, uuid: uuid), nil)
                    } else {
                        guard let id = args["threadId"] as? String else { throw SessionError(message: "会话标识无效。") }
                        try await sessions.openThread(provider: provider, uuid: uuid, id: id)
                        reply(self.snapshot?.payload, nil)
                    }
                } catch {
                    reply(nil, error.localizedDescription)
                }
            }
            return
        case "manage_lan_backup":
            Task { @MainActor in
                do {
                    switch args["action"] as? String {
                    case "start":
                        guard let password = args["input"] as? String else { throw SessionError(message: "请输入备份口令") }
                        reply(try await sessions.startLanBackup(password: password), nil)
                    case "stop":
                        sessions.lanBackup.stop()
                        reply(NSNull(), nil)
                    case "scan":
                        reply(["code": try await ManagerLanBackup.scan()], nil)
                    case "receive":
                        guard let code = args["input"] as? String else { throw SessionError(message: "请扫描或填写配对码") }
                        reply(["encrypted": try await ManagerLanBackup.receive(code)], nil)
                    default:
                        throw SessionError(message: "局域网备份操作无效")
                    }
                } catch { reply(nil, error.localizedDescription) }
            }
            return
        case "export_account_backup", "preview_account_backup", "restore_account_backup":
            guard let password = args["password"] as? String else {
                reply(nil, "备份口令无效")
                return
            }
            Task { @MainActor in
                do {
                    if command == "export_account_backup" {
                        reply(try await sessions.exportBackup(password: password,
                            includeGroups: args["includeGroups"] as? Bool ?? true,
                            includeProxyEndpoints: args["includeProxyEndpoints"] as? Bool ?? false,
                            includeCredentials: args["includeCredentials"] as? Bool ?? false,
                            expiryDays: args["expiryDays"] as? Int ?? 0), nil)
                        return
                    }
                    guard let encrypted = args["encrypted"] as? String else {
                        throw SessionError(message: "请先选择备份文件")
                    }
                    if command == "preview_account_backup" {
                        reply(try await sessions.backupPreview(encrypted: encrypted, password: password), nil)
                    } else {
                        guard let checksum = args["previewChecksum"] as? String else {
                            throw SessionError(message: "请先预览备份")
                        }
                        let payload = try await sessions.restoreBackup(encrypted: encrypted, password: password,
                            checksum: checksum, overwrite: args["overwrite"] as? Bool == true,
                            confirmedCredentials: args["confirmedCredentials"] as? Bool == true)
                        var next = ManagerSnapshot(payload: payload)
                        if let previous = self.snapshot { next.restoreTransientState(from: previous) }
                        self.snapshot = next
                        reply(next.payload, nil)
                    }
                } catch { reply(nil, error.localizedDescription) }
            }
            return
        case "manage_proxy_pool", "apply_proxy_pool_entry", "proxy_pool_entry_credentials",
             "measure_proxy_pool_entry", "measure_account_proxy", "muse_native_get_account_proxy",
             "muse_native_set_account_proxy", "muse_native_clear_account_proxy",
             "preview_account_cookies", "inspect_account_cookies", "transfer_account_cookies":
            Task {
                do { reply(try await sessions.credentials(command, args: args), nil) }
                catch { reply(nil, error.localizedDescription) }
            }
            return
        case "switch_account", "add_account":
            Task {
                do {
                    if command == "switch_account" {
                        guard let provider = args["providerId"] as? String, let id = args["uuid"] as? String else {
                            throw SessionError(message: "账号或服务标识无效。")
                        }
                        try sessions.open(provider: provider, id: id)
                    } else {
                        let result = try await sessions.add(args)
                        if let current = self.snapshot {
                            var added = ManagerSnapshot(payload: result)
                            added.restoreTransientState(from: current)
                            self.snapshot = added
                        }
                    }
                    reply(self.snapshot?.payload, nil)
                } catch {
                    reply(nil, error.localizedDescription)
                }
            }
            return
        default:
            reply(nil, "这个入口的原版服务尚未接入 Swift 宿主。")
            return
        }
        self.snapshot = snapshot
        reply(snapshot.payload, nil)
    }
}

@MainActor
private final class ManagerMessageHandler: NSObject, WKScriptMessageHandlerWithReply {
    weak var controller: ManagerController?

    init(controller: ManagerController) { self.controller = controller }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let controller else { replyHandler(nil, "管理页已关闭。"); return }
        controller.request(message, reply: replyHandler)
    }
}

private final class ManagerAssets: NSObject, WKURLSchemeHandler {
    // iOS Tauri and Swift share the same storage origin when signed into the same container.
    static let scheme = "tauri"
    static let entry = URL(string: "\(scheme)://localhost/index.html")!
    private let directory: URL
    private let directoryPrefix: String

    init(directory: URL) {
        self.directory = directory.resolvingSymlinksInPath().standardizedFileURL
        let path = self.directory.path
        directoryPrefix = path.hasSuffix("/") ? path : path + "/"
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, url.scheme == Self.scheme, url.host == "localhost",
              url.user == nil, url.password == nil, url.port == nil,
              url.query == nil, (task.request.httpMethod ?? "GET") == "GET" else {
            task.didFailWithError(URLError(.resourceUnavailable))
            return
        }
        let resource = directory.appending(path: String(url.path.dropFirst())).resolvingSymlinksInPath().standardizedFileURL
        let contentTypes = [
            "html": "text/html; charset=utf-8", "css": "text/css; charset=utf-8",
            "js": "text/javascript; charset=utf-8", "svg": "image/svg+xml",
            "png": "image/png", "webp": "image/webp", "ico": "image/x-icon",
        ]
        guard resource.path.hasPrefix(directoryPrefix), let type = contentTypes[resource.pathExtension],
              let bytes = try? Data(contentsOf: resource) else {
            task.didFailWithError(URLError(.resourceUnavailable))
            return
        }
        let headers = [
            "Content-Type": type,
            "Content-Security-Policy": "default-src 'none'; script-src \(Self.scheme):; style-src \(Self.scheme): 'unsafe-inline'; img-src \(Self.scheme): data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
        ]
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers) else {
            task.didFailWithError(URLError(.badServerResponse))
            return
        }
        task.didReceive(response)
        task.didReceive(bytes)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

#endif
