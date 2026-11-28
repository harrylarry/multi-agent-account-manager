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
    private var catchUp: Task<Void, Never>?
    private var sending = Set<UUID>()
    #if DEBUG && targetEnvironment(simulator) && DIEHAO_SESSION_TESTS
    private var fixtureSendCounts: [String: Int] = [:]
    private var fixtureChecks = 0
    #endif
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

    private func query(
        _ request: [String: Any], provider: String, uuid: String
    ) async throws -> [String: Any] {
        #if DEBUG && targetEnvironment(simulator) && DIEHAO_SESSION_TESTS
        let env = ProcessInfo.processInfo.environment
        if env["DIEHAO_SESSION_FIXTURE"].flatMap(UUID.init(uuidString:)) != nil, env["DIEHAO_SEND_FIXTURE"] == "1" {
            let museThread = "9473b732-2493-40c2-b2de-6e45a1813116"
            switch request["kind"] as? String {
            case "sendConversation":
                fixtureSendCounts[provider, default: 0] += 1
                try await Task.sleep(for: .milliseconds(750))
                if provider == "muse", fixtureSendCounts[provider] == 1 {
                    return ["status": "CONFIRMED", "sessionId": museThread]
                }
                return ["status": "UNKNOWN", "sessionId": NSNull()]
            case "verifyConversation":
                fixtureChecks += 1
                if provider == "hark", fixtureSendCounts[provider] == 1, fixtureChecks == 2 {
                    return ["status": "CONFIRMED", "sessionId": "hark-fixture"]
                }
                return ["status": "UNKNOWN", "sessionId": NSNull()]
            case "verifyHarkThread":
                guard request["threadId"] as? String == "hark-fixture" else {
                    throw SessionError(message: "Hark 测试会话归属无效。")
                }
                return ["main": false]
            default:
                break
            }
        }
        if env["DIEHAO_SESSION_FIXTURE"].flatMap(UUID.init(uuidString:)) != nil,
           let fixture = env["DIEHAO_HISTORY_FIXTURE"] {
            switch request["kind"] as? String {
            case "history":
                return ["state": "history_completed", "completed": "fixture-completion-1"]
            case "unreadCount":
                return ["count": provider == "hark" ? 1 : 0]
            case "verifyHarkThread":
                guard request["threadId"] as? String == "hark-fixture" else {
                    throw SessionError(message: "该会话不在所选账号的项目列表中。")
                }
                return ["main": false]
            default:
                guard fixture == "online" else { throw SessionError(message: "模拟会话读取失败。") }
                let muse = provider == "muse"
                return ["items": [[
                    "id": muse ? "9473b732-2493-40c2-b2de-6e45a1813116" : "hark-fixture",
                    "title": muse ? "Muse 缓存会话" : "Hark 缓存会话",
                    "updatedAtMs": 1_700_000_000_000, "pinned": false, "archived": false,
                ]]]
            }
        }
        #endif
        let startedAt = ProcessInfo.processInfo.systemUptime
        let cookies: [[String]] = await withCheckedContinuation { continuation in
            var finished = false
            let finish: ([[String]]) -> Void = { pairs in
                guard !finished else { return }
                finished = true
                continuation.resume(returning: pairs)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + (provider == "muse" ? 15 : 10)) { finish([]) }
            AccountSessionCoordinator.readSessionCookies(provider: provider, uuid: uuid) { cookies in
                finish(cookies.map { [$0.name, $0.value] })
            }
        }
        try Task.checkCancellation()
        var timed = request
        timed["cookieElapsedMs"] = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1_000)
        let input = timed
        let file = accountFile
        let cancellation = QueryCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result {
                        try ManagerSnapshot.query(input, cookies: cookies, file: file, cancellation: cancellation)
                    })
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    private func queryRequest(kind: String, provider: String, uuid: String) throws -> [String: Any] {
        var request: [String: Any] = ["kind": "queryContext", "providerId": provider, "uuid": uuid]
        let response = try ManagerSnapshot.session(request, file: accountFile)
        guard let context = response["context"] as? String else { throw SessionError(message: "无法核对账号资料。") }
        request["kind"] = kind
        request["context"] = context
        return request
    }

    func sendConversation(provider: String, uuid: String, text: String, verify: Bool) async throws -> [String: Any] {
        guard let id = UUID(uuidString: uuid), session == nil else {
            throw SessionError(message: "请从账号管理页发送。")
        }
        guard sending.insert(id).inserted else { return ["status": "BUSY", "sessionId": NSNull()] }
        defer { sending.remove(id) }
        let kind = verify ? "verifyConversation" : "sendConversation"
        var request = try queryRequest(kind: kind, provider: provider, uuid: uuid)
        request["text"] = text
        return try await query(request, provider: provider, uuid: uuid)
    }

    func list(provider: String, uuid: String) async throws -> [[String: Any]] {
        let request = try queryRequest(kind: "list", provider: provider, uuid: uuid)
        let result = try await query(request, provider: provider, uuid: uuid)
        guard let items = result["items"] as? [[String: Any]] else {
            throw SessionError(message: "会话列表格式无效。")
        }
        return items
    }

    func refreshUnread(provider: String, uuid: String, timezone: String) async throws -> NSNumber {
        let sequence = nextSequence
        var request = try queryRequest(kind: "unreadCount", provider: provider, uuid: uuid)
        request["timezone"] = timezone
        let result = try await query(request, provider: provider, uuid: uuid)
        guard nextSequence == sequence, session?.uuid != uuid,
              let count = result["count"] as? NSNumber else {
            throw SessionError(message: "账号有变化，未读状态未更新。")
        }
        request["kind"] = "applyManualUnread"
        request["count"] = count
        let payload = try ManagerSnapshot.session(request, file: accountFile)
        updateUnreadBadge(from: payload)
        onUpdate(payload, session, committed, nil)
        return count
    }

    func cancelCatchUp() { catchUp?.cancel() }

    func openThread(provider: String, uuid: String, id: String) async throws {
        let sequence = nextSequence
        var request = try queryRequest(kind: "openThread", provider: provider, uuid: uuid)
        request["threadId"] = id
        if provider == "hark" {
            request["kind"] = "verifyHarkThread"
            let result = try await query(request, provider: provider, uuid: uuid)
            guard let main = result["main"] as? Bool else { throw SessionError(message: "Hark 会话归属未核验。") }
            request["kind"] = "openThread"
            request["main"] = main
        }
        guard nextSequence == sequence, session == nil, UIApplication.shared.applicationState == .active else {
            throw SessionError(message: "页面已切换，请重新选择会话。")
        }
        try show(ManagerSnapshot.session(request, file: accountFile))
    }

    private var canCatchUp: Bool {
        session == nil && UIApplication.shared.applicationState == .active && !ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    func updateUnreadBadge(from payload: [String: Any]) {
        let accounts = payload["accounts"] as? [[String: Any]] ?? []
        coordinator.setUnreadBadge(accounts.contains { $0["hasUnreadReply"] as? Bool == true })
    }

    private func beginCatchUp(_ targets: [[String: Any]]) {
        guard canCatchUp, !targets.isEmpty else { return }
        catchUp?.cancel()
        let sequence = nextSequence
        catchUp = Task { @MainActor [weak self] in
            guard let self else { return }
            for target in targets.prefix(8) {
                guard !Task.isCancelled, self.canCatchUp, self.nextSequence == sequence else { return }
                guard let uuid = target["uuid"] as? String,
                      let parked = target["parkedAtMs"] as? NSNumber, parked.int64Value > 0 else { continue }
                do {
                    var request = try self.queryRequest(kind: "history", provider: "muse", uuid: uuid)
                    request["parkedAtMs"] = parked
                    request["threadId"] = target["threadId"]
                    request["primary"] = target["primary"]
                    let observed = try await self.query(request, provider: "muse", uuid: uuid)
                    guard !Task.isCancelled, self.canCatchUp, self.nextSequence == sequence else { return }
                    request["kind"] = "applyUnread"
                    request["hasHistoryTarget"] = target["threadId"] != nil || target["primary"] as? Bool == true
                    request["observation"] = observed
                    let payload = try ManagerSnapshot.session(request, file: self.accountFile)
                    self.updateUnreadBadge(from: payload)
                    self.onUpdate(payload, nil, false, nil)
                } catch {
                    // A signed-out or changed account cannot accept a stale observation.
                    continue
                }
            }
        }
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

        catchUp?.cancel()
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
                updateUnreadBadge(from: payload)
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
            var targets = event["targets"] as? [[String: Any]] ?? []
            #if DEBUG && targetEnvironment(simulator) && DIEHAO_SESSION_TESTS
            let env = ProcessInfo.processInfo.environment
            if env["DIEHAO_SESSION_FIXTURE"].flatMap(UUID.init(uuidString:)) != nil, env["DIEHAO_HISTORY_FIXTURE"] != nil,
               let rows = try? ManagerSnapshot.load(from: accountFile).payload["accounts"] as? [[String: Any]],
               let account = rows.first(where: { $0["alias"] as? String == "Muse A" }),
               let uuid = account["uuid"] as? String {
                targets = [["uuid": uuid, "primary": true, "parkedAtMs": 1_700_000_000_000]]
            }
            #endif
            beginCatchUp(targets)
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
            updateUnreadBadge(from: payload)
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
