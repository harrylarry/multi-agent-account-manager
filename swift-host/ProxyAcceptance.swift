import Foundation
import Network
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
    static let failClosed = "DH-PROXY-FAIL-CLOSED-01"
    static let malformed = "DH-PROXY-INVALID-CONFIG-01"
    static let quota = "DH-PROXY-NATIVE-QUOTA-01"
    static let gateway = "DH-PROXY-GATEWAY-01"

    struct BindingFailure: Error {
        let code: DiagnosticCode
        init(_ code: DiagnosticCode) { self.code = code }

        var message: String {
            switch code {
            case .proxyAccountStoreUnreadable: return "无法读取账号资料"
            case .proxyAccountUnavailable: return "账号不可用或正在清理"
            case .proxyBindingMissing: return "未绑定代理"
            case .proxyBindingDisabled: return "账号代理已停用"
            case .proxyBindingInvalid: return "账号代理配置无效"
            case .proxyProtocolMismatch: return "绑定的协议不匹配"
            case .proxyCredentialUnavailable: return "代理认证口令不可用"
            default: return "无法应用代理配置"
            }
        }
    }

    struct PreparedBinding {
        let kind: AcceptanceProxyProtocol
        let config: AccountProxyConfig
        let route: ProxyConfiguration
    }

    static func plan(sessions: ManagerSessions, account: UUID, provider: String,
                     protocol expected: AcceptanceProxyProtocol, expectedIP: String?,
                     authorizeGateway: Bool = false, gatewayOnly: Bool = false) throws -> AcceptancePlan {
        guard !gatewayOnly || provider == "muse" else { throw AcceptanceEngineError.invalidCatalog }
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
        let independentFailClosed = AcceptanceCase(id: failClosed, feature: "DH-PROXY-DNS", issue: 41, version: 1, kind: .local,
            operation: { _ in .init(.unverified, .evidenceMissing) })
        let reject = AcceptanceCase(id: malformed, feature: "DH-PROXY-DNS", issue: 41, version: 1, kind: .local,
            operation: { context in await rejectInvalidConfiguration(context) })
        var cases = [check, transport, webView, independentDNS, independentFailClosed, reject]
        var authorized: Set<String> = [native, web]
        if provider == "muse" {
            let accountCheck = AcceptanceCase(id: "DH-PROXY-MUSE-ACCOUNT-01", feature: "DH-MUSE-AUTH", issue: 41,
                version: 1, kind: .local, dependencies: [binding], resources: resources,
                operation: { context in try await sessions.checkMuseAcceptanceAccount(account, context: context) })
            let readQuota = AcceptanceCase(id: quota, feature: "DH-QUOTA", issue: 41, version: 1, kind: .remoteRead,
                dependencies: [accountCheck.id], resources: resources, timeout: .seconds(65), operation: { context in
                    let config = try await bindingSpec(sessions, account: account, provider: provider, expected: expected).config
                    return try await sessions.readMuseAcceptanceQuota(account, context: context, requiredProxy: config)
                })
            let reachGateway = AcceptanceCase(id: gateway, feature: "DH-NOISE", issue: 41, version: 1, kind: .sideEffect,
                dependencies: [accountCheck.id], resources: resources, timeout: .seconds(40), operation: { context in
                    let config = try await bindingSpec(sessions, account: account, provider: provider, expected: expected).config
                    let ping = try await sessions.acceptanceMuseGateway(account, context: context, requiredProxy: config)
                    return ping ? .init(.pass) : .init(.fail, .assertion)
                })
            cases += [accountCheck, readQuota, reachGateway]
            authorized.insert(quota)
            if authorizeGateway { authorized.insert(gateway) }
        }
        return AcceptancePlan(scenario: expected.scenario, catalog: try AcceptanceCatalog(cases),
                              selected: gatewayOnly ? [gateway] : Set(cases.map(\.id)),
                              authorized: gatewayOnly ? authorized.intersection([gateway]) : authorized)
    }

    static func inspectBinding(in file: ManagerAccountFile, account: UUID, provider: String,
                               expected: AcceptanceProxyProtocol? = nil) throws -> PreparedBinding {
        let uuid = account.uuidString.lowercased()
        let stored: Any?
        do { stored = try file.storedSessionProxy(provider: provider, id: uuid) }
        catch { throw BindingFailure(.proxyAccountUnavailable) }
        guard let stored, !(stored is NSNull) else { throw BindingFailure(.proxyBindingMissing) }

        let route: [String: Any]?
        do { route = try ManagerAccountFile.sessionRoute(stored) }
        catch { throw BindingFailure(.proxyBindingInvalid) }
        guard let route else { throw BindingFailure(.proxyBindingDisabled) }
        guard let bytes = try? JSONSerialization.data(withJSONObject: route),
              let config = try? JSONDecoder().decode(AccountProxyConfig.self, from: bytes),
              let kind = AcceptanceProxyProtocol(rawValue: config.isSocks ? "socks5" : config.scheme.lowercased()) else {
            throw BindingFailure(.proxyBindingInvalid)
        }
        if let expected, kind != expected { throw BindingFailure(.proxyProtocolMismatch) }
        let (configuration, outcome) = AccountProxyApplier.buildConfiguration(cfg: config, uuid: uuid)
        guard let configuration, outcome.isApplied else {
            if case .missingCredential = outcome { throw BindingFailure(.proxyCredentialUnavailable) }
            throw BindingFailure(.proxyConfigurationUnsupported)
        }
        return PreparedBinding(kind: kind, config: config, route: configuration)
    }

    static func bindingFile(_ sessions: ManagerSessions) throws -> ManagerAccountFile {
        do { return try ManagerAccountFile.load(sessions.accountFile) }
        catch { throw BindingFailure(.proxyAccountStoreUnreadable) }
    }

    private static func bindingSpec(_ sessions: ManagerSessions, account: UUID, provider: String,
                                    expected: AcceptanceProxyProtocol) throws -> PreparedBinding {
        try inspectBinding(in: bindingFile(sessions), account: account, provider: provider, expected: expected)
    }

    private static func resolve(_ sessions: ManagerSessions, account: UUID, provider: String,
                                expected: AcceptanceProxyProtocol, context: AcceptanceContext) async throws -> AcceptanceVerdict {
        let probe = DiagnosticProbe(accountID: account, context: context)
        do {
            _ = try await probe.step(.proxyBinding, failureCode: { ($0 as? BindingFailure)?.code }) {
                try bindingSpec(sessions, account: account, provider: provider, expected: expected)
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
        let values = try await probe.step(.proxyReachability, validates: {
            guard let status = $0["status"] as? Int else { return false }
            return (200..<500).contains(status) && status != 407
        }) {
            try await sessions.measureAccountProxy(initial.route, provider: provider, uuid: uuid,
                                                   inspect: expectedIP != nil, probe: probe)
        }
        guard try bindingSpec(sessions, account: account, provider: provider, expected: expected).config == initial.config else {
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
        let binding = try bindingSpec(sessions, account: account, provider: provider, expected: expected).config
        let probe = DiagnosticProbe(accountID: account, context: context)
        let exit = try await ProxyWebExit().read(binding: binding, uuid: account.uuidString.lowercased())
        guard try bindingSpec(sessions, account: account, provider: provider, expected: expected).config == binding else {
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
