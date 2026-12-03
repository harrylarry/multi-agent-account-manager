import CryptoKit
import UIKit
import WebKit
import OSLog
import UserNotifications
import Security
import Network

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

    nonisolated static func resolvedTimezone(_ account: String?, requested: String? = nil,
                                             device: TimeZone = .autoupdatingCurrent) -> String {
        account ?? requested ?? device.identifier
    }

    let accountFile: URL
    private lazy var sendLedger = ManagerSendLedger(accountFile: accountFile)
    let lanBackup = ManagerLanBackup()
    private let coordinator = AccountSessionCoordinator.shared
    private weak var presenter: UIViewController?
    private var nextSequence: Int64 = 0
    private var session: IosAccountSessionSpec?
    private var committed = false
    private var catchUp: Task<Void, Never>?
    private var sending = Set<UUID>()
    private var fingerprintRun: QueryCancellation?
    private var approvalDecisions = Set<UUID>()
    private var drainingApprovalActions = false
    private var taskObservations: [String: (id: UUID, automatic: Bool, task: Task<[String: Any], Error>)] = [:]
    #if DEBUG && targetEnvironment(simulator) && DIEHAO_SESSION_TESTS
    private var fixtureNotificationsQueued = Set<String>()
    private var fixtureHarkChecks = 0
    #endif
    var proxyPoolUpdating = false
    private var profileWork = Set<String>()
    private var quotaProfiles = Set<String>()
    private var accountQueries: [String: [UUID: QueryCancellation]] = [:]
    private var quotaBatchRunning = false
    private var lastQuotaSync: TimeInterval?
    private var quotaRequests: [String: Task<[String: Any], Error>] = [:]
    #if DEBUG && targetEnvironment(simulator) && DIEHAO_SESSION_TESTS
    private var fixtureQuotaReads = 0
    private var fixtureApprovalReads = 0
    private var fixtureUnreadReads = 0
    #endif
    #if DEBUG && targetEnvironment(simulator) && DIEHAO_SESSION_TESTS
    private var fixtureSendCounts: [String: Int] = [:]
    private var fixtureChecks = 0
    #endif
    private let onUpdate: ([String: Any]?, IosAccountSessionSpec?, Bool, String?) -> Void
    private let onEvent: (String, Any) -> Void
    private let logger = Logger(subsystem: "com.ldjx.accountmanager", category: "manager-events")

    init(presenter: UIViewController, accountFile: URL,
         onUpdate: @escaping ([String: Any]?, IosAccountSessionSpec?, Bool, String?) -> Void,
         onEvent: @escaping (String, Any) -> Void) {
        self.presenter = presenter
        self.accountFile = accountFile
        self.onUpdate = onUpdate
        self.onEvent = onEvent
        coordinator.setEventChannel { [weak self] event in
            DispatchQueue.main.async { self?.receive(event) }
        }
    }

    func add(_ args: [String: Any]) async throws -> [String: Any] {
        guard let provider = args["providerId"] as? String else {
            throw SessionError(message: "服务标识无效。")
        }
        let raw = args["cookieInput"] as? String ?? ""
        let cookies = raw.isEmpty ? [] : try parsedCookies(provider: provider, raw: raw)
        _ = try ManagerAccountFile.cleanTimezone(args["timezone"] as? String ?? "")
        _ = try ManagerAccountFile.cleanLanguage(args["language"] as? String ?? "")
        _ = try ManagerAccountFile.cleanGroup(args["group"] as? String ?? "")
        let entryID = try (args["proxyEntryId"] as? String).flatMap { entry -> String? in
            if entry.isEmpty { return nil }
            guard let uuid = UUID(uuidString: entry) else { throw SessionError(message: "代理标识无效。") }
            return uuid.uuidString.lowercased()
        }
        let uuid = try ManagerSnapshot.editFile(accountFile) { file in
            if let entryID { _ = try self.proxyForNewAccount(entryID, file: file) }
            return try file.reserveAccount(provider: provider)
        }
        try beginProfileWork(uuid)
        defer { endProfileWork(uuid) }
        let reply: (spec: [String: Any], snapshot: [String: Any])
        var savedSecret = false
        let reference = "proxy-\(uuid)"
        do {
            if !cookies.isEmpty {
                let written = try await cookieProfile(["uuid": uuid, "provider": provider, "cookies": cookies])
                guard written["count"] as? Int == cookies.count else {
                    throw SessionError(message: "未能核对 Cookie 写入，账号未创建")
                }
            }
            try Task.checkCancellation()
            reply = try ManagerSnapshot.editFile(accountFile) { file in
                var route: [String: Any]?
                if let entryID {
                    let proxy = try self.proxyForNewAccount(entryID, file: file)
                    var binding: [String: Any] = ["uri": proxy.address, "enabled": true, "poolEntryId": entryID]
                    if let name = proxy.username, let password = proxy.password {
                        guard try ManagerKeychain.get(reference) == nil else {
                            throw SessionError(message: "代理凭据标识已占用")
                        }
                        try ManagerKeychain.set(reference, password)
                        savedSecret = true
                        binding["username"] = name
                        binding["credentialRef"] = reference
                    }
                    route = binding
                }
                try file.addProfile(provider: provider, id: uuid, options: args, route: route)
                return (try file.openSession(provider: provider, id: uuid), file.snapshot())
            }
        } catch {
            // The persisted reservation lets startup retry cleanup after interruption.
            endProfileWork(uuid)
            if savedSecret { try? ManagerKeychain.delete(reference) }
            try? await resumePendingCleanup()
            throw error
        }
        endProfileWork(uuid)
        do { try show(reply.spec) }
        catch {
            onUpdate(reply.snapshot, session, committed, error.localizedDescription)
            throw error
        }
        return reply.snapshot
    }

    private func proxyForNewAccount(_ id: String, file: ManagerAccountFile) throws -> ManagerProxyEndpoint {
        guard !file.accounts.contains(where: { ($0["proxy"] as? [String: Any])?["poolEntryId"] as? String == id }) else {
            throw SessionError(message: "该池条目已绑定另一个账号，请选择其他代理")
        }
        let proxy = try ManagerProxyPool.load().selected(id, restored: file.storedProxyPool)
        guard (proxy.username != nil) == (proxy.password != nil) else {
            throw SessionError(message: "该代理池条目缺少凭据")
        }
        return proxy
    }

    func requireIdleProfile(_ uuid: String) throws {
        if profileWork.contains(uuid) || quotaProfiles.contains(uuid) {
            throw SessionError(message: "该账号正在同步额度或处理 Cookie，请稍后重试。")
        }
    }

    func beginProfileWork(_ uuid: String) throws {
        try requireIdleProfile(uuid)
        profileWork.insert(uuid)
    }

    func endProfileWork(_ uuid: String) {
        profileWork.remove(uuid)
    }

    func migrateRetiredRoomData() throws {
        let ledgerUnavailable = sendLedger.unavailable
        try ManagerPlatform.removeRetiredRoomData(beside: accountFile)
        guard !ledgerUnavailable else {
            throw SessionError(message: "发送台账无法读取或迁移，已阻止新发送")
        }
    }

    func cancelAccountWork(_ uuid: String) {
        if let queries = accountQueries[uuid] {
            for cancellation in queries.values { cancellation.cancel() }
        }
        taskObservations[uuid]?.task.cancel()
        quotaRequests[uuid]?.cancel()
    }

    func measureAccountProxy(_ route: ProxyConfiguration, provider: String, uuid: String,
                             inspect: Bool = false, probe: DiagnosticProbe? = nil) async throws -> [String: Any] {
        let token = UUID()
        let cancellation = QueryCancellation()
        accountQueries[uuid, default: [:]][token] = cancellation
        defer { accountQueries[uuid]?[token] = nil }
        let evidence = probe ?? DiagnosticProbe(accountID: UUID(uuidString: uuid))
        return try await ManagerProxyMeasurement.run(route: route, provider: provider, inspect: inspect,
                                                     cancellation: cancellation, probe: evidence)
    }

    func proxyPoolChanged(missing: Int) {
        onEvent("proxy-pool-binding-changed", missing)
    }

    func shareBackup(_ encrypted: String) async throws -> Bool {
        guard let presenter, presenter.viewIfLoaded?.window != nil, presenter.presentedViewController == nil else {
            throw SessionError(message: "无法打开备份分享")
        }
        let file = FileManager.default.temporaryDirectory.appending(path: "diehao-\(UUID().uuidString.prefix(8)).maambackup")
        try Data(encrypted.utf8).write(to: file, options: [.atomic, .completeFileProtection])
        defer { try? FileManager.default.removeItem(at: file) }
        return try await withCheckedThrowingContinuation { continuation in
            let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
            if let popover = sheet.popoverPresentationController {
                popover.sourceView = presenter.view
                popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
            }
            sheet.completionWithItemsHandler = { _, shared, _, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: shared) }
            }
            presenter.present(sheet, animated: true)
        }
    }

    var isManagerIdleForBackup: Bool {
        session == nil && !quotaBatchRunning && profileWork.isEmpty
    }

    func removeAccount(provider: String, id: String) async throws {
        guard let uuid = UUID(uuidString: id)?.uuidString.lowercased(),
              !coordinator.isUuidActive(uuid) else {
            throw SessionError(message: "请关闭该账号会话后重试。")
        }
        try requireIdleProfile(uuid)
        cancelAccountWork(uuid)
        try ManagerSnapshot.editFile(accountFile) { try $0.stageRemoval(provider: provider, id: uuid) }
        try await resumePendingCleanup()
    }

    func resumePendingCleanup() async throws {
        let file = try ManagerAccountFile.load(accountFile)
        let ids = Set(file.pendingCleanup.compactMap { $0["uuid"] })
        for id in ids.sorted() where file.canClean(id) {
            guard let uuid = UUID(uuidString: id), !coordinator.isUuidActive(id),
                  !profileWork.contains(id), !quotaProfiles.contains(id) else { continue }
            profileWork.insert(id)
            defer { profileWork.remove(id) }
            RecentAccountPages.discardProfile(id)
            TaskWatcher.shared.forget(uuid: id)
            AccountProxyStore.remove(uuid: id)
            let store = DataStoreRegistry.store(for: uuid)
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {
                    continuation.resume()
                }
            }
            DataStoreRegistry.remove(id)
            for reference in ["proxy-\(id)", "proxy-restore-\(id)"] {
                let key: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: AccountProxyKeychain.service, kSecAttrAccount as String: reference]
                let result = SecItemDelete(key as CFDictionary)
                guard result == errSecSuccess || result == errSecItemNotFound else {
                    throw SessionError(message: "钥匙串清理尚未完成，下次启动会重试。")
                }
            }
            try ManagerSnapshot.editFile(accountFile) { $0.finishRemoval(id: id) }
        }
    }

    func publishAccountChanges() {
        if let snapshot = try? ManagerSnapshot.load(from: accountFile) {
            onUpdate(snapshot.payload, session, committed, nil)
        }
    }

    func open(provider: String, id: String) throws {
        let row = try ManagerAccountFile.load(accountFile).openSession(provider: provider, id: id)
        try show(row)
    }

    private func query(
        _ request: [String: Any], provider: String, uuid: String, probe: DiagnosticProbe? = nil,
        requiredProxy: AccountProxyConfig? = nil
    ) async throws -> [String: Any] {
        #if DEBUG && targetEnvironment(simulator) && DIEHAO_SESSION_TESTS
        let env = ProcessInfo.processInfo.environment
        if env["DIEHAO_SESSION_FIXTURE"].flatMap(UUID.init(uuidString:)) != nil,
           env["DIEHAO_ACCOUNT_REFRESH_FIXTURE"] == "1" {
            switch request["kind"] as? String {
            case "nativeQuota":
                fixtureQuotaReads += 1
                if fixtureQuotaReads == 3 {
                    return ["ok": false, "quota": NSNull(), "error": "额度查询超时。"]
                }
                let quota = MuseQuota.flight(#"1:{"success":true,"result":{"subscription":{"usage":{"percentUsed":27}}}}"#)
                return ["ok": true, "quota": quota as Any? ?? NSNull()]
            case "unreadCount":
                fixtureUnreadReads += 1
                try await Task.sleep(for: .seconds(6))
                let data = fixtureUnreadReads == 1 ? #"{"ok":false,"count":0}"# : #"{"ok":true,"result":{"unread_count":3}}"#
                return ["count": try MuseAccountReader.parseUnreadCount(Data(data.utf8))]
            case "observeTasks":
                return ["activity": "idle", "completed": [], "tier": "idle", "pending": NSNull()]
            default:
                break
            }
        }
        if usesTaskFixture {
            switch request["kind"] as? String {
            case "observeTasks":
                if provider == "muse" {
                    let snapshot = try ManagerSnapshot.load(from: accountFile).payload
                    let accounts = snapshot["accounts"] as? [[String: Any]] ?? []
                    guard accounts.contains(where: { $0["uuid"] as? String == uuid && $0["taskNotifications"] as? Bool == true }) else {
                        return ["activity": "idle", "completed": [], "tier": "watch", "pending": NSNull()]
                    }
                    let now = Int64(Date().timeIntervalSince1970 * 1_000)
                    let items: [[String: Any]] = [("fixture-notification", "deny"), ("fixture-once", "allow_once")].map { id, decision in
                        ["id": id, "kind": "tool", "displayName": "任务测试审批", "status": "pending",
                         "expiresAtMs": now + 600_000, "requestedAtMs": now, "sessionScopeId": "fixture-scope",
                         "choices": [["decision": decision], ["decision": "allow_always", "scope": "entity"]]]
                    }
                    return ["activity": "approval", "completed": ["fixture-complete"], "tier": "watch", "pending": items]
                }
                fixtureHarkChecks += 1
                return ["activity": fixtureHarkChecks == 1 ? "working" as Any : NSNull(), "completed": [],
                    "tier": "watch", "pending": NSNull()]
            case "decideApproval":
                guard let choice = request["decision"] as? [String: Any],
                      choice["sessionScopeId"] as? String == "fixture-scope",
                      choice["permanentConfirmed"] as? Bool == false else {
                    throw SessionError(message: "通知选择无效。")
                }
                switch (choice["approvalId"] as? String, choice["decision"] as? String) {
                case ("fixture-once", "allow_once"): return [:]
                case ("fixture-late-once", "allow_once"): return [:]
                case ("fixture-notification", "deny"):
                    ApprovalNotificationDelegate.enqueue(action: ApprovalNotificationDelegate.allow,
                        category: "diehao.approval.allow", info: ["uuid": uuid, "approvalId": "fixture-late-once",
                            "sessionScopeId": "fixture-scope", "expiresAtMs": Int64(Date.now.timeIntervalSince1970 * 1_000) + 60_000])
                    throw SessionError(message: "审批结果未知，请打开会话核对")
                default: throw SessionError(message: "通知选择无效。")
                }
            default:
                break
            }
        }
        if usesServiceFixture {
            switch request["kind"] as? String {
            case "nativeQuota":
                fixtureQuotaReads += 1
                if fixtureQuotaReads > 1 {
                    return ["ok": false, "quota": NSNull(), "diag": [], "error": "额度查询超时。"]
                }
                return ["ok": true, "diag": [], "error": NSNull(), "quota": [
                    "tier": "Muse Fixture", "percentUsed": 27, "usageObserved": true, "window": "week",
                    "state": "ok", "resetsAtMs": 0, "source": "native", "actionId": NSNull(),
                ]]
            case "listApprovals":
                fixtureApprovalReads += 1
                if fixtureApprovalReads == 3 {
                    return ["result": ["ok": false, "phase": "schema", "count": 0, "items": []], "count": NSNull()]
                }
                let deadline = Int64(Date().addingTimeInterval(600).timeIntervalSince1970 * 1000)
                return ["result": ["ok": true, "phase": "ready", "status": 200, "count": 1, "items": [[
                    "id": "approval-fixture", "kind": "tool", "displayName": "测试审批",
                    "status": "pending", "expiresAtMs": deadline, "sessionScopeId": "fixture-session",
                    "requestedAtMs": deadline - 600_000, "choices": [["decision": "deny"]],
                ]]], "count": 1]
            case "decideApproval":
                throw SessionError(message: "审批结果未知，请打开会话核对")
            default:
                break
            }
        }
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
        let key = uuid.lowercased()
        guard !profileWork.contains(key) else { throw SessionError(message: "该账号正在处理 Cookie。") }
        let id = UUID()
        let cancellation = QueryCancellation()
        accountQueries[key, default: [:]][id] = cancellation
        defer { accountQueries[key]?[id] = nil }
        let startedAt = ProcessInfo.processInfo.systemUptime
        let cookieStage: DiagnosticStage = provider == "hark" ? .harkCookies : .sessionCookies
        probe?.record(cookieStage, .started)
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
        if Task.isCancelled { probe?.record(cookieStage, .cancelled) }
        else if cookies.isEmpty { probe?.record(cookieStage, .failed, code: .observationRejected) }
        else { probe?.record(cookieStage, .succeeded) }
        try Task.checkCancellation()
        var timed = request
        timed["cookieElapsedMs"] = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1_000)
        let readKinds = provider == "hark" ?
            ["list", "unreadCount", "verifyHarkThread", "harkArtifacts", "harkRecovery", "harkDiagnostic", "harkLiveAcceptance", "harkOutageAcceptance", "observeTasks"] :
            ["list", "unreadCount", "museArtifacts", "history", "listApprovals", "decideApproval", "observeTasks", "nativeQuota", "museDiagnostic", "museSyncAcceptance"]
        if let kind = timed["kind"] as? String, readKinds.contains(kind) {
            try Task.checkCancellation()
            guard !cancellation.isCancelled else { throw SessionError(message: "会话读取已停止。") }
            let file = try ManagerAccountFile.load(accountFile)
            let index = try file.index(provider: provider, id: uuid)
            let notifications = file.accounts[index]["taskNotifications"] as? Bool == true
            if kind == "observeTasks", timed["automatic"] as? Bool == true, !notifications {
                throw SessionError(message: "自动任务检测暂缓")
            }
            let spec = try file.openSession(provider: provider, id: uuid)
            let account = try JSONDecoder().decode(Account.self, from: JSONSerialization.data(withJSONObject: spec))
            if let requiredProxy, account.proxy != requiredProxy {
                throw SessionError(message: "验收代理绑定已变更，查询已停止。")
            }
            let initial = try queryRequest(kind: kind, provider: provider, uuid: uuid)
            guard let context = request["context"] as? String, initial["context"] as? String == context else {
                throw SessionError(message: "账号设置有变化，会话读取已停止。")
            }
            let budgets: [String: TimeInterval] = ["unreadCount": 20, "harkArtifacts": 30,
                "harkRecovery": 44, "harkDiagnostic": 44, "observeTasks": 32, "history": 18, "listApprovals": 60,
                "decideApproval": 60, "nativeQuota": 60, "harkLiveAcceptance": 125, "harkOutageAcceptance": 125, "museSyncAcceptance": 110]
            let budget = budgets[kind] ?? (provider == "muse" ? 35 : 25)
            let timeout = budget - (ProcessInfo.processInfo.systemUptime - startedAt)
            guard timeout > 0 else { throw SessionError(message: "会话读取超时。") }
            let result: [String: Any]
            if provider == "hark" {
                let timezone = Self.resolvedTimezone(account.timezone, requested: timed["timezone"] as? String)
                let reader = try HarkAccountReader(timezone: timezone, cookies: cookies, proxy: account.proxy,
                                                   uuid: uuid, timeout: timeout)
                result = try await reader.response(kind: kind, thread: timed["threadId"] as? String,
                    tier: timed["tier"] as? String, cancellation: cancellation, probe: probe)
            } else {
                if kind == "listApprovals", cookies.isEmpty {
                    return MuseAccountReader.approvalFailure("no_cookies", error: "该账号还没有 muse.ai 登录态")
                }
                if kind == "observeTasks", cookies.isEmpty {
                    return ["activity": NSNull(), "pending": NSNull(), "completed": [String](), "tier": timed["tier"] as? String ?? "watch"]
                }
                if kind == "nativeQuota", cookies.isEmpty {
                    return ["ok": false, "quota": NSNull(), "diag": [String](), "error": "该账号没有 Muse 登录态。"]
                }
                let reader = try MuseAccountReader(cookies: cookies, proxy: account.proxy, uuid: uuid, timeout: timeout)
                switch kind {
                case "list":
                    let data = try await reader.query(path: "/api/session/list", cancellation: cancellation)
                    result = ["items": try MuseAccountReader.sessions(data)]
                case "unreadCount":
                    result = ["count": try await reader.unreadCount(cancellation: cancellation)]
                case "history":
                    let thread = (timed["threadId"] as? String).flatMap(UUID.init(uuidString:))
                    guard let parkedAt = timed["parkedAtMs"] as? UInt64, parkedAt > 0 else {
                        throw SessionError(message: "前台历史时间无效。")
                    }
                    result = try await reader.foregroundHistory(thread: thread, primary: timed["primary"] as? Bool == true,
                        parkedAt: parkedAt, cancellation: cancellation)
                case "listApprovals":
                    result = try await reader.approvals(cancellation: cancellation)
                case "nativeQuota":
                    result = try await DiagnosticProbe.step(probe, .quotaResponse, validates: {
                        Self.nativeQuotaVerdict($0).outcome == .pass
                    }) {
                        try await reader.quota(cancellation: cancellation)
                    }
                case "museDiagnostic":
                    result = try await reader.diagnostic(cancellation: cancellation, probe: probe)
                case "museSyncAcceptance":
                    guard probe?.context != nil, let parkedAt = timed["parkedAtMs"] as? UInt64 else {
                        throw SessionError(message: "同步验收前置条件不足。")
                    }
                    result = try await reader.syncAcceptance(thread: (timed["threadId"] as? String).flatMap(UUID.init(uuidString:)),
                                                             parkedAt: parkedAt, cancellation: cancellation, probe: probe)
                case "decideApproval":
                    guard let raw = timed["decision"] as? [String: Any] else {
                        throw SessionError(message: "审批选择或标识无效")
                    }
                    let decision = try JSONDecoder().decode(MuseApprovals.Decision.self, from: JSONSerialization.data(withJSONObject: raw))
                    let routing = try file.routingIdentity(provider: provider, id: uuid)
                    try await reader.decide(decision, cancellation: cancellation) { confirmed in
                        try ManagerSnapshot.editFile(self.accountFile) { current in
                            try current.recordApproval(id: uuid, context: routing, approval: decision.approvalId, confirm: confirmed)
                        }
                    }
                    return [:]
                case "observeTasks":
                    let tier = timed["tier"] as? String ?? "watch"
                    let windows = ["idle": 5, "watch": 5, "live": 18]
                    guard let seconds = windows[tier] else { throw SessionError(message: "任务监听档位无效") }
                    if notifications {
                        let approvals = try MuseAccountReader(cookies: cookies, proxy: account.proxy, uuid: uuid, timeout: timeout)
                        async let activity = reader.watch(seconds: seconds, cancellation: cancellation)
                        async let pending = approvals.approvals(cancellation: cancellation)
                        let (status, completed) = try await activity
                        let report = (try await pending)["result"] as? [String: Any]
                        let items = report?["ok"] as? Bool == true ? report?["items"] : nil
                        result = ["activity": status as Any? ?? NSNull(), "completed": completed,
                                  "pending": items ?? NSNull(), "tier": tier]
                    } else {
                        let (status, completed) = try await reader.watch(seconds: seconds, cancellation: cancellation)
                        result = ["activity": status as Any? ?? NSNull(), "completed": completed, "pending": NSNull(), "tier": tier]
                    }
                default:
                    guard let thread = (timed["threadId"] as? String).flatMap(UUID.init(uuidString:)) else {
                        throw SessionError(message: "会话标识无效")
                    }
                    let data = try await reader.query(path: "/api/artifacts", cancellation: cancellation)
                    result = try MuseAccountReader.artifacts(data, thread: thread)
                }
            }
            let current = try queryRequest(kind: kind, provider: provider, uuid: uuid)
            guard !cancellation.isCancelled, current["context"] as? String == context else {
                throw SessionError(message: "账号设置有变化，会话读取已停止。")
            }
            return result
        }
        guard let kind = timed["kind"] as? String, ["sendConversation", "verifyConversation"].contains(kind),
              let body = timed["text"] as? String else { throw SessionError(message: "会话操作无效。") }
        let file = try ManagerAccountFile.load(accountFile)
        let routing = try file.authenticatedRouting(provider: provider, id: uuid)
        guard Self.routingDigest(routing) == request["context"] as? String else {
            throw SessionError(message: "账号设置有变化，操作已停止。")
        }
        let spec = try file.openSession(provider: provider, id: uuid)
        let account = try JSONDecoder().decode(Account.self, from: JSONSerialization.data(withJSONObject: spec))
        return await performSend(provider: provider, id: account.uuid, timezone: Self.resolvedTimezone(account.timezone),
            proxy: account.proxy, cookies: cookies, text: body, verify: kind == "verifyConversation",
            routing: routing, cancellation: cancellation, elapsed: ProcessInfo.processInfo.systemUptime - startedAt)
    }

    private func queryRequest(kind: String, provider: String, uuid: String) throws -> [String: Any] {
        let file = try ManagerAccountFile.load(accountFile)
        let context = try file.authenticatedRouting(provider: provider, id: uuid)
        return ["kind": kind, "providerId": provider, "uuid": uuid, "context": Self.routingDigest(context)]
    }

    private static func routingDigest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func performSend(provider: String, id: String, timezone: String, proxy: AccountProxyConfig?,
                             cookies: [[String]], text raw: String, verify: Bool, routing: Data,
                             cancellation: QueryCancellation, elapsed: TimeInterval,
                             kind requestedKind: ManagerSendLedger.Kind? = nil,
                             acceptance: AcceptanceContext? = nil) async -> [String: Any] {
        let trace = DiagnosticTrace(accountID: UUID(uuidString: id), acceptance: acceptance)
        trace.start(.sendPreflight)
        func receipt(_ status: ManagerSendLedger.Status, _ conversation: String? = nil) -> [String: Any] {
            ["status": status.rawValue, "sessionId": conversation as Any? ?? NSNull()]
        }
        func recordFailure(_ error: Error) {
            if error is CancellationError || cancellation.isCancelled { trace.finish(.cancelled) }
            else if sendLedger.unavailable { trace.finish(.failed, code: .sendLedgerUnavailable) }
            else if (error as? ManagerSendLedger.Failure) == .routingChanged { trace.finish(.failed, code: .sendRouteChanged) }
            else if (error as? URLError)?.code == .timedOut { trace.finish(.failed, code: .requestTimedOut) }
            else { trace.finish(.failed, code: .operationFailed) }
        }
        let kind = requestedKind ?? (provider == "muse" ? .muse : .hark)
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.unicodeScalars.count <= 16_000 else {
            trace.finish(.failed, code: .sendInputInvalid)
            return receipt(verify ? .unknown : .failed)
        }
        guard !sendLedger.unavailable else {
            trace.finish(.failed, code: .sendLedgerUnavailable)
            return receipt(.unknown)
        }
        let pending = sendLedger.pending(account: id, kind: kind, text: text)
        guard verify == (pending != nil) else {
            trace.finish(.failed, code: verify ? .sendOutcomeUncertain : .sendReconcileRequired)
            return receipt(.unknown)
        }
        @MainActor func verifyRoute() throws {
            try Self.requireCurrentSendRoute(in: accountFile, provider: provider, id: id,
                                             expected: routing, cancellation: cancellation)
        }
        if let pending {
            trace.start(.sendReconcile)
            do {
                let found: Bool
                if provider == "muse" {
                    let timeout = 26 - elapsed
                    guard timeout > 0 else {
                        trace.finish(.failed, code: .requestTimedOut)
                        return receipt(.unknown)
                    }
                    let reader = try MuseAccountReader(cookies: cookies, proxy: proxy, uuid: id, timeout: timeout)
                    found = try await reader.reconcile(conversation: pending.conversationID, digest: pending.digest, cancellation: cancellation)
                } else {
                    let reader = try HarkAccountReader(timezone: timezone, cookies: cookies, proxy: proxy, uuid: id, timeout: 25)
                    defer { reader.close() }
                    if kind == .harkVerified {
                        found = try await reader.fingerprintReply(conversation: pending.conversationID, sendID: pending.sendID,
                            cancellation: cancellation, seconds: 25) != nil
                    } else {
                        found = try await reader.sendStage(seconds: 25, cancellation: cancellation) {
                            try await reader.reconcile(conversation: pending.conversationID, sendID: pending.sendID)
                        }
                    }
                }
                guard found else {
                    trace.finish(.failed, code: .sendOutcomeUncertain)
                    return receipt(.unknown)
                }
                if kind == .harkVerified { trace.observed(.sendCompleteReply) }
                try verifyRoute()
                trace.start(.sendLedgerFinalize)
                try sendLedger.transition(pending.sendID, to: .confirmed)
                trace.finish(.succeeded)
                return receipt(.confirmed, pending.conversationID)
            } catch {
                recordFailure(error)
                return receipt(.unknown)
            }
        }

        var entry: ManagerSendLedger.Entry?
        var writing = false
        do {
            try verifyRoute()
            trace.start(.sendLedgerPrepare)
            let prepared = try sendLedger.begin(account: id, kind: kind, text: text, conversation: "new")
            entry = prepared
            trace.start(.sendTargetAllocation)
            let confirmed: String?
            var museMessage: String?
            var liveFingerprintText: String?
            if provider == "muse" {
                let reader = try MuseAccountReader(cookies: cookies, proxy: proxy, uuid: id, timeout: 90)
                let sent = try await reader.sendConversation(text, cancellation: cancellation,
                                                              captureFingerprint: kind == .fingerprint, beforeAllocation: verifyRoute) { conversation in
                    try verifyRoute()
                    trace.start(.sendLedgerStart)
                    try self.sendLedger.transition(prepared.sendID, to: .inFlight, conversation: conversation)
                    writing = true
                    trace.start(.sendOutcome)
                }
                confirmed = sent?.conversation
                museMessage = sent?.id
                liveFingerprintText = sent?.liveFingerprintText
                if sent != nil { trace.observed(.sendAcknowledgement) }
                if liveFingerprintText != nil { trace.observed(.sendCompleteReply) }
            } else {
                let reader = try HarkAccountReader(timezone: timezone, cookies: cookies, proxy: proxy, uuid: id, timeout: 35)
                defer { reader.close() }
                let target = try await reader.sendStage(seconds: 35, cancellation: cancellation) {
                    try await reader.allocateConversation(beforeAllocation: verifyRoute)
                }
                try verifyRoute()
                trace.start(.sendLedgerStart)
                try sendLedger.transition(prepared.sendID, to: .inFlight, conversation: target)
                writing = true
                trace.start(.sendOutcome)
                let receipt = try? await reader.sendStage(seconds: 18, cancellation: cancellation) {
                    try await reader.sendMessage(text, conversation: target, sendID: prepared.sendID)
                }
                if receipt == true { trace.observed(.sendAcknowledgement) }
                let checked: Bool
                if kind == .harkVerified {
                    let sample = try? await reader.fingerprintSample(conversation: target, sendID: prepared.sendID,
                                                                      cancellation: cancellation, seconds: 55)
                    checked = sample != nil
                    if sample?.source == .stream { trace.observed(.harkLiveEvent) }
                    if checked { trace.observed(.sendCompleteReply) }
                } else if receipt == true { checked = true } else {
                    checked = (try? await reader.sendStage(seconds: 24, cancellation: cancellation) {
                        while !cancellation.isCancelled {
                            try Task.checkCancellation()
                            if (try? await reader.reconcile(conversation: target, sendID: prepared.sendID)) == true { return true }
                            try await Task.sleep(for: .seconds(2))
                        }
                        return false
                    }) == true
                }
                confirmed = checked ? target : nil
            }
            guard let entry else {
                trace.finish(.failed, code: .sendLedgerUnavailable)
                return receipt(.unknown)
            }
            try verifyRoute()
            let status: ManagerSendLedger.Status = confirmed == nil ? .unknown : .confirmed
            if confirmed == nil { trace.finish(.failed, code: .sendOutcomeUncertain) }
            trace.start(.sendLedgerFinalize)
            try sendLedger.transition(entry.sendID, to: status)
            trace.finish(.succeeded)
            var result = receipt(status, confirmed)
            if kind == .fingerprint || kind == .harkFingerprint {
                result["sendId"] = entry.sendID
                result["messageId"] = museMessage
                result["liveFingerprintText"] = liveFingerprintText
            }
            return result
        } catch {
            let status: ManagerSendLedger.Status = writing || sendLedger.unavailable ? .unknown : .failed
            if let entry, !sendLedger.unavailable {
                let failure: ManagerSendLedger.Failure
                if let classified = error as? ManagerSendLedger.Failure { failure = classified }
                else if error is CancellationError || cancellation.isCancelled { failure = .cancelled }
                else if (error as? URLError)?.code == .timedOut { failure = .timedOut }
                else { failure = .sessionPreparation }
                try? sendLedger.transition(entry.sendID, to: status, failure: failure)
            }
            recordFailure(error)
            return receipt(sendLedger.unavailable ? .unknown : status)
        }
    }

    static func requireCurrentSendRoute(in file: URL, provider: String, id: String,
                                        expected: Data, cancellation: QueryCancellation) throws {
        try Task.checkCancellation()
        guard !cancellation.isCancelled else { throw CancellationError() }
        let current = try? ManagerAccountFile.load(file).authenticatedRouting(provider: provider, id: id)
        guard current == expected else { throw ManagerSendLedger.Failure.routingChanged }
    }

    private var usesServiceFixture: Bool {
        #if DEBUG && targetEnvironment(simulator) && DIEHAO_SESSION_TESTS
        let env = ProcessInfo.processInfo.environment
        return env["DIEHAO_SESSION_FIXTURE"].flatMap(UUID.init(uuidString:)) != nil && env["DIEHAO_SERVICES_FIXTURE"] == "1"
        #else
        return false
        #endif
    }

    func nativeQuota(uuid: String) async throws -> [String: Any] {
        let id = uuid.lowercased()
        if let existing = quotaRequests[id] { return try await existing.value }
        let task = Task { @MainActor in
            let request = try queryRequest(kind: "nativeQuota", provider: "muse", uuid: id)
            let reading = try ManagerAccountFile.load(accountFile)
            let context = try reading.authenticatedRouting(provider: "muse", id: id)
            let response = try await query(request, provider: "muse", uuid: id,
                                           probe: DiagnosticProbe(accountID: UUID(uuidString: id)))
            let payload = try ManagerSnapshot.editFile(accountFile) { file in
                try Task.checkCancellation()
                let ok = response["ok"] as? Bool == true
                guard !ok || response["quota"] is [String: Any] else {
                    throw SessionError(message: "额度响应无法核对。")
                }
                try file.applyNativeQuota(id: id, context: context, quota: ok ? response["quota"] : nil)
                return file.snapshot()
            }
            onUpdate(payload, session, committed, nil)
            return response
        }
        quotaRequests[id] = task
        defer { quotaRequests[id] = nil }
        return try await task.value
    }

    func approvals(uuid: String) async throws -> [String: Any] {
        let request = try queryRequest(kind: "listApprovals", provider: "muse", uuid: uuid)
        let before = try ManagerAccountFile.load(accountFile)
        let context = try before.routingIdentity(provider: "muse", id: uuid)
        let response = try await query(request, provider: "muse", uuid: uuid)
        guard let result = response["result"] as? [String: Any] else {
            throw SessionError(message: "无法读取审批结果。")
        }
        if let count = response["count"] as? NSNumber, let value = UInt64(count.stringValue) {
            try Task.checkCancellation()
            let payload = try ManagerSnapshot.editFile(accountFile) { file in
                try file.applyApprovalCount(id: uuid, context: context, count: value)
                return file.snapshot()
            }
            onUpdate(payload, session, committed, nil)
        }
        return result
    }

    func decideApproval(uuid: String, decision: [String: Any]) async throws {
        guard let id = UUID(uuidString: uuid) else { throw SessionError(message: "账号标识无效。") }
        guard approvalDecisions.insert(id).inserted else { throw SessionError(message: "审批正在提交，请稍后核对。") }
        defer { approvalDecisions.remove(id) }
        var request = try queryRequest(kind: "decideApproval", provider: "muse", uuid: uuid)
        request["decision"] = decision
        _ = try await query(request, provider: "muse", uuid: uuid)
    }

    func triggerQuotaSync(force: Bool) {
        #if DEBUG && targetEnvironment(simulator) && DIEHAO_SESSION_TESTS
        if !force, ProcessInfo.processInfo.environment["DIEHAO_SESSION_FIXTURE"].flatMap(UUID.init(uuidString:)) != nil { return }
        #endif
        let preferences = RecentAccountPages.networkPreferences(isolate: nil, quotaMinutes: nil)
        let minutes = preferences["quotaMinutes"] as? Int ?? 0
        let interval: TimeInterval = [5, 15, 30].contains(minutes) ? Double(minutes * 60) : 30
        let now = ProcessInfo.processInfo.systemUptime
        guard force || (UIApplication.shared.applicationState == .active && !ProcessInfo.processInfo.isLowPowerModeEnabled
              && lastQuotaSync.map { now - $0 >= interval } != false) else { return }
        guard !quotaBatchRunning else { return }
        lastQuotaSync = now
        Task { @MainActor in
            _ = try? await refreshPageQuotas(provider: nil, fresh: false)
        }
    }

    func refreshPageQuotas(provider: String?, fresh: Bool, accountID: String? = nil) async throws -> [[String: Any]] {
        guard !quotaBatchRunning else { throw SessionError(message: "后台额度同步正在运行，请稍后重试") }
        quotaBatchRunning = true
        defer {
            quotaBatchRunning = false
            quotaProfiles.removeAll()
        }
        let snapshot = try ManagerSnapshot.load(from: accountFile).payload
        let accounts = snapshot["accounts"] as? [[String: Any]] ?? []
        let sequence = nextSequence
        var targets: [QuotaSyncRunner.Target] = []
        var contexts: [String: Data] = [:]
        var diagnostics: [[String: Any]] = []
        var positions: [String: Int] = [:]
        for row in accounts {
            guard let id = row["uuid"] as? String, let service = row["providerId"] as? String,
                  provider == nil || provider == service, accountID == nil || accountID == id,
                  session?.uuid != id, !profileWork.contains(id) else { continue }
            positions[id] = diagnostics.count
            let proxyEnabled = (row["proxy"] as? [String: Any])?["enabled"] as? Bool == true
            var diagnostic: [String: Any] = ["account": String(id.suffix(8)), "provider": service,
                "proxy": "push_failed", "network": "not_attempted", "quota": "not_updated"]
            defer { diagnostics.append(diagnostic) }
            guard let file = try? ManagerAccountFile.load(accountFile),
                  let input = try? file.openSession(provider: service, id: id),
                  let account = try? JSONDecoder().decode(Account.self, from: JSONSerialization.data(withJSONObject: input)),
                  let context = try? file.routingIdentity(provider: service, id: id) else { continue }
            let expected = account.proxy ?? AccountProxyStore.directMarker
            if coordinator.accountProxyConfig(uuid: id) != expected {
                guard coordinator.setAccountProxy(uuid: id, config: account.proxy).applied else { continue }
            }
            diagnostic["proxy"] = proxyEnabled ? "applied" : "disabled"
            diagnostic["network"] = "runner_failed"
            contexts[id] = context
            quotaProfiles.insert(id)
            targets.append(QuotaSyncRunner.Target(providerId: service, uuid: id, entryUrl: account.entryUrl, timezone: account.timezone))
        }

        let results: [QuotaSyncRunner.SyncResult]
        #if DEBUG && targetEnvironment(simulator) && DIEHAO_SESSION_TESTS
        if usesServiceFixture {
            results = targets.filter { $0.providerId == "hark" }.map {
                QuotaSyncRunner.SyncResult(providerId: $0.providerId, uuid: $0.uuid, identity: "", avatarUrl: nil,
                    quotaText: "已用 31%", quotaPercent: 69,
                    quotaDetailJson: #"{"planLabel":"Hark Fixture","planValue":"已用 31%","planUsedPercent":31}"#,
                    loggedOut: false, authenticated: true, observation: "loaded")
            }
        } else if ProcessInfo.processInfo.environment["DIEHAO_SESSION_FIXTURE"].flatMap(UUID.init(uuidString:)) != nil {
            // Fixture cookies are meaningful only inside the simulator's local WebViews.
            results = []
        } else {
            results = await runQuotaPages(targets, fresh: fresh)
        }
        #else
        results = await runQuotaPages(targets, fresh: fresh)
        #endif
        var updated: [String: Any]?
        for result in results {
            let id = result.uuid
            guard let index = positions[id], let context = contexts[id] else { continue }
            if result.observation == "proxy_blocked" {
                diagnostics[index]["proxy"] = "blocked"
                diagnostics[index]["network"] = "not_attempted"
            } else {
                diagnostics[index]["network"] = result.observation
            }
            guard session?.uuid != id, nextSequence == sequence else {
                diagnostics[index]["quota"] = "account_changed"
                continue
            }
            do {
                let applied = try ManagerSnapshot.editFile(accountFile) { file in
                    let state = try file.applyPageQuota(provider: result.providerId, id: id, context: context, result: result.json)
                    return (state, file.snapshot())
                }
                diagnostics[index]["quota"] = applied.0
                updated = applied.1
            } catch {
                diagnostics[index]["quota"] = "save_failed"
            }
        }
        if let updated {
            updateUnreadBadge(from: updated)
            onUpdate(updated, session, committed, nil)
        }
        return diagnostics
    }

    private func runQuotaPages(_ targets: [QuotaSyncRunner.Target], fresh: Bool) async -> [QuotaSyncRunner.SyncResult] {
        await withCheckedContinuation { continuation in
            QuotaSyncRunner.run(targets: targets, fresh: fresh) { continuation.resume(returning: $0) }
        }
    }

    private var usesTaskFixture: Bool {
        #if DEBUG && targetEnvironment(simulator) && DIEHAO_SESSION_TESTS
        let env = ProcessInfo.processInfo.environment
        return env["DIEHAO_SESSION_FIXTURE"].flatMap(UUID.init(uuidString:)) != nil && env["DIEHAO_TASK_FIXTURE"] == "1"
        #else
        return false
        #endif
    }

    func setTaskNotifications(provider: String, uuid: String, enabled: Bool) async throws -> [String: Any] {
        if enabled && !usesTaskFixture {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        }
        let payload = try ManagerSnapshot.editFile(accountFile) { file in
            try file.requireConsistentAccounts()
            let index = try file.index(provider: provider, id: uuid)
            file.accounts[index]["taskNotifications"] = enabled
            return file.snapshot()
        }
        if !enabled, let running = taskObservations[uuid.lowercased()], running.automatic {
            running.task.cancel()
        }
        return payload
    }

    private var automaticTaskPollingAvailable: Bool {
        UIApplication.shared.applicationState == .active && !ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    func stopAutomaticTaskObservations() {
        for running in taskObservations.values where running.automatic {
            running.task.cancel()
        }
    }

    func observeTasks(provider: String, uuid: String, timezone: String, tier: String, automatic: Bool) async throws -> [String: Any] {
        guard !automatic || automaticTaskPollingAvailable || usesTaskFixture else {
            throw SessionError(message: "自动任务检测暂缓")
        }
        let key = uuid.lowercased()
        if let running = taskObservations[key] {
            guard !automatic else { throw SessionError(message: "该账号已有检查正在运行。") }
            running.task.cancel()
        }
        let id = UUID()
        let task = Task<[String: Any], Error> { @MainActor in
            var request = try queryRequest(kind: "observeTasks", provider: provider, uuid: key)
            request["timezone"] = timezone
            request["tier"] = tier
            request["automatic"] = automatic
            let before = try ManagerAccountFile.load(accountFile)
            let context = try before.routingIdentity(provider: provider, id: key)
            let native = try await query(request, provider: provider, uuid: key)
            try Task.checkCancellation()
            guard !automatic || automaticTaskPollingAvailable || usesTaskFixture else {
                throw SessionError(message: "系统已暂停自动任务监听")
            }
            let (payload, notices) = try ManagerSnapshot.editFile(accountFile) { file -> ([String: Any]?, [[String: Any]]) in
                let index = try file.index(provider: provider, id: key)
                let previous = NSDictionary(dictionary: file.accounts[index])
                let notices = try file.applyTaskObservation(provider: provider, id: key, context: context,
                    automatic: automatic, active: session?.uuid == key, observed: native)
                let snapshot = previous.isEqual(to: file.accounts[index]) ? nil : file.snapshot()
                return (snapshot, notices)
            }
            if let payload {
                updateUnreadBadge(from: payload)
                onUpdate(payload, session, committed, nil)
            }
            for notice in notices {
                guard let data = try? JSONSerialization.data(withJSONObject: notice),
                      let args = try? JSONDecoder().decode(TaskNotificationArgs.self, from: data) else { continue }
                deliverTaskNotification(args, accountID: UUID(uuidString: key))
            }
            var activity = native["activity"] as? String
            var source: String? = activity == nil ? nil : "native"
            if activity == nil && provider == "muse" {
                activity = await parkedMuseActivity(uuid: key)
                if activity != nil { source = "page" }
            }
            try Task.checkCancellation()
            return ["activity": activity as Any? ?? "unknown", "source": source as Any? ?? NSNull(),
                "observedAtMs": activity == nil ? NSNull() as Any : Int64(Date().timeIntervalSince1970 * 1_000),
                "tier": native["tier"] ?? tier]
        }
        taskObservations[key] = (id, automatic, task)
        defer {
            if taskObservations[key]?.id == id { taskObservations[key] = nil }
        }
        return try await task.value
    }

    private func parkedMuseActivity(uuid: String) async -> String? {
        await withCheckedContinuation { continuation in
            var finished = false
            let finish: (String?) -> Void = { activity in
                guard !finished else { return }
                finished = true
                continuation.resume(returning: activity)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { finish(nil) }
            TaskWatcher.readParkedMuseActivity(uuid: uuid, completion: finish)
        }
    }

    private func deliverTaskNotification(_ args: TaskNotificationArgs, accountID: UUID?) {
        #if DEBUG && targetEnvironment(simulator) && DIEHAO_SESSION_TESTS
        if usesTaskFixture {
            guard let approval = args.approval, fixtureNotificationsQueued.insert(approval.approvalId).inserted else { return }
            let content = ApprovalNotificationDelegate.content(for: args)
            ApprovalNotificationDelegate.enqueue(action: "allow_always", category: content.categoryIdentifier, info: content.userInfo)
            let action = approval.allow ? ApprovalNotificationDelegate.allow : ApprovalNotificationDelegate.deny
            for _ in 0..<2 {
                ApprovalNotificationDelegate.enqueue(action: action, category: content.categoryIdentifier, info: content.userInfo)
            }
            return
        }
        #endif
        let recorder = DiagnosticRecorder.shared
        let account = recorder.accountAlias(accountID)
        let trace = UUID()
        ApprovalNotificationDelegate.post(args, willSchedule: {
            recorder.record(.notificationSchedule, .started, traceID: trace, account: account)
        }) { outcome in
            switch outcome {
            case .foregroundSuppressed:
                recorder.record(.notificationSuppressedInForeground, .observed, traceID: trace, account: account)
            case .scheduled:
                recorder.record(.notificationSchedule, .succeeded, traceID: trace, account: account)
            case .rejected:
                recorder.record(.notificationSchedule, .failed, traceID: trace, account: account,
                                code: .notificationScheduleRejected)
            }
        }
    }

    func processApprovalNotificationActions() async -> [String] {
        guard !drainingApprovalActions else { return [] }
        drainingApprovalActions = true
        defer { drainingApprovalActions = false }
        var notes: [String] = []
        while let action = ApprovalNotificationDelegate.pendingActions().first {
            guard let id = action["actionId"] as? String else { break }
            defer { ApprovalNotificationDelegate.finishAction(id) }
            guard let uuid = action["uuid"] as? String, let approval = action["approvalId"] as? String,
                  let scope = action["sessionScopeId"] as? String, let expiry = action["expiresAtMs"] as? NSNumber,
                  let decision = action["decision"] as? String, ["allow_once", "deny"].contains(decision) else { continue }
            guard expiry.int64Value > Int64(Date().timeIntervalSince1970 * 1_000) else {
                notes.append("审批已停止或过期，尚未提交")
                continue
            }
            do {
                try await decideApproval(uuid: uuid, decision: ["approvalId": approval, "sessionScopeId": scope,
                    "expiresAtMs": expiry, "decision": decision, "scope": NSNull(), "permanentConfirmed": false])
                notes.append(decision == "allow_once" ? "通知审批已允许一次" : "通知审批已拒绝")
            } catch {
                notes.append(error.localizedDescription)
            }
        }
        return notes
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

    func runFingerprint(provider: String, uuid: String, progress: @escaping (Int) -> Void) async throws -> [String: Any] {
        guard let id = UUID(uuidString: uuid), session == nil, fingerprintRun == nil,
              UIApplication.shared.applicationState == .active else {
            throw SessionError(message: "请在前台账号管理页执行模型检测")
        }
        guard provider != "hark" || sendLedger.hasHarkIsolationProof(account: uuid) else {
            throw SessionError(message: "首次检测前须验证同一账号的隔离发送和完整回复")
        }
        guard sending.insert(id).inserted else { throw SessionError(message: "该账号已有一条发送在进行中") }
        let originalIdleLock = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        let cancellation = QueryCancellation()
        let token = UUID()
        fingerprintRun = cancellation
        accountQueries[uuid, default: [:]][token] = cancellation
        defer {
            UIApplication.shared.isIdleTimerDisabled = originalIdleLock
            fingerprintRun = nil
            accountQueries[uuid]?[token] = nil
            sending.remove(id)
        }
        return try await withTaskCancellationHandler {
            let initial = try ManagerAccountFile.load(accountFile)
            let routing = try initial.authenticatedRouting(provider: provider, id: uuid)
            let spec = try initial.openSession(provider: provider, id: uuid)
            let account = try JSONDecoder().decode(Account.self, from: JSONSerialization.data(withJSONObject: spec))
            let detector = try await FingerprintReference.load()
            let challenges = try FingerprintReference.challenges()
            let cookies = await readFingerprintCookies(provider: provider, uuid: uuid)
            guard !cookies.isEmpty else { throw SessionError(message: "该账号没有可用登录态") }
            var replies: [(text: String, expected: Int)] = []
            let recorder = DiagnosticRecorder.shared
            let diagnosticAccount = recorder.accountAlias(id)
            for challenge in challenges {
                try Task.checkCancellation()
                guard !cancellation.isCancelled, UIApplication.shared.applicationState == .active,
                      session == nil else { throw CancellationError() }
                let result = await performSend(provider: provider, id: uuid, timezone: Self.resolvedTimezone(account.timezone),
                    proxy: account.proxy, cookies: cookies, text: challenge.prompt, verify: false, routing: routing,
                    cancellation: cancellation, elapsed: 0, kind: provider == "muse" ? .fingerprint : .harkFingerprint)
                guard result["status"] as? String == "CONFIRMED", let thread = result["sessionId"] as? String else { break }
                let sample: String?
                if provider == "muse", let message = result["messageId"] as? String {
                    if let live = result["liveFingerprintText"] as? String,
                       FingerprintSequence.accepted(live, expected: challenge.expected) != nil {
                        sample = live
                        recorder.record(.fingerprintLiveTerminal, .observed, traceID: token, account: diagnosticAccount)
                    } else {
                        let reader = try MuseAccountReader(cookies: cookies, proxy: account.proxy, uuid: uuid, timeout: 90)
                        sample = try? await reader.fingerprintReply(.init(conversation: thread, id: message), cancellation: cancellation)
                        let usable = sample.flatMap { FingerprintSequence.accepted($0, expected: challenge.expected) } != nil
                        recorder.record(usable ? .fingerprintHistoryTerminal : .fingerprintSampleUnavailable, .observed,
                                        traceID: token, account: diagnosticAccount)
                    }
                } else if provider == "hark", let sendID = result["sendId"] as? String {
                    let reader = try HarkAccountReader(timezone: Self.resolvedTimezone(account.timezone), cookies: cookies,
                        proxy: account.proxy, uuid: uuid, timeout: 90)
                    defer { reader.close() }
                    let captured = try? await reader.fingerprintSample(conversation: thread, sendID: sendID, cancellation: cancellation)
                    sample = captured?.text
                    let usable = sample.flatMap { FingerprintSequence.accepted($0, expected: challenge.expected) } != nil
                    let stage: DiagnosticStage = if usable {
                        captured?.source == .stream ? .fingerprintLiveTerminal : .fingerprintHistoryTerminal
                    } else { .fingerprintSampleUnavailable }
                    recorder.record(stage, .observed, traceID: token, account: diagnosticAccount)
                } else { sample = nil }
                guard let sample, FingerprintSequence.accepted(sample, expected: challenge.expected) != nil else { break }
                replies.append((text: sample, expected: challenge.expected))
                progress(replies.count)
            }
            try Task.checkCancellation()
            guard !cancellation.isCancelled else { throw CancellationError() }
            let scoringInput = replies
            let score = try await Task.detached(priority: .userInitiated) { try detector.score(scoringInput) }.value
            try Task.checkCancellation()
            guard !cancellation.isCancelled else { throw CancellationError() }
            let payload = try ManagerSnapshot.editFile(accountFile) { file in
                guard try file.authenticatedRouting(provider: provider, id: uuid) == routing else {
                    throw SessionError(message: "账号设置变化，检测结果未保存")
                }
                let index = try file.index(provider: provider, id: uuid)
                var history = file.accounts[index]["fingerprintHistory"] as? [[String: Any]] ?? []
                var record: [String: Any] = ["taskId": token.uuidString.lowercased(),
                    "recordedAtMs": Int64(Date.now.timeIntervalSince1970 * 1_000), "verdict": score.status,
                    "validSamples": score.samples, "referenceBuiltAt": detector.bank.built_at,
                    "referenceSha256": detector.referenceSHA256, "method": score.method]
                record["model"] = score.model
                record["family"] = score.family
                record["probabilityPpm"] = score.probabilityPPM
                history.insert(record, at: 0)
                file.accounts[index]["fingerprintHistory"] = Array(history.prefix(30))
                return file.snapshot()
            }
            return payload
        } onCancel: { cancellation.cancel() }
    }

    func verifyHarkIsolation(uuid: String, acceptance: AcceptanceContext? = nil) async throws -> Bool {
        guard ManagerPlatform.allowsHarkIsolationVerification, let id = UUID(uuidString: uuid),
              session == nil, fingerprintRun == nil,
              UIApplication.shared.applicationState == .active else {
            throw SessionError(message: "Hark 隔离验证只在隔离测试构建的前台账号管理页开放")
        }
        if sendLedger.hasHarkIsolationProof(account: uuid) { return true }
        guard sending.insert(id).inserted else { throw SessionError(message: "该账号已有一条发送在进行中") }
        let cancellation = QueryCancellation()
        let token = UUID()
        fingerprintRun = cancellation
        accountQueries[uuid, default: [:]][token] = cancellation
        defer {
            fingerprintRun = nil
            accountQueries[uuid]?[token] = nil
            sending.remove(id)
        }
        let file = try ManagerAccountFile.load(accountFile)
        let routing = try file.authenticatedRouting(provider: "hark", id: uuid)
        let spec = try file.openSession(provider: "hark", id: uuid)
        let account = try JSONDecoder().decode(Account.self, from: JSONSerialization.data(withJSONObject: spec))
        let cookies = await readFingerprintCookies(provider: "hark", uuid: uuid)
        guard !cookies.isEmpty, UIApplication.shared.applicationState == .active else { return false }
        let text = "这是叠号的隔离测试。请只回复 OK。"
        let check = sendLedger.pending(account: uuid, kind: .harkVerified, text: text) != nil
        return await withTaskCancellationHandler {
            let result = await performSend(provider: "hark", id: uuid, timezone: Self.resolvedTimezone(account.timezone),
                proxy: account.proxy, cookies: cookies, text: text, verify: check, routing: routing,
                cancellation: cancellation, elapsed: 0, kind: .harkVerified, acceptance: acceptance)
            return result["status"] as? String == "CONFIRMED"
        } onCancel: { cancellation.cancel() }
    }

    func runHarkIsolationAcceptance(_ id: UUID, context: AcceptanceContext) async throws -> AcceptanceVerdict {
        let uuid = id.uuidString.lowercased()
        guard ManagerPlatform.allowsHarkIsolationVerification else { return .init(.blocked, .prerequisite) }
        guard !sendLedger.hasHarkIsolationProof(account: uuid) else { return .init(.unverified, .evidenceMissing) }
        guard try await verifyHarkIsolation(uuid: uuid, acceptance: context) else {
            return .init(.unverified, .evidenceMissing)
        }
        let events = await DiagnosticRecorder.shared.snapshot().events.filter {
            $0.runID == context.runID && $0.traceID == context.traceID && $0.testID == context.testID
        }
        return Self.harkIsolationVerdict(events)
    }

    static func harkIsolationVerdict(_ events: [DiagnosticEvent]) -> AcceptanceVerdict {
        let required: [(DiagnosticStage, DiagnosticKind)] = [
            (.sendLedgerStart, .succeeded), (.sendAcknowledgement, .observed), (.sendCompleteReply, .observed),
        ]
        return required.allSatisfy { stage, kind in events.contains { $0.stage == stage && $0.kind == kind } }
            ? .init(.pass) : .init(.unverified, .evidenceMissing)
    }

    private func readFingerprintCookies(provider: String, uuid: String) async -> [[String]] {
        await withCheckedContinuation { continuation in
            var finished = false
            let complete: ([[String]]) -> Void = { result in
                guard !finished else { return }
                finished = true
                continuation.resume(returning: result)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { complete([]) }
            AccountSessionCoordinator.readSessionCookies(provider: provider, uuid: uuid) { cookies in
                complete(cookies.map { [$0.name, $0.value] })
            }
        }
    }

    func list(provider: String, uuid: String) async throws -> [[String: Any]] {
        let request = try queryRequest(kind: "list", provider: provider, uuid: uuid)
        let result = try await query(request, provider: provider, uuid: uuid)
        guard let items = result["items"] as? [[String: Any]] else {
            throw SessionError(message: "会话列表格式无效。")
        }
        return items
    }

    func threadArtifacts(provider: String, uuid: String, thread: String) async throws -> [String: Any] {
        let kind = provider == "muse" ? "museArtifacts" : "harkArtifacts"
        var request = try queryRequest(kind: kind, provider: provider, uuid: uuid)
        request["threadId"] = thread
        return try await query(request, provider: provider, uuid: uuid)
    }

    func harkRecovery(uuid: String, timezone: String) async throws -> [String: Any] {
        var request = try queryRequest(kind: "harkRecovery", provider: "hark", uuid: uuid)
        request["timezone"] = timezone
        return try await query(request, provider: "hark", uuid: uuid)
    }

    func diagnose(provider: String, uuid: String, timezone: String,
                  acceptance: AcceptanceContext? = nil,
                  requiredProxy: AccountProxyConfig? = nil) async throws -> [String: Any] {
        let probe = provider == "muse" ? DiagnosticProbe(accountID: UUID(uuidString: uuid), context: acceptance) : nil
        var request = try await DiagnosticProbe.step(probe, .accountRouting) {
            try queryRequest(kind: provider == "hark" ? "harkDiagnostic" : "museDiagnostic", provider: provider, uuid: uuid)
        }
        request["timezone"] = timezone
        return try await query(request, provider: provider, uuid: uuid, probe: probe, requiredProxy: requiredProxy)
    }

    func checkMuseAcceptanceAccount(_ id: UUID, context: AcceptanceContext) async throws -> AcceptanceVerdict {
        try await checkAcceptanceAccount(id, provider: "muse", context: context)
    }

    func checkAcceptanceAccount(_ id: UUID, provider: String, context: AcceptanceContext) async throws -> AcceptanceVerdict {
        let probe = DiagnosticProbe(accountID: id, context: context)
        let uuid = id.uuidString.lowercased()
        let stage: DiagnosticStage = provider == "hark" ? .harkRouting : .accountRouting
        return try await probe.step(stage, validates: { $0.outcome == .pass }) { () -> AcceptanceVerdict in
            let file = try ManagerAccountFile.load(accountFile)
            let row = file.accounts[try file.index(provider: provider, id: uuid)]
            guard (row["authState"] ?? row["auth_state"]) as? String == "authenticated" else {
                return .init(.needsManual, .prerequisite)
            }
            _ = try file.authenticatedRouting(provider: provider, id: uuid)
            return .init(.pass)
        }
    }

    func readHarkAcceptance(_ id: UUID, kind: String, stage: DiagnosticStage,
                            context: AcceptanceContext) async throws -> AcceptanceVerdict {
        let uuid = id.uuidString.lowercased()
        let probe = DiagnosticProbe(accountID: id, context: context)
        let request = try await probe.step(.harkRouting) {
            try queryRequest(kind: kind, provider: "hark", uuid: uuid)
        }
        if ["harkDiagnostic", "harkLiveAcceptance", "harkOutageAcceptance"].contains(kind) {
            let response = try await query(request, provider: "hark", uuid: uuid, probe: probe)
            return Self.harkSyncVerdict(response, requireLive: kind == "harkLiveAcceptance", requireOutage: kind == "harkOutageAcceptance")
        }
        return try await probe.step(stage, validates: { $0.outcome == .pass }) { () -> AcceptanceVerdict in
            let response = try await query(request, provider: "hark", uuid: uuid, probe: probe)
            if kind == "unreadCount" {
                return HarkAccountReader.unreadCount(response) == nil ? .init(.fail, .assertion) : .init(.pass)
            }
            guard let rows = response["items"] as? [[String: Any]] else { return .init(.fail, .assertion) }
            let ids = rows.compactMap { $0["id"] as? String }
            return ids.count == rows.count && Set(ids).count == ids.count ? .init(.pass) : .init(.fail, .assertion)
        }
    }

    static func harkSyncVerdict(_ response: [String: Any], requireLive: Bool = false, requireOutage: Bool = false) -> AcceptanceVerdict {
        let statuses = [response["restStatus"], response["sseStatus"], response["pollStatus"]].map { $0 as? Int }
        if response["error"] != nil || statuses.compactMap({ $0 }).contains(where: { !(200..<300).contains($0) }) {
            return .init(.fail, .assertion)
        }
        guard statuses.allSatisfy({ $0 != nil }), response["pollSnapshot"] as? Bool == true else {
            return .init(.unverified, .evidenceMissing)
        }
        if requireLive {
            if response["mergedValid"] as? Bool == false { return .init(.fail, .assertion) }
            guard ["liveObserved", "overlapObserved", "mergedValid"].allSatisfy({ response[$0] as? Bool == true }) else {
                return .init(.unverified, .evidenceMissing)
            }
        }
        if requireOutage {
            if response["reconnected"] as? Bool == false { return .init(.fail, .assertion) }
            guard response["interrupted"] as? Bool == true, response["reconnected"] as? Bool == true else {
                return .init(.unverified, .evidenceMissing)
            }
        }
        return .init(.pass)
    }

    func runMuseSyncAcceptance(_ account: UUID, context: AcceptanceContext) async throws -> AcceptanceVerdict {
        let id = account.uuidString.lowercased()
        let probe = DiagnosticProbe(accountID: account, context: context)
        let sequence = nextSequence
        let store = try ManagerAccountFile.load(accountFile)
        let routing = try store.authenticatedRouting(provider: "muse", id: id)
        let row = store.accounts[try store.index(provider: "muse", id: id)]
        var request = try queryRequest(kind: "museSyncAcceptance", provider: "muse", uuid: id)
        request["threadId"] = row["lastMuseThread"]
        request["parkedAtMs"] = UInt64(max(1, Date.now.addingTimeInterval(-300).timeIntervalSince1970 * 1_000))
        let evidence = try await query(request, provider: "muse", uuid: id, probe: probe)
        guard let count = evidence["unread"] as? NSNumber, let value = UInt64(count.stringValue) else {
            return .init(.fail, .assertion)
        }
        try await probe.step(.museUnreadWrite) {
            try persistUnread(provider: "muse", id: id, context: routing, count: value, sequence: sequence) { current in
                guard current["hasUnreadReply"] as? Bool == row["hasUnreadReply"] as? Bool,
                      current["museUnreadStatus"] as? String == row["museUnreadStatus"] as? String,
                      current["lastTaskReplyAtMs"] as? Int64 == row["lastTaskReplyAtMs"] as? Int64 else {
                    throw SessionError(message: "已有更新的未读状态，本次未覆盖。")
                }
            }
            let saved = try ManagerAccountFile.load(accountFile)
            let savedRow = saved.accounts[try saved.index(provider: "muse", id: id)]
            guard try saved.authenticatedRouting(provider: "muse", id: id) == routing,
                  savedRow["hasUnreadReply"] as? Bool == (value > 0),
                  savedRow["museUnreadStatus"] as? String == (value > 0 ? "unread" : "zero") else {
                throw SessionError(message: "未读回写未能核对。")
            }
        }
        if evidence["historyObserved"] as? Bool != true || evidence["subscriptionAccepted"] as? Bool != true {
            return .init(.fail, .assertion)
        }
        return evidence["liveObserved"] as? Bool == true && evidence["historyMatchedLive"] as? Bool == true
            ? .init(.pass) : .init(.unverified, .evidenceMissing)
    }

    func readMuseAcceptanceQuota(_ id: UUID, context: AcceptanceContext,
                                 requiredProxy: AccountProxyConfig? = nil) async throws -> AcceptanceVerdict {
        let uuid = id.uuidString.lowercased()
        let probe = DiagnosticProbe(accountID: id, context: context)
        let request = try await probe.step(.accountRouting) {
            try queryRequest(kind: "nativeQuota", provider: "muse", uuid: uuid)
        }
        let response = try await query(request, provider: "muse", uuid: uuid, probe: probe, requiredProxy: requiredProxy)
        return Self.nativeQuotaVerdict(response)
    }

    func acceptanceMuseGateway(_ id: UUID, context: AcceptanceContext,
                               requiredProxy: AccountProxyConfig? = nil) async throws -> Bool {
        let response = try await diagnose(provider: "muse", uuid: id.uuidString.lowercased(), timezone: "UTC",
                                          acceptance: context, requiredProxy: requiredProxy)
        guard let status = response["status"] as? Int, response["noise"] as? Bool == true else { return false }
        return (200..<300).contains(status)
    }

    static func nativeQuotaVerdict(_ response: [String: Any]) -> AcceptanceVerdict {
        guard response["ok"] as? Bool == true, let quota = response["quota"] as? [String: Any],
              quota["source"] as? String == "action" else { return .init(.fail, .assertion) }
        let hasUsage = quota["usageObserved"] as? Bool == true &&
            (quota["percentUsed"] as? NSNumber).map { (0...100).contains($0.doubleValue) } == true
        let hasState = (quota["state"] as? String)?.isEmpty == false
        return hasUsage || hasState ? .init(.pass) : .init(.unverified, .evidenceMissing)
    }

    func refreshUnread(provider: String, uuid: String, timezone: String) async throws -> NSNumber {
        let id = uuid.lowercased()
        let sequence = nextSequence
        let context = try ManagerAccountFile.load(accountFile).authenticatedRouting(provider: provider, id: id)
        var request = try queryRequest(kind: "unreadCount", provider: provider, uuid: id)
        request["timezone"] = timezone
        let result = try await query(request, provider: provider, uuid: id)
        try Task.checkCancellation()
        guard let count = HarkAccountReader.unreadCount(result), let value = UInt64(count.stringValue) else {
            throw SessionError(message: "服务未返回可核验的计数。")
        }
        try persistUnread(provider: provider, id: id, context: context, count: value, sequence: sequence)
        return count
    }

    private func persistUnread(provider: String, id: String, context: Data, count: UInt64, sequence: Int64,
                               validate: (([String: Any]) throws -> Void)? = nil) throws {
        try Task.checkCancellation()
        guard nextSequence == sequence, session?.uuid != id else {
            throw SessionError(message: "账号有变化，未读状态未更新。")
        }
        let payload = try ManagerSnapshot.editFile(accountFile) { file in
            if let validate { try validate(file.accounts[try file.index(provider: provider, id: id)]) }
            try file.applyUnread(provider: provider, id: id, context: context, count: count)
            return file.snapshot()
        }
        updateUnreadBadge(from: payload)
        onUpdate(payload, session, committed, nil)
    }

    func cancelCatchUp() {
        catchUp?.cancel()
        fingerprintRun?.cancel()
    }

    func openThread(provider: String, uuid: String, id: String) async throws {
        let sequence = nextSequence
        var request = try queryRequest(kind: "openThread", provider: provider, uuid: uuid)
        request["threadId"] = id
        let destination: String
        if provider == "hark" {
            guard HarkAccountReader.validID(id) else { throw SessionError(message: "会话标识无效。") }
            request["kind"] = "verifyHarkThread"
            let result = try await query(request, provider: provider, uuid: uuid)
            guard let main = result["main"] as? Bool else { throw SessionError(message: "Hark 会话归属未核验。") }
            destination = main ? "https://hark.com/chat" : "https://hark.com/project/\(id)"
        } else {
            guard let thread = UUID(uuidString: id) else { throw SessionError(message: "会话标识无效。") }
            destination = "https://muse.ai/thread/\(thread.uuidString.lowercased())"
        }
        guard nextSequence == sequence, session == nil, UIApplication.shared.applicationState == .active else {
            throw SessionError(message: "页面已切换，请重新选择会话。")
        }
        let current = try queryRequest(kind: "openThread", provider: provider, uuid: uuid)
        guard current["context"] as? String == request["context"] as? String else {
            throw SessionError(message: "账号设置有变化，会话读取已停止。")
        }
        var spec = try ManagerAccountFile.load(accountFile).openSession(provider: provider, id: uuid)
        spec["entryUrl"] = destination
        try show(spec)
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
                    let latest = try self.queryRequest(kind: "history", provider: "muse", uuid: uuid)
                    guard latest["context"] as? String == request["context"] as? String else { continue }
                    let payload = try ManagerSnapshot.editFile(self.accountFile) { file in
                        try file.applyMuseHistory(id: uuid, observation: observed,
                            hasTarget: target["threadId"] != nil || target["primary"] as? Bool == true)
                        return file.snapshot()
                    }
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
        guard !profileWork.contains(account.uuid) else { throw SessionError(message: "该账号正在处理 Cookie。") }
        let expected = account.proxy ?? AccountProxyStore.directMarker
        if coordinator.accountProxyConfig(uuid: account.uuid) != expected {
            _ = coordinator.setAccountProxy(uuid: account.uuid, config: account.proxy)
        }
        let store = DataStoreRegistry.store(for: identifier)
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
                let payload = try ManagerSnapshot.editFile(accountFile) { file in
                    try file.recordTaskReply(provider: provider, id: id)
                    return file.snapshot()
                }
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
        do {
            let payload = try ManagerSnapshot.editFile(accountFile) { file in
                switch kind {
                case "pageCommitVisible":
                    try file.commitSession(provider: spec.providerId, id: spec.uuid, address: event["url"] as? String)
                case "identityDetected":
                    try file.recordIdentity(provider: spec.providerId, id: spec.uuid, event: event)
                default:
                    try file.recordLogout(provider: spec.providerId, id: spec.uuid)
                }
                return file.snapshot()
            }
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
