import SwiftUI
import WebKit

@main
struct DiehaoManagerApp: App {
    var body: some Scene {
        WindowGroup {
            ManagerScreen().ignoresSafeArea()
        }
    }
}

struct ManagerScreen: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> ManagerController { ManagerController() }
    func updateUIViewController(_ controller: ManagerController, context: Context) {}
}

@MainActor
final class ManagerController: UIViewController, WKNavigationDelegate {
    private let glass = ManagerGlassNavigation()
    private var webView: WKWebView?
    private var snapshot: ManagerSnapshot?
    private lazy var bridge = ManagerMessageHandler(controller: self)
    private lazy var sessions = ManagerSessions(presenter: self, accountFile: accountFile) { [weak self] payload, spec, committed, notice in
        self?.applySession(payload, spec: spec, committed: committed, notice: notice)
    }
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
        guard let bundle = Bundle.main.url(forResource: "Assets", withExtension: nil) else {
            showError("缺少原版界面资源。")
            return
        }
        do {
            #if DEBUG && targetEnvironment(simulator) && DIEHAO_SESSION_TESTS
            if ProcessInfo.processInfo.environment["DIEHAO_SESSION_FIXTURE"].flatMap(UUID.init(uuidString:)) != nil,
               !FileManager.default.fileExists(atPath: accountFile.path) {
                for (provider, alias) in [("muse", "Muse A"), ("muse", "Muse B"), ("hark", "Hark A")] {
                    _ = try ManagerSnapshot.session(["kind": "add", "providerId": provider, "alias": alias], file: accountFile)
                }
            }
            #endif
            snapshot = try ManagerSnapshot.load(from: accountFile)
        } catch {
            showError("无法读取原版账号资料。资料未修改。")
            return
        }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(ManagerAssets(directory: bundle), forURLScheme: ManagerAssets.scheme)
        configuration.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: "diehaoManager")
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.navigationDelegate = self
        self.webView = webView
        pin(webView)
        pin(glass)
        webView.load(URLRequest(url: ManagerAssets.entry))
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
        let label = UILabel()
        label.text = message
        label.accessibilityIdentifier = "manager.host.error"
        label.textAlignment = .center
        label.numberOfLines = 0
        view.backgroundColor = .systemBackground
        pin(label)
    }

    private func applySession(_ payload: [String: Any]?, spec: IosAccountSessionSpec?, committed: Bool, notice: String?) {
        guard let previous = snapshot else { return }
        var current = payload.map(ManagerSnapshot.init(payload:)) ?? previous
        current.restoreTransientState(from: previous)
        if let spec { current.selectProvider(spec.providerId) }
        current.setSession(spec, committed: committed, notice: notice)
        snapshot = current
        guard payload != nil || spec == nil else { return }
        webView?.callAsyncJavaScript("globalThis.diehaoManagerEvent?.('manager-state-changed', snapshot)",
                                     arguments: ["snapshot": current.payload], in: nil, in: .page, completionHandler: nil)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.targetFrame?.isMainFrame == true && action.request.url == ManagerAssets.entry ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        showError("管理页资源加载失败（\((error as NSError).code)）。")
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        #if DEBUG
        // The first app command can be pending on WebKit when navigation finishes.
        Task { @MainActor [weak self, weak webView] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, let webView else { return }
            let hasPage = try? await webView.evaluateJavaScript("Boolean(document.querySelector('.iphone-shell'))") as? Bool
            if hasPage != true {
                let hasBridge = try? await webView.evaluateJavaScript("Boolean(window.webkit?.messageHandlers?.diehaoManager)") as? Bool
                self.showError(hasBridge == true ? "管理页脚本未完成启动。" : "管理页消息桥不可用。")
            }
        }
        #endif
    }

    fileprivate func request(_ message: WKScriptMessage, reply: (Any?, String?) -> Void) {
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
            reply(["ready": true], nil)
            return
        case "is_spike_build":
            reply(false, nil)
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
        case "switch_account", "add_account":
            do {
                if command == "switch_account" {
                    guard let provider = args["providerId"] as? String, let id = args["uuid"] as? String else {
                        throw SessionError(message: "账号或服务标识无效。")
                    }
                    try sessions.open(provider: provider, id: id)
                } else {
                    let result = try sessions.add(args)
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
    static let scheme = "diehao-manager"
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
            "Content-Security-Policy": "default-src 'none'; script-src diehao-manager:; style-src diehao-manager: 'unsafe-inline'; img-src diehao-manager: data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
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
