import Foundation
import WebKit

enum AcceptanceProxyProtocol: String, CaseIterable, Identifiable, Sendable {
    case http, https, socks5
    var id: String { rawValue }
    var scenario: AcceptanceScenario {
        switch self {
        case .http: return .proxyHTTP
        case .https: return .proxyHTTPS
        case .socks5: return .proxySOCKS5
        }
    }
}

@MainActor
enum ProxyAcceptance {
    static let binding = "DH-PROXY-BINDING-01"
    static let native = "DH-PROXY-NATIVE-EXIT-01"
    static let web = "DH-PROXY-WEBVIEW-EXIT-01"
    static let dns = "DH-PROXY-DNS-01"
    static let malformed = "DH-PROXY-INVALID-CONFIG-01"
    static let quota = "DH-PROXY-NATIVE-QUOTA-01"
    static let gateway = "DH-PROXY-GATEWAY-01"

    static func plan(sessions: ManagerSessions, account: UUID, provider: String,
                     protocol expected: AcceptanceProxyProtocol, expectedIP: String?,
                     authorizeGateway: Bool = false) throws -> AcceptancePlan {
        let resources: Set<AcceptanceResource> = [.account(account)]
        let check = AcceptanceCase(id: binding, feature: "DH-PROXY-DNS", issue: 41, version: 1, kind: .local,
            resources: resources, operation: { context in
                try await resolve(sessions, account: account, provider: provider, expected: expected, context: context)
            })
        let transport = AcceptanceCase(id: native, feature: "DH-PROXY-DNS", issue: 41, version: 1, kind: .remoteRead,
            dependencies: [binding], resources: resources, timeout: .seconds(22), operation: { context in
                try await verifyNative(sessions, account: account, provider: provider, expected: expected,
                                       expectedIP: expectedIP, context: context)
            })
        let webView = AcceptanceCase(id: web, feature: "DH-PROXY-DNS", issue: 41, version: 1, kind: .remoteRead,
            dependencies: [binding], resources: resources, timeout: .seconds(22), operation: { context in
                try await verifyWeb(sessions, account: account, provider: provider, expected: expected,
                                     expectedIP: expectedIP, context: context)
            })
        let independentDNS = AcceptanceCase(id: dns, feature: "DH-PROXY-DNS", issue: 41, version: 1, kind: .local,
            dependencies: [binding], operation: { _ in .init(.unverified, .evidenceMissing) })
        let reject = AcceptanceCase(id: malformed, feature: "DH-PROXY-DNS", issue: 41, version: 1, kind: .local,
            operation: { context in await rejectInvalidConfiguration(context) })
        var cases = [check, transport, webView, independentDNS, reject]
        var authorized: Set<String> = [native, web]
        if provider == "muse" {
            let accountCheck = AcceptanceCase(id: "DH-PROXY-MUSE-ACCOUNT-01", feature: "DH-MUSE-AUTH", issue: 41,
                version: 1, kind: .local, dependencies: [binding], resources: resources,
                operation: { context in try await sessions.checkMuseAcceptanceAccount(account, context: context) })
            let readQuota = AcceptanceCase(id: quota, feature: "DH-QUOTA", issue: 41, version: 1, kind: .remoteRead,
                dependencies: [accountCheck.id], resources: resources, timeout: .seconds(65), operation: { context in
                    let config = try await bindingSpec(sessions, account: account, provider: provider, expected: expected)
                    return try await sessions.readMuseAcceptanceQuota(account, context: context, requiredProxy: config)
                })
            let reachGateway = AcceptanceCase(id: gateway, feature: "DH-NOISE", issue: 41, version: 1, kind: .sideEffect,
                dependencies: [accountCheck.id], resources: resources, timeout: .seconds(40), operation: { context in
                    let config = try await bindingSpec(sessions, account: account, provider: provider, expected: expected)
                    let ping = try await sessions.acceptanceMuseGateway(account, context: context, requiredProxy: config)
                    return ping ? .init(.pass) : .init(.fail, .assertion)
                })
            cases += [accountCheck, readQuota, reachGateway]
            authorized.insert(quota)
            if authorizeGateway { authorized.insert(gateway) }
        }
        return AcceptancePlan(scenario: expected.scenario, catalog: try AcceptanceCatalog(cases),
                              selected: Set(cases.map(\.id)), authorized: authorized)
    }

    private static func bindingSpec(_ sessions: ManagerSessions, account: UUID, provider: String,
                                    expected: AcceptanceProxyProtocol) throws -> AccountProxyConfig {
        let file = try ManagerAccountFile.load(sessions.accountFile)
        let spec = try file.openSession(provider: provider, id: account.uuidString.lowercased())
        guard let raw = spec["proxy"] as? [String: Any] else { throw SessionError(message: "没有代理") }
        let binding = try JSONDecoder().decode(AccountProxyConfig.self, from: JSONSerialization.data(withJSONObject: raw))
        let scheme = binding.isSocks ? "socks5" : binding.scheme.lowercased()
        guard binding.enabled, scheme == expected.rawValue else { throw SessionError(message: "协议不匹配") }
        return binding
    }

    private static func resolve(_ sessions: ManagerSessions, account: UUID, provider: String,
                                expected: AcceptanceProxyProtocol, context: AcceptanceContext) async throws -> AcceptanceVerdict {
        let probe = DiagnosticProbe(accountID: account, context: context)
        do {
            _ = try await probe.step(.proxyBinding) {
                let binding = try bindingSpec(sessions, account: account, provider: provider, expected: expected)
                guard AccountProxyApplier.buildConfiguration(cfg: binding, uuid: account.uuidString.lowercased()).0 != nil else {
                    throw SessionError(message: "代理或凭据不可用")
                }
                return binding
            }
            return .init(.pass)
        } catch is CancellationError { throw CancellationError() }
        catch { return .init(.blocked, .prerequisite) }
    }

