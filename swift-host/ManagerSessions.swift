import UIKit
import WebKit
import OSLog

@MainActor
final class ManagerSessions {
    private struct Account: Decodable {
        let providerId: String
        let providerName: String
        let uuid: String
        let alias: String
        let autoAlias: Bool
        let entryUrl: String
        let timezone: String?
        let language: String?
        let allowedHosts: [String]
        let proxy: AccountProxyConfig?
    }

    let accountFile: URL
    private let coordinator = AccountSessionCoordinator.shared
    private weak var presenter: UIViewController?
    private var nextSequence: Int64 = 0
    private var session: IosAccountSessionSpec?
    private var committed = false
    private let onUpdate: ([String: Any]?, IosAccountSessionSpec?, Bool, String?) -> Void
    private let onEvent: (String, [String: Any]) -> Void
    private let logger = Logger(subsystem: "com.ldjx.accountmanager", category: "manager-events")

    init(presenter: UIViewController, accountFile: URL,
         onUpdate: @escaping ([String: Any]?, IosAccountSessionSpec?, Bool, String?) -> Void,
         onEvent: @escaping (String, [String: Any]) -> Void) {
        self.presenter = presenter
        self.accountFile = accountFile
        self.onUpdate = onUpdate
        self.onEvent = onEvent
        coordinator.setEventChannel { [weak self] event in
            DispatchQueue.main.async { self?.receive(event) }
        }
    }

    func add(_ args: [String: Any]) throws -> [String: Any] {
        for key in ["cookieInput", "proxyEntryId"] where args[key] != nil && !(args[key] is NSNull) {
            throw SessionError(message: "此阶段支持打开原版网页登录。新增时导入 Cookie 或绑定代理池还未接入。")
        }
        var request = args
        request["kind"] = "add"
        let reply = try ManagerSnapshot.session(request, file: accountFile)
        guard let row = reply["spec"] as? [String: Any], let snapshot = reply["snapshot"] as? [String: Any] else {
            throw SessionError(message: "账号资料保存结果无效。")
        }
        try show(row)
        return snapshot
    }

    func open(provider: String, id: String) throws {
        let row = try ManagerSnapshot.session(["kind": "open", "providerId": provider, "uuid": id], file: accountFile)
        try show(row)
    }

    private func show(_ row: [String: Any]) throws {
        guard let presenter, presenter.viewIfLoaded?.window != nil, presenter.presentedViewController == nil else {
            throw SessionError(message: "请返回账号列表后再打开会话。")
        }
        let account = try JSONDecoder().decode(Account.self, from: JSONSerialization.data(withJSONObject: row))
        guard let identifier = UUID(uuidString: account.uuid) else {
            throw SessionError(message: "账号 UUID 无效。")
        }
        let expected = account.proxy ?? AccountProxyStore.directMarker
        if coordinator.accountProxyConfig(uuid: account.uuid) != expected {
            _ = coordinator.setAccountProxy(uuid: account.uuid, config: account.proxy)
        }
        let store = WKWebsiteDataStore(forIdentifier: identifier)
        if let reason = AccountProxyResolver.apply(uuid: account.uuid, to: store) {
            _ = coordinator.quarantine(uuid: account.uuid, reason: reason)
            throw SessionError(message: reason)
        }

        nextSequence += 1
        let spec = IosAccountSessionSpec(
            providerId: account.providerId, providerName: account.providerName, uuid: account.uuid,
            alias: account.alias, autoAlias: account.autoAlias, entryUrl: account.entryUrl,
            timezone: account.timezone, language: account.language, allowedHosts: account.allowedHosts,
            switchSeq: nextSequence, viewInstanceId: nextSequence, isColdStart: false
        )
        session = spec
        committed = false
        _ = coordinator.beginSession(spec)
        let controller = AccountWebViewController()
        #if DEBUG && targetEnvironment(simulator)
        if let fixture = ProcessInfo.processInfo.environment["DIEHAO_SESSION_FIXTURE"], UUID(uuidString: fixture) != nil {
            controller.useSessionFixture = true
        }
        #endif
        controller.bindSessionSpec(spec)
        presenter.present(controller, animated: true)
        onUpdate(nil, spec, false, nil)
    }

    private func receive(_ event: [String: Any]) {
        guard let kind = event["kind"] as? String else {
            logger.error("Session coordinator delivered an event without a kind")
            return
        }
        switch kind {
        case "taskReplyDetected":
            guard let provider = event["providerId"] as? String, let id = event["uuid"] as? String,
                  session?.providerId != provider || session?.uuid != id else { return }
            do {
                let payload = try ManagerSnapshot.session(["kind": kind, "providerId": provider, "uuid": id], file: accountFile)
                coordinator.setUnreadBadge(true)
                onUpdate(payload, session, committed, nil)
            } catch {
                logger.error("Unable to save a parked account unread event")
            }
            return
        case "updateProgress":
            var progress = event
            progress.removeValue(forKey: "kind")
            progress["total"] = progress["total"] ?? NSNull()
            progress["percent"] = progress["percent"] ?? NSNull()
            onEvent("update-progress", progress)
            return
        case "foregroundTaskCatchUp":
            // TaskWatcher already sweeps parked pages. The native history catch-up service is still pending.
            logger.debug("Native foreground history reconciliation is pending in the Swift host")
            return
        case "activityClosed", "sessionFailed", "pageCommitVisible", "identityDetected", "sessionLoggedOut":
            break
        default:
            logger.error("Session coordinator delivered an unsupported event")
            return
        }
        guard let spec = session,
              let sequence = (event["switchSeq"] as? NSNumber)?.int64Value,
              let instance = (event["viewInstanceId"] as? NSNumber)?.int64Value,
              sequence == spec.switchSeq, instance == spec.viewInstanceId else { return }
        if kind == "activityClosed" || kind == "sessionFailed" {
            session = nil
            committed = false
            onUpdate(nil, nil, false, event["reason"] as? String)
            return
        }
        guard event["providerId"] as? String == spec.providerId, event["uuid"] as? String == spec.uuid else { return }
        var request = event
        request["kind"] = kind == "pageCommitVisible" ? "commit" : kind
        do {
            let payload = try ManagerSnapshot.session(request, file: accountFile)
            if kind == "pageCommitVisible" { committed = true }
            if committed, let rows = payload["accounts"] as? [[String: Any]],
               let row = rows.first(where: { $0["uuid"] as? String == spec.uuid && $0["providerId"] as? String == spec.providerId }) {
                let title = "\(spec.providerName) · \(row["alias"] as? String ?? spec.alias)"
                if kind == "pageCommitVisible" {
                    coordinator.markCommittedAndReveal(switchSeq: spec.switchSeq, title: title)
                } else {
                    coordinator.currentViewController()?.updateCommittedTitle(switchSeq: sequence, viewInstanceId: instance, title: title)
                }
            }
            if let rows = payload["accounts"] as? [[String: Any]] {
                coordinator.setUnreadBadge(rows.contains { $0["hasUnreadReply"] as? Bool == true })
            }
            onUpdate(payload, spec, committed, nil)
        } catch {
            if kind == "pageCommitVisible" {
                nextSequence += 1
                coordinator.invalidateAndClose(nextSeq: nextSequence)?.closeAndFinishFromManager()
                session = nil
                committed = false
            }
            onUpdate(nil, session, committed, error.localizedDescription)
        }
    }
}