    private static func verifyNative(_ sessions: ManagerSessions, account: UUID, provider: String,
                                     expected: AcceptanceProxyProtocol, expectedIP: String?,
                                     context: AcceptanceContext) async throws -> AcceptanceVerdict {
        let probe = DiagnosticProbe(accountID: account, context: context)
        let uuid = account.uuidString.lowercased()
        let initial = try bindingSpec(sessions, account: account, provider: provider, expected: expected)
        guard let route = AccountProxyApplier.buildConfiguration(cfg: initial, uuid: uuid).0 else {
            return .init(.blocked, .prerequisite)
        }
        let values = try await probe.step(.proxyReachability, validates: {
            guard let status = $0["status"] as? Int else { return false }
            return (200..<500).contains(status) && status != 407
        }) {
            try await sessions.measureAccountProxy(route, provider: provider, uuid: uuid, inspect: expectedIP != nil)
        }
        guard try bindingSpec(sessions, account: account, provider: provider, expected: expected) == initial else {
            return .init(.unverified, .evidenceMissing)
        }
        let exit = (values["exit"] as? [String: Any])?["ip"] as? String
        let attestation = compareExit(exit, expectedIP: expectedIP, stage: .proxyExit, probe: probe)
        if attestation.outcome == .fail { return attestation }
        if let status = values["status"] as? Int, (200..<500).contains(status), status != 407 {
            return attestation
        }
        // A failed request alone supplies no independent evidence of blocked egress.
        return .init(.unverified, .evidenceMissing)
    }

    private static func verifyWeb(_ sessions: ManagerSessions, account: UUID, provider: String,
                                  expected: AcceptanceProxyProtocol, expectedIP: String?,
                                  context: AcceptanceContext) async throws -> AcceptanceVerdict {
        guard expectedIP != nil else { return .init(.unverified, .evidenceMissing) }
        let binding = try bindingSpec(sessions, account: account, provider: provider, expected: expected)
        let probe = DiagnosticProbe(accountID: account, context: context)
        let exit = try await ProxyWebExit().read(binding: binding, uuid: account.uuidString.lowercased())
        guard try bindingSpec(sessions, account: account, provider: provider, expected: expected) == binding else {
            return .init(.unverified, .evidenceMissing)
        }
        return compareExit(exit, expectedIP: expectedIP, stage: .proxyWebExit, probe: probe)
    }

    private static func compareExit(_ exit: String?, expectedIP: String?, stage: DiagnosticStage,
                                    probe: DiagnosticProbe) -> AcceptanceVerdict {
        guard let expectedIP, let exit else { return .init(.unverified, .evidenceMissing) }
        let matches = exit == expectedIP
        probe.record(stage, matches ? .succeeded : .failed, code: matches ? nil : .observationRejected)
        return matches ? .init(.pass) : .init(.fail, .assertion)
    }

    private static func rejectInvalidConfiguration(_ context: AcceptanceContext) -> AcceptanceVerdict {
        let cfg = AccountProxyConfig(scheme: "invalid", host: "proxy.invalid", port: 1, enabled: true)
        let rejected = AccountProxyApplier.buildConfiguration(cfg: cfg, password: nil).0 == nil
        DiagnosticProbe(accountID: nil, context: context).record(.proxyConfigurationRejection,
            rejected ? .succeeded : .failed, code: rejected ? nil : .observationRejected)
        return rejected ? .init(.pass) : .init(.fail, .assertion)
    }
}

// Uses WebKit's actual transport and the production proxy applier on a fresh,
// nonpersistent data store. Account cookies are never sent to the echo service.
@MainActor
private final class ProxyWebExit: NSObject, WKNavigationDelegate {
    private let url = URL(string: "https://api.ipquery.io/?format=json")
    private var webView: WKWebView?
    private var continuation: CheckedContinuation<String?, Never>?

    func read(binding: AccountProxyConfig, uuid: String) async throws -> String? {
        guard let url else { return nil }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        guard case .applied = AccountProxyApplier.apply(cfg: binding, uuid: uuid, to: configuration.websiteDataStore) else {
            return nil
        }
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = self
        webView = view
        let value = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                guard !Task.isCancelled else { finish(nil); return }
                view.load(URLRequest(url: url, timeoutInterval: 15))
                DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in self?.finish(nil) }
            }
        } onCancel: {
            Task { @MainActor in self.finish(nil) }
        }
        try Task.checkCancellation()
        return value
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let same = action.request.url == url && action.targetFrame?.isMainFrame == true
        decisionHandler(same ? .allow : .cancel)
        if !same { finish(nil) }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.evaluateJavaScript("document.body.innerText.slice(0,32768)") { [weak self] result, _ in
            let bytes = (result as? String).map { Data($0.utf8) }
            let object = bytes.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
            self?.finish(object.flatMap(ManagerProxyMeasurement.exitReport)?["ip"] as? String)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let http = response.response as? HTTPURLResponse
        let usable = response.isForMainFrame && response.response.url == url &&
            http.map { (200..<300).contains($0.statusCode) } == true && response.response.mimeType == "application/json"
        decisionHandler(usable ? .allow : .cancel)
        if !usable { finish(nil) }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish(nil) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(nil) }

    private func finish(_ value: String?) {
        guard let continuation else { return }
        self.continuation = nil
        webView?.stopLoading()
        webView = nil
        continuation.resume(returning: value)
    }
}
