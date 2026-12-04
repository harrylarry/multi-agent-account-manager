import SwiftUI
import UniformTypeIdentifiers
import ImageIO
import UserNotifications

private enum NativeManagerPalette {
    static let ink = color(0x182639, 0xeaf0f8)
    static let secondary = color(0x516174, 0xa6b6cb)
    static let blue = color(0x2555b4, 0x9cbdff)
    static let mist = color(0xe8effc, 0x253858)
    static let hark = color(0x565096, 0xc1b9ff)
    static let harkBackground = color(0xeeeafb, 0x333050)
    static let surface = color(0xffffff, 0x1b2535)
    static let line = color(0xdce5f1, 0x3b485c)
    static let page = color(0xf7faff, 0x151e2d)
    static let wash = color(0xe5eefc, 0x263752)

    private static func color(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let value = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: 1)
        })
    }
}

@MainActor
final class NativeManager: ObservableObject {
    private enum RefreshStage: String, CaseIterable {
        case quota = "额度", unread = "未读检查", tasks = "任务"
    }

    private struct RefreshCount {
        var completed = 0
        var succeeded = 0
        var firstFailure: String?
    }

    struct Account: Identifiable {
        let id: String
        let provider: String
        let alias: String
        let avatarURL: String?
        let autoAlias: Bool
        let group: String
        let timezone: String
        let language: String
        let authState: String
        let authenticated: Bool
        let unread: Bool
        let pendingApprovals: Int
        let taskNotifications: Bool
        let quota: String?
        let quotaObservation: [String: Any]?
        let quotaDetail: [String: Any]?
        let fingerprintHistory: [[String: Any]]

        init?(_ row: [String: Any]) {
            guard let id = row["uuid"] as? String, let provider = row["providerId"] as? String,
                  let alias = row["alias"] as? String else { return nil }
            self.id = id
            self.provider = provider
            self.alias = alias
            avatarURL = row["avatarUrl"] as? String
            autoAlias = row["autoAlias"] as? Bool == true
            group = row["group"] as? String ?? ""
            timezone = row["timezone"] as? String ?? ""
            language = row["language"] as? String ?? ""
            let auth = row["authState"] as? String ?? "unknown"
            authState = auth
            authenticated = auth == "authenticated"
            unread = row["hasUnreadReply"] as? Bool == true
            pendingApprovals = row["pendingApprovalCount"] as? Int ?? 0
            taskNotifications = row["taskNotifications"] as? Bool == true
            quota = row["quotaText"] as? String
            quotaObservation = row["quotaObservation"] as? [String: Any]
            quotaDetail = row["quotaDetail"] as? [String: Any]
            fingerprintHistory = row["fingerprintHistory"] as? [[String: Any]] ?? []
        }

        var key: String { provider + ":" + id }
        var args: [String: Any] { ["uuid": id, "providerId": provider] }
    }

    struct Thread: Identifiable {
        let account: Account
        let threadID: String
        let title: String
        let updatedAt: Double
        var id: String { account.key + ":" + threadID }
    }

    struct Conflict: Identifiable {
        let id: String
        let providers: [String]
    }

    struct ConversationDraft {
        var text = ""
        var status: ManagerSendLedger.Status?
        var threadID: String?
    }

    enum Page: Equatable {
        case accounts, sessions, manage, overview, search, detail(String), edit(String)
        case backup, add, cookies(String), proxyPool, accountProxy(String), quota(String), tasks(String), approvals(String), harkReplies(String), compose
        case network, diagnostics(String), models(String)
    }

    enum SearchScope: String, CaseIterable {
        case all = "全部", sessions = "会话", accounts = "账号"
    }

    @Published var page: Page = .accounts
    @Published var query = ""
    @Published var searchScope: SearchScope = .all {
        didSet { loadSearchThreadsIfNeeded() }
    }
    @Published var provider = "muse"
    @Published var notice: String?
    #if DEBUG && targetEnvironment(simulator) && DIEHAO_SESSION_TESTS
    @Published var fixtureStatus: String?
    #endif
    @Published private(set) var accounts: [Account] = []
    @Published private var groupCatalog: [String: [String]] = [:]
    var groups: [String] { groups(for: provider) }

    func groups(for provider: String) -> [String] { groupCatalog[provider] ?? [] }
    @Published private(set) var conflicts: [Conflict] = []
    @Published private(set) var threads: [Thread] = []
    @Published private(set) var searchThreadsRefreshing = false
    @Published private(set) var failedSearchAccounts = Set<String>()
    @Published private(set) var activeKey: String?
    @Published private(set) var switchingKey: String?
    @Published private(set) var taskActivity: [String: String] = [:]
    @Published private(set) var accountRefresh: [String: String] = [:]
    @Published var proxyFaults: [String: String] = [:]
    @Published var drafts: [String: ConversationDraft] = [:]
    @Published private(set) var busy = false
    @Published var topInset: CGFloat = 112
    @Published var bottomInset: CGFloat = 95

    let sessions: ManagerSessions
    var updateNavigation: (() -> Void)?
    private var searchReturn: Page = .accounts
    private var accountDetailReturn: Page = .accounts
    private var searchRequestedThreads = false
    private var searchGeneration = UUID()
    private let cache: ManagerSessionCache
    private var sessionReads: [String: (id: UUID, task: Task<String?, Never>)] = [:]
    private var foregroundLoop: Task<Void, Never>?
    private var proxySubscriptionRefresh: Task<Void, Never>?
    private var nextProxySubscriptionCheck = ContinuousClock.now
    private var notificationActions: Task<Void, Never>?
    private var taskIndex = 0
    private var taskRetry: [String: ContinuousClock.Instant] = [:]
    private var taskFailures: [String: Int] = [:]
    private var taskSamples: [String: (activity: String, source: String, observed: ContinuousClock.Instant)] = [:]
    @Published private(set) var accountRefreshRunning = false
    private var pendingCleanup = Set<String>()
    private var avatarImages: [String: UIImage] = [:]

    init(sessions: ManagerSessions) {
        self.sessions = sessions
        cache = ManagerSessionCache(nextTo: sessions.accountFile)
    }

    func apply(_ payload: [String: Any], selectProvider: Bool = false, updateSession: Bool = true) {
        if selectProvider, let selected = payload["selectedProviderId"] as? String { provider = selected }
        if updateSession, payload["activeAccount"] != nil, payload["switchingAccount"] != nil {
            activeKey = Self.sessionKey(payload["activeAccount"])
            switchingKey = Self.sessionKey(payload["switchingAccount"])
        }
        let previousEligible = eligibleKeys
        accounts = (payload["accounts"] as? [[String: Any]] ?? []).compactMap(Account.init)
        let urls = Set(accounts.compactMap(\.avatarURL))
        avatarImages = avatarImages.filter { urls.contains($0.key) }
        groupCatalog = payload["accountGroups"] as? [String: [String]] ?? [:]
        conflicts = (payload["conflicts"] as? [[String: Any]] ?? []).compactMap { row in
            guard let id = row["uuid"] as? String, let providers = row["providers"] as? [String] else { return nil }
            return Conflict(id: id, providers: providers)
        }
        pendingCleanup = Set((payload["pendingCleanup"] as? [[String: String]] ?? []).compactMap { $0["uuid"] })
        if let message = payload["notice"] as? String { notice = message }
        let eligible = eligibleKeys
        let keys = Set(accounts.map(\.key))
        drafts = drafts.filter { keys.contains($0.key) }
        proxyFaults = proxyFaults.filter { keys.contains($0.key) }
        cache.removeUnavailable(eligible: eligible)
        for (key, read) in sessionReads where !eligible.contains(key) { read.task.cancel() }
        sessionReads = sessionReads.filter { eligible.contains($0.key) }
        failedSearchAccounts.formIntersection(eligible)
        taskActivity = taskActivity.filter { eligible.contains($0.key) }
        taskRetry = taskRetry.filter { eligible.contains($0.key) }
        taskFailures = taskFailures.filter { eligible.contains($0.key) }
        taskSamples = taskSamples.filter { eligible.contains($0.key) }
        loadThreads()
        updateNavigation?()
        if !eligible.subtracting(previousEligible).isEmpty { Task { await migrateSessionsCache() } }
    }

    private static func sessionKey(_ value: Any?) -> String? {
        guard let row = value as? [String: String], let provider = row["providerId"], let id = row["uuid"] else { return nil }
        return provider + ":" + id.lowercased()
    }

    func avatar(for account: Account) -> UIImage? {
        guard let url = account.avatarURL else { return nil }
        if let existing = avatarImages[url] { return existing }
        guard url.utf8.count < 80_000, url.hasPrefix("data:image/"), let comma = url.firstIndex(of: ","),
              url[..<comma].hasSuffix(";base64"), let bytes = Data(base64Encoded: String(url[url.index(after: comma)...])),
              let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways as String: true,
                kCGImageSourceCreateThumbnailWithTransform as String: true,
                kCGImageSourceThumbnailMaxPixelSize as String: 105
              ] as CFDictionary) else { return nil }
        let thumbnail = UIImage(cgImage: image)
        avatarImages[url] = thumbnail
        return thumbnail
    }

    func reload() throws {
        apply(try ManagerSnapshot.load(from: sessions.accountFile).payload, updateSession: false)
    }

    var visibleAccounts: [Account] { accounts.filter { $0.provider == provider } }
    var selectedName: String { provider == "muse" ? "Muse" : "Hark" }

    func account(_ key: String) -> Account? { accounts.first { $0.key == key } }

    func navigate(_ to: Page) {
        page = to
        notice = nil
        updateNavigation?()
    }

    func showAccountDetail(_ key: String) {
        accountDetailReturn = page == .search ? .search : .accounts
        navigate(.detail(key))
    }

    var glassPage: ManagerGlassLayout.Page {
        switch page {
        case .accounts: return .accounts
        case .sessions: return .sessions
        case .manage: return .manage
        case .overview: return .overview
        case .search: return .search
        case .detail, .edit, .backup, .add, .cookies, .proxyPool, .accountProxy, .quota, .tasks, .approvals, .harkReplies, .compose,
             .network, .diagnostics, .models: return .detail
        }
    }

    func handleNavigation(_ event: [String: String]) {
        if busy, event["action"] != "insets" { return }
        switch event["action"] {
        case "accounts": navigate(.accounts)
        case "sessions":
            navigate(.sessions)
            Task { await refreshThreads() }
        case "manage": navigate(.manage)
        case "overview": navigate(.overview)
        case "search":
            guard page != .search else { return }
            searchReturn = page
            searchGeneration = UUID()
            searchRequestedThreads = false
            searchThreadsRefreshing = false
            failedSearchAccounts = []
            query = ""
            searchScope = .all
            navigate(.search)
        case "query":
            query = event["value"] ?? ""
            loadSearchThreadsIfNeeded()
        case "cancelSearch":
            query = ""
            navigate(searchReturn)
        case "provider":
            guard let value = event["value"], ["muse", "hark"].contains(value), value != provider else { return }
            provider = value
            perform { try self.reload() }
            if page == .sessions { Task { await refreshThreads() } }
        case "addAccount": navigate(.add)
        case "compose": navigate(.compose)
        case "back":
            switch page {
            case .edit(let key), .cookies(let key), .accountProxy(let key), .quota(let key), .tasks(let key), .approvals(let key),
                 .harkReplies(let key), .diagnostics(let key), .models(let key):
                navigate(.detail(key))
            case .detail:
                let destination = accountDetailReturn
                accountDetailReturn = .accounts
                navigate(destination)
            case .proxyPool, .backup, .network: navigate(.manage)
            default: navigate(.accounts)
            }
        case "insets":
            let top = event["top"].flatMap(Double.init).map { CGFloat($0) }
            let bottom = event["bottom"].flatMap(Double.init).map { CGFloat($0) }
            DispatchQueue.main.async { [weak self] in
                if let top, self?.topInset != top { self?.topInset = top }
                if let bottom, self?.bottomInset != bottom { self?.bottomInset = bottom }
            }
        default: break
        }
    }

    func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else {
            notice = "正在处理上一项操作，请稍候。"
            return
        }
        busy = true
        updateNavigation?()
        Task {
            defer {
                busy = false
                updateNavigation?()
            }
            do { try await operation() }
            catch { notice = error.localizedDescription }
        }
    }

    func refreshThreads() async {
        let requestedProvider = provider
        let failures = await refreshThreadLists(visibleAccounts)
        if provider == requestedProvider, let last = failures.last { notice = last.message }
    }

    private func loadSearchThreadsIfNeeded() {
        guard page == .search, searchScope != .accounts, !searchRequestedThreads,
              !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        Task { await refreshSearchThreads() }
    }

    func refreshSearchThreads() async {
        await refreshSearchThreads(read: refreshThreadLists)
    }

    func refreshSearchThreads(read: ([Account]) async -> [(key: String, message: String)]) async {
        guard page == .search, searchScope != .accounts, !searchThreadsRefreshing else { return }
        let generation = searchGeneration
        searchRequestedThreads = true
        searchThreadsRefreshing = true
        let targets = failedSearchAccounts.isEmpty ? accounts : accounts.filter { failedSearchAccounts.contains($0.key) }
        let failures = await read(targets)
        guard generation == searchGeneration else { return }
        failedSearchAccounts = Set(failures.map { $0.key })
        searchThreadsRefreshing = false
    }

    private func refreshThreadLists(_ candidates: [Account]) async -> [(key: String, message: String)] {
        var failures: [(key: String, message: String)] = []
        for account in candidates {
            guard !Task.isCancelled else { break }
            guard eligibleKeys.contains(account.key) else { continue }
            let task = sessionReads[account.key]?.task ?? startThreadRead(account)
            if let message = await task.value, !Task.isCancelled, eligibleKeys.contains(account.key) {
                failures.append((account.key, message))
            }
        }
        return failures
    }

    private func startThreadRead(_ account: Account) -> Task<String?, Never> {
        let id = UUID()
        let task = Task<String?, Never> { @MainActor in
            defer {
                if sessionReads[account.key]?.id == id { sessionReads[account.key] = nil }
            }
            do {
                let rows = try await sessions.list(provider: account.provider, uuid: account.id)
                guard !Task.isCancelled, sessionReads[account.key]?.id == id,
                      eligibleKeys.contains(account.key) else { return nil }
                cache.replace(key: account.key, items: rows)
                loadThreads()
                return nil
            } catch {
                guard !Task.isCancelled, sessionReads[account.key]?.id == id else { return nil }
                return error.localizedDescription
            }
        }
        sessionReads[account.key] = (id, task)
        return task
    }

    private var eligibleKeys: Set<String> { Set(accounts.filter(\.authenticated).map(\.key)) }

    func migrateSessionsCache() async {
        #if DEBUG && targetEnvironment(simulator) && DIEHAO_SESSION_TESTS
        if let stage = ProcessInfo.processInfo.environment["DIEHAO_LEGACY_CACHE_FIXTURE"], stage != "read" { return }
        #endif
        await cache.migrateLegacy(eligible: { self.eligibleKeys }, known: { Set(self.accounts.map(\.key)) })
        loadThreads()
    }

    private func loadThreads() {
        threads = accounts.filter(\.authenticated).flatMap { account in
            cache.entries(key: account.key).compactMap { row in
                guard let id = row["id"] as? String, let title = row["title"] as? String else { return nil }
                let updatedAt = (row["updatedAtMs"] as? NSNumber)?.doubleValue ?? 0
                return Thread(account: account, threadID: id, title: title, updatedAt: updatedAt)
            }
        }.sorted { $0.updatedAt > $1.updatedAt }
    }

    func edit(_ account: Account, alias: String, group: String, timezone: String, language: String) throws {
        try ManagerSnapshot.editFile(sessions.accountFile) {
            try $0.edit(provider: account.provider, id: account.id, alias: alias, group: group,
                        timezone: timezone, language: language)
        }
        try reload()
        navigate(.detail(account.key))
    }

    func foreground() {
        checkProxySubscriptions()
        sessions.triggerQuotaSync(force: false)
        processApprovalActions()
        Task { await migrateSessionsCache() }
        guard foregroundLoop == nil else { return }
        foregroundLoop = Task { [weak self] in
            var nextQuota = ContinuousClock.now.advanced(by: .seconds(60))
            while !Task.isCancelled, self != nil {
                await self?.pollForegroundTask()
                guard !Task.isCancelled else { return }
                if ContinuousClock.now >= nextQuota {
                    self?.checkProxySubscriptions()
                    let minutes = RecentAccountPages.networkPreferences(isolate: nil, quotaMinutes: nil)["quotaMinutes"] as? Int ?? 0
                    if minutes > 0 { self?.sessions.triggerQuotaSync(force: false) }
                    nextQuota = ContinuousClock.now.advanced(by: .seconds(60))
                }
                do { try await Task.sleep(for: .seconds(15)) }
                catch { return }
            }
        }
    }

    private func checkProxySubscriptions() {
        guard proxySubscriptionRefresh == nil, ContinuousClock.now >= nextProxySubscriptionCheck else { return }
        proxySubscriptionRefresh = Task { [weak self] in
            guard let self else { return }
            if await sessions.refreshForegroundProxySubscriptions() {
                nextProxySubscriptionCheck = ContinuousClock.now.advanced(by: .seconds(30 * 60))
            }
            proxySubscriptionRefresh = nil
        }
    }

    func background() {
        proxySubscriptionRefresh?.cancel()
        foregroundLoop?.cancel()
        foregroundLoop = nil
    }

    func processApprovalActions() {
        guard notificationActions == nil else { return }
        notificationActions = Task {
            defer { notificationActions = nil }
            let result = await sessions.processApprovalNotificationActions()
            if !result.isEmpty { notice = result.joined(separator: " · ") }
        }
    }

    private func pollForegroundTask() async {
        guard !accountRefreshRunning, UIApplication.shared.applicationState == .active,
              !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        if case .tasks = page { return }
        let now = ContinuousClock.now
        let candidates = accounts.filter { $0.authenticated && $0.taskNotifications && (taskRetry[$0.key] ?? now) <= now }
        guard !candidates.isEmpty else { return }
        let account = candidates[taskIndex % candidates.count]
        taskIndex = (taskIndex + 1) % max(1, accounts.count)
        let prior = taskActivity[account.key]
        let tier = prior == "working" ? "live" : prior == "idle" && taskSamples[account.key] == nil ? "idle" : "watch"
        do {
            let observation = try await sessions.observeTasks(provider: account.provider, uuid: account.id,
                timezone: TimeZone.current.identifier, tier: tier, automatic: true)
            try Task.checkCancellation()
            guard eligibleKeys.contains(account.key) else { return }
            let status = observation["activity"] as? String ?? "unknown"
            guard status != "unknown", observation["observedAtMs"] is NSNumber,
                  let source = observation["source"] as? String else { throw SessionError(message: "暂无可用任务事件") }
            let observed = ContinuousClock.now
            if prior == status {
                taskSamples[account.key] = nil
            } else if let sample = taskSamples[account.key], sample.activity == status, sample.source == source {
                if sample.observed.duration(to: observed) >= .seconds(5) {
                    taskActivity[account.key] = status
                    taskSamples[account.key] = nil
                }
            } else {
                taskActivity[account.key] = "unknown"
                taskSamples[account.key] = (status, source, observed)
            }
            taskFailures[account.key] = nil
            let seconds = taskSamples[account.key] != nil || status == "working" ? 10 : status == "approval" ? 25 : 60
            taskRetry[account.key] = observed.advanced(by: .seconds(seconds))
        } catch {
            guard !Task.isCancelled, eligibleKeys.contains(account.key) else { return }
            taskActivity[account.key] = "unknown"
            taskSamples[account.key] = nil
            let failures = min(5, (taskFailures[account.key] ?? 0) + 1)
            taskFailures[account.key] = failures
            taskRetry[account.key] = ContinuousClock.now.advanced(by: .seconds(min(180, 15 * (1 << failures))))
        }
    }

    func refreshAccounts() async {
        guard page == .accounts, !accountRefreshRunning, !busy else { return }
        let selected = provider
        let available = visibleAccounts
        let targets = available.filter { account in
            account.authenticated && !pendingCleanup.contains(account.id) && !conflicts.contains { $0.id == account.id }
        }
        guard !targets.isEmpty else {
            accountRefresh[selected] = available.isEmpty ? "暂无账号可刷新。" : "\(available.count) 个账号待登录或暂不可用。"
            return
        }
        accountRefreshRunning = true
        defer { accountRefreshRunning = false }
        let total = targets.count
        let skipped = available.count - total
        var counts: [RefreshStage: RefreshCount] = [:]
        func publish(_ status: String, finished: Bool = false) {
            var parts = [status]
            for stage in RefreshStage.allCases {
                let count = counts[stage, default: RefreshCount()]
                let progress = finished ? "" : "（已检查 \(count.completed)/\(total)）"
                parts.append("\(stage.rawValue) \(count.succeeded)/\(total)\(progress)")
            }
            if skipped > 0 { parts.append("跳过 \(skipped)") }
            if finished {
                for stage in RefreshStage.allCases {
                    if let failure = counts[stage]?.firstFailure { parts.append("\(stage.rawValue)：\(failure)") }
                }
            }
            accountRefresh[selected] = parts.joined(separator: " · ")
        }
        func record(_ stage: RefreshStage, failure: String?) {
            var count = counts[stage, default: RefreshCount()]
            count.completed += 1
            if let failure {
                if count.firstFailure == nil { count.firstFailure = failure }
            } else { count.succeeded += 1 }
            counts[stage] = count
            publish("正在刷新")
        }
        publish("正在刷新")
        await withTaskGroup(of: (RefreshStage, String?).self) { group in
            // Run the three independent checks concurrently for one account at a time.
            for account in targets {
                guard !Task.isCancelled else { break }
                for stage in RefreshStage.allCases {
                    group.addTask { @MainActor in
                        do {
                            try await self.refreshAccount(account, stage: stage)
                            return (stage, nil)
                        } catch let error as SessionError {
                            return (stage, error.message)
                        } catch {
                            return (stage, Task.isCancelled ? "已取消。" : "检查未完成。")
                        }
                    }
                }
                for _ in RefreshStage.allCases {
                    if let (stage, failure) = await group.next() { record(stage, failure: failure) }
                }
            }
        }
        let succeeded = counts.values.reduce(0) { $0 + $1.succeeded }
        let status = Task.isCancelled ? "刷新已取消" : succeeded == total * RefreshStage.allCases.count ? "刷新完成" :
            succeeded == 0 ? "刷新未成功" : "刷新完成，部分未成功"
        publish(status, finished: true)
    }

    private func refreshAccount(_ account: Account, stage: RefreshStage) async throws {
        try Task.checkCancellation()
        guard eligibleKeys.contains(account.key) else { throw SessionError(message: "账号已不可用。") }
        let timezone = account.timezone.isEmpty ? TimeZone.current.identifier : account.timezone
        switch stage {
        case .quota:
            guard try await refreshQuota(account) else {
                throw SessionError(message: "本次未观测到额度使用量。")
            }
        case .unread:
            _ = try await sessions.refreshUnread(provider: account.provider, uuid: account.id, timezone: timezone)
        case .tasks:
            let result = try await sessions.observeTasks(provider: account.provider, uuid: account.id,
                timezone: timezone, tier: "idle", automatic: false)
            guard let status = result["activity"] as? String, status != "unknown",
                  result["observedAtMs"] is NSNumber, eligibleKeys.contains(account.key) else {
                throw SessionError(message: "任务状态暂不可判定。")
            }
            taskActivity[account.key] = status
            taskSamples[account.key] = nil
        }
    }

    func refreshQuota(_ account: Account) async throws -> Bool {
        if account.provider == "muse" {
            let file = try ManagerAccountFile.load(sessions.accountFile)
            let routing = try file.authenticatedRouting(provider: account.provider, id: account.id)
            let response = try await sessions.nativeQuota(uuid: account.id)
            if response["ok"] as? Bool == true,
               (response["quota"] as? [String: Any])?["usageObserved"] as? Bool == true { return true }
            try Task.checkCancellation()
            let current = try ManagerAccountFile.load(sessions.accountFile)
            guard try current.authenticatedRouting(provider: account.provider, id: account.id) == routing else {
                throw SessionError(message: "账号设置有变化，额度同步已停止。")
            }
            let fallback = try await sessions.refreshPageQuotas(provider: account.provider, fresh: true, accountID: account.id)
            if fallback.first?["proxy"] as? String == "blocked" || fallback.first?["proxy"] as? String == "push_failed" {
                throw SessionError(message: "账号代理不可用，网页额度读取已停止。")
            }
            let final = try ManagerAccountFile.load(sessions.accountFile)
            guard try final.authenticatedRouting(provider: account.provider, id: account.id) == routing else {
                throw SessionError(message: "账号设置或登录态有变化，额度同步已停止。")
            }
            let index = try final.index(provider: account.provider, id: account.id)
            let quota = final.accounts[index]["quotaObservation"] as? [String: Any]
            return ["updated", "unchanged"].contains(fallback.first?["quota"] as? String ?? "") &&
                quota?["source"] as? String == "page" && quota?["percentUsed"] != nil
        } else {
            let rows = try await sessions.refreshPageQuotas(provider: account.provider, fresh: true, accountID: account.id)
            guard ["updated", "unchanged"].contains(rows.first?["quota"] as? String ?? "") else {
                throw SessionError(message: "网页额度未更新。")
            }
            return true
        }
    }
}

@MainActor
struct NativeManagerView: View {
    @ObservedObject var manager: NativeManager
    @State private var groupFilters: [String: String] = [:]
    @State private var reordering = false
    @State private var showDiagnostics = false
    @State private var showAcceptance = false
    @State private var removing: NativeManager.Account?
    @State private var conflictChoice: (String, String)?
    @State private var groupToDelete: String?
    @State private var latestRelease: ManagerPlatform.Update?
    @State private var museStopThread: NativeManager.Thread?
    @State private var artifactThread: String?
    @State private var artifactNames: [String] = []
    @State private var artifactUnscoped = 0
    @State private var pullDistance = 0
    @State private var pulling = false
    private let refreshThreshold = 60

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text(title).font(.title.bold()).accessibilityAddTraits(.isHeader)
                #if DEBUG && targetEnvironment(simulator) && DIEHAO_SESSION_TESTS
                if let status = manager.fixtureStatus { Text(status) }
                #endif
                if let message = manager.notice {
                    Text(message).font(.subheadline).foregroundStyle(.secondary).textSelection(.enabled)
                    Button("关闭提示") { manager.notice = nil }.font(.caption)
                }
                if !manager.conflicts.isEmpty {
                    Text("请先处理账号 UUID 归属冲突。").foregroundStyle(.orange)
                    ForEach(manager.conflicts) { conflict in
                        Menu("选择保留此 UUID 的服务") {
                            ForEach(conflict.providers, id: \.self) { provider in
                                Button(provider == "muse" ? "Muse" : "Hark") { conflictChoice = (provider, conflict.id) }
                            }
                        }
                    }
                }
                content
            }
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, 16)
            .padding(.top, manager.topInset)
            .padding(.bottom, manager.bottomInset)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollBounceBehavior(.always, axes: .vertical)
        .onScrollGeometryChange(for: Int.self) { geometry in
            Self.overscroll(geometry)
        } action: { _, distance in
            pullDistance = distance
        }
        .onScrollPhaseChange { previous, phase, context in
            pulling = phase == .interacting
            if manager.page == .accounts, previous == .interacting, phase != .interacting,
               max(pullDistance, Self.overscroll(context.geometry)) >= refreshThreshold {
                Task { await manager.refreshAccounts() }
            }
        }
        .foregroundStyle(NativeManagerPalette.ink)
        .tint(NativeManagerPalette.blue)
        .background(LinearGradient(stops: [.init(color: NativeManagerPalette.wash, location: 0),
            .init(color: NativeManagerPalette.page, location: 0.48)], startPoint: .topLeading, endPoint: .bottomTrailing))
        .sheet(isPresented: $reordering) { NativeAccountOrderView(manager: manager) }
        #if (DEBUG || DIEHAO_DIAGNOSTICS) && !DIEHAO_ORIGINAL_MANAGER
        .sheet(isPresented: $showDiagnostics) { DiagnosticView() }
        .sheet(isPresented: $showAcceptance) { AcceptanceCenterView() }
        #endif
        .confirmationDialog("从本机移除账号", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("移除", role: .destructive) {
                guard let account = removing else { return }
                manager.perform {
                    try await manager.sessions.removeAccount(provider: account.provider, id: account.id)
                    try manager.reload()
                    manager.navigate(.accounts)
                }
            }
        } message: {
            Text("叠号会清除此账号在本机的登录状态。")
        }
        .confirmationDialog("确认账号归属", isPresented: Binding(get: { conflictChoice != nil }, set: { if !$0 { conflictChoice = nil } }), titleVisibility: .visible) {
            Button("保留所选服务的登录状态") {
                guard let (provider, id) = conflictChoice else { return }
                manager.perform {
                    try ManagerSnapshot.editFile(manager.sessions.accountFile) { try $0.resolveConflict(provider: provider, id: id) }
                    try manager.reload()
                }
            }
        }
        .confirmationDialog("删除空分组", isPresented: Binding(get: { groupToDelete != nil }, set: { if !$0 { groupToDelete = nil } }), titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                guard let name = groupToDelete else { return }
                manager.perform {
                    try ManagerSnapshot.editFile(manager.sessions.accountFile) { try $0.deleteGroup(provider: manager.provider, name: name) }
                    try manager.reload()
                }
            }
        }
        .alert("在 Muse 停止生成", isPresented: Binding(
            get: { museStopThread != nil }, set: { if !$0 { museStopThread = nil } }
        ), presenting: museStopThread) { thread in
            Button("打开该会话") {
                manager.perform {
                    try await manager.sessions.openThread(provider: "muse", uuid: thread.account.id, id: thread.threadID)
                }
            }
            Button("返回", role: .cancel) {}
        } message: { thread in
            Text("账号：\(thread.account.alias)\n会话：\(thread.title)\n生成中可点 Muse 输入区的「停止」。请在该会话核对最终显示的回复。")
        }
    }

    private var title: String {
        switch manager.page {
        case .accounts: return "账号"
        case .sessions: return "最近会话"
        case .manage: return "管理"
        case .overview: return "总览"
        case .search: return "搜索"
        case .detail(let key): return manager.account(key)?.alias ?? "账号详情"
        case .edit: return "备注、分组与时区"
        case .add: return "新增账号"
        case .cookies: return "登录恢复"
        case .proxyPool: return "代理池"
        case .backup: return "备份与迁移"
        case .accountProxy: return "账号代理"
        case .quota: return "账号额度"
        case .tasks: return "任务与通知"
        case .approvals: return "审批"
        case .harkReplies: return "回复补同步"
        case .network: return "网络设置"
        case .diagnostics: return "账号诊断"
        case .models: return "模型指纹"
        case .compose: return "新建对话"
        }
    }

    private static func overscroll(_ geometry: ScrollGeometry) -> Int {
        Int(max(0, -(geometry.contentOffset.y + geometry.contentInsets.top)))
    }

    @ViewBuilder private var content: some View {
        switch manager.page {
        case .accounts:
            Text(pulling && pullDistance > 5 && !manager.accountRefreshRunning ?
                (pullDistance >= refreshThreshold ? "松开刷新" : "下拉刷新") :
                (manager.accountRefresh[manager.provider] ?? "下拉刷新"))
                .font(.footnote).foregroundStyle(.secondary)
                .accessibilityIdentifier("accounts.refresh.status")
                .accessibilityAction(named: Text("刷新账号")) { Task { await manager.refreshAccounts() } }
            if manager.visibleAccounts.isEmpty {
                Text("暂无 \(manager.selectedName) 账号").foregroundStyle(.secondary)
                row("新增账号", icon: "person.badge.plus") { manager.navigate(.add) }
            } else {
                let provider = manager.provider
                let group = groupFilters[provider]
                let matching = manager.visibleAccounts.filter { group == nil || $0.group == group }
                HStack {
                    Menu {
                        Button("全部账号") { groupFilters[provider] = nil }
                        Button("未分组") { groupFilters[provider] = "" }
                        ForEach(manager.groups, id: \.self) { name in
                            Button(name) { groupFilters[provider] = name }
                        }
                    } label: {
                        Label((group.map { $0.isEmpty ? "未分组" : $0 } ?? "全部账号") + " \(matching.count)",
                              systemImage: "chevron.down").font(.headline)
                    }.accessibilityLabel("账号分组")
                    Spacer()
                    Button("排序") { reordering = true }.disabled(manager.busy)
                }
                if matching.isEmpty { Text("没有匹配的账号").foregroundStyle(.secondary) }
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(matching, id: \.key) { account in
                        accountRow(account)
                        if account.key != matching.last?.key {
                            Rectangle().fill(NativeManagerPalette.line).frame(height: 1)
                        }
                    }
                }
            }
        case .sessions:
            threadRows(manager.threads.filter { $0.account.provider == manager.provider })
            row("刷新", icon: "arrow.clockwise") { manager.perform { await manager.refreshThreads() } }
        case .manage:
            #if (DEBUG || DIEHAO_DIAGNOSTICS) && !DIEHAO_ORIGINAL_MANAGER
            row("日常故障诊断", icon: "waveform.path.ecg") { showDiagnostics = true }
            row("开发者验收", icon: "checklist") { showAcceptance = true }
            #endif
            row("备份与迁移", icon: "externaldrive") { manager.navigate(.backup) }
            row("代理池", icon: "network") { manager.navigate(.proxyPool) }
            row("网络设置", icon: "gearshape") { manager.navigate(.network) }
            row("检查更新", icon: "arrow.down.circle") {
                manager.perform {
                    let update = try await ManagerPlatform.checkUpdate()
                    latestRelease = update
                    manager.notice = update.hasUpdate ? "发现新版本 \(update.latestVersion)" : "当前已是最新版本"
                }
            }
            if let update = latestRelease, update.hasUpdate {
                if !update.releaseNotes.isEmpty {
                    Text(update.releaseNotes).font(.subheadline).textSelection(.enabled)
                }
                row("打开发布页", icon: "arrow.up.right.square") {
                    manager.perform { try await ManagerPlatform.openExternal(update.releasePageUrl) }
                }
                if let url = update.downloadUrl {
                    row("打开 IPA 下载链接", icon: "arrow.down.circle") {
                        manager.perform { try await ManagerPlatform.openExternal(url) }
                    }
                }
            }
            row("打开官网", icon: "safari") {
                manager.perform {
                    try await ManagerPlatform.openExternal(manager.provider == "muse" ? "https://muse.ai/" : "https://hark.com/")
                }
            }
            row("本机数据保护", icon: "lock.shield") {
                manager.perform {
                    let report = try ManagerPlatform.protectAccountFiles(manager.sessions.accountFile)
                    let rows = report["files"] as? [[String: String]] ?? []
                    manager.notice = rows.compactMap { item in
                        guard let name = item["file"], let status = item["status"] else { return nil }
                        return name + " · " + status
                    }.joined(separator: "\n")
                }
            }
            ForEach(manager.groups.filter { group in !manager.visibleAccounts.contains(where: { $0.group == group }) }, id: \.self) { group in
                row("删除空分组「\(group)」", icon: "folder.badge.minus") { groupToDelete = group }
            }
        case .overview:
            let unread = manager.visibleAccounts.filter(\.unread)
            let working = manager.visibleAccounts.filter { manager.taskActivity[$0.key] == "working" }
            let attention = manager.visibleAccounts.filter {
                manager.proxyFaults[$0.key] != nil || $0.authState == "logged_out" || ($0.provider == "muse" && $0.pendingApprovals > 0)
            }
            if !attention.isEmpty {
                Text("需要处理").font(.headline)
                ForEach(attention, id: \.key) { account in
                    if let fault = manager.proxyFaults[account.key] {
                        row(account.alias + " · " + fault, icon: "network.slash") { manager.navigate(.accountProxy(account.key)) }
                    }
                    if account.authState == "logged_out" {
                        row(account.alias + " · 需要重新登录", icon: "person.badge.key") { manager.navigate(.cookies(account.key)) }
                    } else if account.provider == "muse" && account.pendingApprovals > 0 {
                        row(account.alias + " · \(account.pendingApprovals) 项待审批", icon: "checkmark.shield") { manager.navigate(.approvals(account.key)) }
                    }
                }
            }
            if !unread.isEmpty {
                Text("未读回复").font(.headline)
                ForEach(unread, id: \.key) { accountRow($0) }
            }
            if !working.isEmpty {
                Text("进行中的任务").font(.headline)
                ForEach(working, id: \.key) { account in
                    row(account.alias, icon: "bell") { manager.navigate(.tasks(account.key)) }
                }
            }
            if unread.isEmpty && working.isEmpty && attention.isEmpty { Text("当前没有需要跟进的事项").foregroundStyle(.secondary) }
        case .search:
            let query = manager.query.trimmingCharacters(in: .whitespacesAndNewlines)
            Picker("结果类型", selection: $manager.searchScope) {
                ForEach(NativeManager.SearchScope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            if !query.isEmpty {
                if manager.searchScope != .sessions {
                    ForEach(manager.accounts.filter { "\($0.alias) \($0.group)".localizedCaseInsensitiveContains(query) }, id: \.key) {
                        accountRow($0)
                    }
                }
                if manager.searchScope != .accounts {
                    if manager.searchThreadsRefreshing {
                        ProgressView("正在搜索两项服务的会话")
                    } else if !manager.failedSearchAccounts.isEmpty {
                        Text("\(manager.failedSearchAccounts.count) 个账号暂时无法读取，已保留缓存结果。")
                            .font(.footnote).foregroundStyle(.secondary)
                        row("重试会话搜索", icon: "arrow.clockwise") { Task { await manager.refreshSearchThreads() } }
                    }
                    threadRows(manager.threads.filter { "\($0.title) \($0.account.alias) \($0.account.provider)".localizedCaseInsensitiveContains(query) })
                }
            }
        case .detail(let key):
            if let account = manager.account(key) { detail(account) }
        case .edit(let key):
            if let account = manager.account(key) { NativeAccountEditor(manager: manager, account: account).id(key) }
        case .add: NativeAccountEditor(manager: manager, account: nil).id(manager.provider)
        case .cookies(let key):
            if let account = manager.account(key) { NativeCookieView(manager: manager, account: account).id(key) }
        case .proxyPool: NativeProxyView(manager: manager, account: nil)
        case .backup: NativeBackupView(manager: manager)
        case .accountProxy(let key):
            if let account = manager.account(key) { NativeProxyView(manager: manager, account: account).id(key) }
        case .quota(let key):
            if let account = manager.account(key) {
                Text(account.quota ?? "尚未同步").font(.title2)
                if let detail = account.quotaDetail {
                    if let plan = detail["planLabel"] as? String { Text(plan).font(.headline) }
                    if let extra = detail["extraValue"] as? String { LabeledContent("额外额度", value: extra) }
                }
                if let quota = account.quotaObservation {
                    let last = (quota["checkedAtMs"] as? NSNumber)?.doubleValue
                    let reset = (quota["resetsAtMs"] as? NSNumber)?.doubleValue
                    let now = Date.now.timeIntervalSince1970 * 1_000
                    let stale = quota["stale"] as? Bool == true || last.map { now - $0 > 600_000 } == true ||
                        reset.map { $0 <= now } == true
                    let syncStatus = quota["usageNotObserved"] as? Bool == true
                        ? (last == nil ? "本次未观测到使用量" : "本次未观测到使用量，保留上次记录")
                        : (stale ? "上次记录，待刷新" : "已同步")
                    LabeledContent("同步状态", value: syncStatus)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("同步状态")
                        .accessibilityValue(syncStatus)
                        .accessibilityIdentifier("account.quota.syncStatus")
                    LabeledContent("来源", value: quota["source"] as? String == "native" ? "原生接口" : "网页")
                    if let last { LabeledContent("最近更新", value: Date(timeIntervalSince1970: last / 1_000).formatted()) }
                    LabeledContent("窗口", value: quota["window"] as? String ?? "未观测")
                    if let reset { LabeledContent("重置时间", value: Date(timeIntervalSince1970: reset / 1_000).formatted()) }
                }
                row("刷新额度", icon: "arrow.clockwise") {
                    manager.perform {
                        manager.notice = "正在查询额度…"
                        let observed = try await manager.refreshQuota(account)
                        manager.notice = observed ? "额度已更新。" : "本次未观测到额度使用量。"
                    }
                }
            }
        case .tasks(let key):
            if let account = manager.account(key) { NativeTaskView(manager: manager, account: account).id(key) }
        case .approvals(let key):
            if let account = manager.account(key) { NativeApprovalView(manager: manager, account: account).id(key) }
        case .harkReplies(let key):
            if let account = manager.account(key) { NativeHarkReplies(manager: manager, account: account).id(key) }
        case .network: NativeNetworkSettings(manager: manager)
        case .diagnostics(let key):
            if let account = manager.account(key) { NativeAccountDiagnostics(manager: manager, account: account).id(key) }
        case .models(let key):
            if let account = manager.account(key) { NativeFingerprintHistory(manager: manager, account: account).id(key) }
        case .compose: NativeComposeView(manager: manager)
        }
    }

    private func detail(_ account: NativeManager.Account) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if account.authenticated {
                row("任务与通知", icon: "bell") { manager.navigate(.tasks(account.key)) }
                if account.provider == "muse" {
                    row("审批", icon: "checkmark.shield") { manager.navigate(.approvals(account.key)) }
                } else {
                    row("回复补同步", icon: "arrow.trianglehead.clockwise.rotate.90") { manager.navigate(.harkReplies(account.key)) }
                }
                row("账号额度", icon: "chart.bar") { manager.navigate(.quota(account.key)) }
                row("模型指纹", icon: "waveform.path") { manager.navigate(.models(account.key)) }
                row("账号诊断", icon: "waveform.path.ecg") { manager.navigate(.diagnostics(account.key)) }
                row("刷新未读", icon: "envelope.badge") {
                    manager.perform {
                        let count = try await manager.sessions.refreshUnread(provider: account.provider, uuid: account.id,
                            timezone: account.timezone.isEmpty ? TimeZone.current.identifier : account.timezone)
                        try manager.reload()
                        manager.notice = "未读回复 \(count) 条"
                    }
                }
            }
            row("登录恢复", icon: "person.badge.key") { manager.navigate(.cookies(account.key)) }
            row("账号代理", icon: "network") { manager.navigate(.accountProxy(account.key)) }
            row("备注、分组与时区", icon: "slider.horizontal.3") { manager.navigate(.edit(account.key)) }
            Button("从本机移除账号", role: .destructive) { removing = account }.padding(14)
        }
    }

    private func accountRow(_ account: NativeManager.Account) -> some View {
        let switching = manager.switchingKey == account.key
        let active = manager.activeKey == account.key
        return HStack(spacing: 12) {
            Button {
                manager.perform { try manager.sessions.open(provider: account.provider, id: account.id) }
            } label: {
                HStack(spacing: 9) {
                    let hark = account.provider == "hark"
                    Group {
                        if let photo = manager.avatar(for: account) {
                            Image(uiImage: photo).resizable().scaledToFill()
                        } else {
                            Text(String(account.alias.prefix(1)).uppercased()).font(.headline)
                                .foregroundStyle(account.autoAlias ? NativeManagerPalette.secondary :
                                    (hark ? NativeManagerPalette.hark : NativeManagerPalette.blue))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .frame(width: 35, height: 35)
                    .background(hark ? NativeManagerPalette.harkBackground : NativeManagerPalette.mist)
                    .clipShape(RoundedRectangle(cornerRadius: 11))
                    .overlay {
                        if switching {
                            ProgressView().controlSize(.small)
                                .frame(width: 35, height: 35)
                                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 11))
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if account.unread { accountDot(NativeManagerPalette.blue) }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if active { accountDot(account.authState == "logged_out" ? .gray : .green) }
                    }
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(account.alias).font(.subheadline.weight(.semibold)).foregroundStyle(NativeManagerPalette.ink)
                        Text(manager.page == .search ? (hark ? "Hark · " : "Muse · ") + accountStatus(account) : accountStatus(account))
                            .font(.caption).foregroundStyle(NativeManagerPalette.secondary)
                    }
                    Spacer()
                    if let quota = account.quota { Text(quota).font(.subheadline.monospacedDigit().weight(.semibold)) }
                }
                .frame(maxWidth: .infinity, minHeight: 59, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("manager.open.\(account.alias)")
            Button { manager.showAccountDetail(account.key) } label: {
                Image(systemName: "info.circle").foregroundStyle(NativeManagerPalette.secondary).frame(width: 44, height: 44)
            }
            .accessibilityLabel(account.alias + "详情")
        }
        .padding(.leading, 2).frame(minHeight: 59)
        .background(active || switching ? NativeManagerPalette.mist : .clear, in: RoundedRectangle(cornerRadius: 12))
        .contextMenu {
            Button("账号排序", systemImage: "arrow.up.arrow.down") { reordering = true }
        }
    }

    private func accountDot(_ color: Color) -> some View {
        Circle().fill(color)
            .overlay { Circle().strokeBorder(NativeManagerPalette.page, lineWidth: 1) }
            .frame(width: 8, height: 8)
    }

    private func accountStatus(_ account: NativeManager.Account) -> String {
        if manager.switchingKey == account.key { return "正在打开" }
        if let fault = manager.proxyFaults[account.key] { return fault }
        if account.authState == "logged_out" { return "需要重新登录" }
        if account.unread { return "回复未读" }
        if account.pendingApprovals > 0 { return "待审批" }
        if manager.taskActivity[account.key] == "working" { return "正在生成" }
        if manager.activeKey == account.key { return "当前会话" }
        return account.authenticated ? "已登录" : "登录状态待确认"
    }

    @ViewBuilder private func threadRows(_ threads: [NativeManager.Thread]) -> some View {
        ForEach(threads) { thread in
            VStack(alignment: .leading, spacing: 8) {
                let service = thread.account.provider == "muse" ? "Muse" : "Hark"
                let alias = manager.page == .search ? service + " · " + thread.account.alias : thread.account.alias
                let date = thread.updatedAt > 0 ? Date(timeIntervalSince1970: thread.updatedAt / 1_000).formatted(date: .abbreviated, time: .omitted) : nil
                let subtitle = date.map { alias + " · " + $0 } ?? alias
                row(thread.title, detail: subtitle, icon: "bubble.left") {
                    manager.perform {
                        try await manager.sessions.openThread(provider: thread.account.provider, uuid: thread.account.id, id: thread.threadID)
                    }
                }
                if thread.account.authenticated {
                    if thread.account.provider == "muse", UUID(uuidString: thread.threadID) != nil {
                        Button("在 Muse 停止生成") { museStopThread = thread }
                            .buttonStyle(.bordered)
                            .disabled(manager.busy)
                    }
                    Button(artifactThread == thread.id ? "收起产物" : "产物") {
                        if artifactThread == thread.id {
                            artifactThread = nil
                            artifactNames = []
                            return
                        }
                        manager.perform {
                            artifactThread = nil
                            let report = try await manager.sessions.threadArtifacts(provider: thread.account.provider,
                                uuid: thread.account.id, thread: thread.threadID)
                            artifactNames = report["names"] as? [String] ?? []
                            artifactUnscoped = report["unscoped"] as? Int ?? 0
                            artifactThread = thread.id
                        }
                    }.buttonStyle(.bordered)
                    if artifactThread == thread.id {
                        if artifactNames.isEmpty { Text("当前会话没有可核验的产物。").foregroundStyle(.secondary) }
                        ForEach(artifactNames, id: \.self) { Text($0).font(.subheadline) }
                        if artifactUnscoped > 0 { Text("\(artifactUnscoped) 项缺少可核对的会话归属。").font(.subheadline) }
                    }
                }
            }
        }
    }

    private func row(_ label: String, detail: String? = nil, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).foregroundStyle(NativeManagerPalette.blue).frame(width: 30)
                VStack(alignment: .leading, spacing: 3) {
                    Text(label).foregroundStyle(NativeManagerPalette.ink)
                    if let detail { Text(detail).font(.caption).foregroundStyle(NativeManagerPalette.secondary) }
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 11)
            .frame(minHeight: 56)
            .background(NativeManagerPalette.surface, in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
    }
}

@MainActor
private struct NativeAccountOrderView: View {
    @ObservedObject var manager: NativeManager
    @Environment(\.dismiss) private var dismiss
    @State private var order: [NativeManager.Account]
    @State private var error: String?
    private let provider: String

    init(manager: NativeManager) {
        self.manager = manager
        provider = manager.provider
        _order = State(initialValue: manager.visibleAccounts)
    }

    var body: some View {
        NavigationStack {
            List {
                if let error { Text(error).foregroundStyle(.secondary) }
                ForEach(order, id: \.key) { account in
                    Text(account.alias)
                }.onMove { source, destination in order.move(fromOffsets: source, toOffset: destination) }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("账号排序")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("完成", action: save) }
            }
        }
    }

    private func save() {
        do {
            let ids = order.map(\.id)
            try ManagerSnapshot.editFile(manager.sessions.accountFile) { try $0.reorder(provider: provider, ids: ids) }
            try manager.reload()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

@MainActor
private struct NativeNetworkSettings: View {
    @ObservedObject var manager: NativeManager
    @State private var isolated = false
    @State private var minutes = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle("强隔离模式", isOn: $isolated)
            Picker("自动同步额度", selection: $minutes) {
                Text("默认").tag(0)
                ForEach([5, 15, 30], id: \.self) { Text("\($0) 分钟").tag($0) }
            }
            Button("保存设置") {
                let result = RecentAccountPages.networkPreferences(isolate: isolated, quotaMinutes: minutes)
                apply(result)
                manager.notice = "网络设置已保存"
            }.buttonStyle(.borderedProminent)
        }.onAppear { apply(RecentAccountPages.networkPreferences(isolate: nil, quotaMinutes: nil)) }
    }

    private func apply(_ result: [String: Any]) {
        isolated = result["isolate"] as? Bool ?? false
        minutes = result["quotaMinutes"] as? Int ?? 0
    }
}

@MainActor
private struct NativeAccountDiagnostics: View {
    @ObservedObject var manager: NativeManager
    let account: NativeManager.Account
    @State private var result: [String: Any] = [:]
    @State private var protocolResult: [String: Any] = [:]
    @State private var confirmHark = false
    @State private var confirmIsolation = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            LabeledContent("账号", value: account.alias)
            LabeledContent("登录状态", value: account.authenticated ? "已登录" : "需要重新登录")
            if let proxy = result["proxy"] as? String { LabeledContent("代理", value: proxy) }
            if let network = result["network"] as? String { LabeledContent("网页同步", value: network) }
            if let quota = result["quota"] as? String { LabeledContent("额度", value: quota) }
            Button("检查账号") {
                manager.perform {
                    result = try await manager.sessions.refreshPageQuotas(provider: account.provider, fresh: true, accountID: account.id).first ?? [:]
                    try manager.reload()
                }
            }.buttonStyle(.borderedProminent)
            Button(account.provider == "hark" ? "Hark 原生检测" : "Muse 网关检测") {
                if account.provider == "hark" { confirmHark = true } else { probe() }
            }.buttonStyle(.bordered)
            if account.provider == "hark", ManagerPlatform.canVerifyHarkFingerprintIsolation {
                Button("验证 Hark 隔离发送") { confirmIsolation = true }.buttonStyle(.bordered)
            }
            if let status = protocolResult["status"] as? Int {
                LabeledContent("Noise 网关", value: "HTTP \(status) · \(protocolResult["milliseconds"] as? Int ?? 0) ms")
            }
            if let rest = protocolResult["restStatus"] as? Int {
                LabeledContent("REST", value: "HTTP \(rest)")
            }
            if let status = protocolResult["sseStatus"] as? Int {
                LabeledContent("SSE", value: "HTTP \(status) · \(protocolResult["sseFrames"] as? Int ?? 0) 帧")
            }
            if let status = protocolResult["pollStatus"] as? Int {
                LabeledContent("Poll", value: "HTTP \(status) · \(protocolResult["pollFrames"] as? Int ?? 0) 帧")
            }
            if let error = protocolResult["error"] as? String { Text(error).foregroundStyle(.secondary) }
        }.disabled(manager.busy)
            .confirmationDialog("检测 Hark 会话", isPresented: $confirmHark, titleVisibility: .visible) {
                Button("开始检测", action: probe)
            } message: {
                Text("对非主力测试账号进行只读检测，查看同步通道和状态。")
            }
            .confirmationDialog("验证 Hark 隔离发送", isPresented: $confirmIsolation, titleVisibility: .visible) {
                Button("用测试账号发送") {
                    manager.perform {
                        let verified = try await manager.sessions.verifyHarkIsolation(uuid: account.id)
                        manager.notice = verified ? "已收到与隔离发送关联的完整回复" : "发送或回复待核对，请在同一账号下重新检查。"
                    }
                }
            } message: {
                Text("仅使用非主力账号。首次检查会在新隔离会话发送一条消息。待核对时只读取回复。")
            }
    }

    private func probe() {
        manager.perform {
            protocolResult = try await manager.sessions.diagnose(provider: account.provider, uuid: account.id,
                timezone: account.timezone.isEmpty ? TimeZone.current.identifier : account.timezone)
        }
    }
}

@MainActor
private struct NativeFingerprintHistory: View {
    @ObservedObject var manager: NativeManager
    let account: NativeManager.Account
    @State private var run: Task<Void, Never>?
    @State private var confirm = false
    @State private var samples = 0

    var body: some View {
        let records = account.fingerprintHistory.sorted {
            (($0["recordedAtMs"] as? NSNumber)?.doubleValue ?? 0) > (($1["recordedAtMs"] as? NSNumber)?.doubleValue ?? 0)
        }
        VStack(alignment: .leading, spacing: 14) {
            Text("检测会在隔离会话发送三条消息并消耗该账号额度，结果与参考库比对。").foregroundStyle(.secondary)
            if account.provider == "hark" {
                Text("首次检测须已有同一账号的隔离发送和完整回复验证记录。").foregroundStyle(.secondary)
                if ManagerPlatform.canVerifyHarkFingerprintIsolation {
                    Text("请先在此账号的诊断页完成「验证 Hark 隔离发送」。").foregroundStyle(.secondary)
                }
            }
            if run != nil {
                Text("检测中 · 已取得 \(samples)/3 条样本")
                Button("停止检测") { run?.cancel() }.buttonStyle(.bordered)
            } else {
                Button("检测模型") { confirm = true }.buttonStyle(.borderedProminent)
            }
            if records.isEmpty { Text("本机暂无检测记录。").foregroundStyle(.secondary) }
            ForEach(records.indices, id: \.self) { index in
                let row = records[index]
                let sampleCount = row["validSamples"] as? Int
                let calibrated = row["verdict"] as? String == "scored" && sampleCount == 3
                DisclosureGroup {
                    if let date = (row["recordedAtMs"] as? NSNumber)?.doubleValue {
                        LabeledContent("检测时间", value: Date(timeIntervalSince1970: date / 1_000).formatted())
                    }
                    if let sampleCount { LabeledContent("有效样本", value: "\(sampleCount)/3") }
                    if calibrated, let ppm = row["probabilityPpm"] as? Int {
                        LabeledContent("校准置信度", value: (Double(ppm) / 1_000_000).formatted(.percent.precision(.fractionLength(1))))
                    }
                    if let reference = row["referenceBuiltAt"] as? String { LabeledContent("参考库时间", value: reference) }
                    if let sha = row["referenceSha256"] as? String { LabeledContent("参考库 SHA-256", value: String(sha.prefix(12))) }
                } label: {
                    if calibrated, let model = row["model"] as? String {
                        Text(model)
                    } else if let sampleCount, sampleCount < 3 {
                        Text("有效样本不足")
                    } else {
                        Text("不可判定")
                    }
                }
            }
        }
        .confirmationDialog("开始模型指纹检测", isPresented: $confirm, titleVisibility: .visible) {
            Button("开始检测") { start() }
        } message: {
            Text("将在账号「\(account.alias)」的新隔离会话中发送测试消息。")
        }
        .onDisappear { run?.cancel() }
    }

    private func start() {
        guard run == nil else { return }
        samples = 0
        run = Task {
            defer { run = nil }
            do {
                let result = try await manager.sessions.runFingerprint(provider: account.provider, uuid: account.id) { value in samples = value }
                manager.apply(result.snapshot)
                if result.verdict.samples < 3 {
                    manager.notice = "有效样本不足 · \(result.verdict.samples)/3"
                } else if let model = result.verdict.model, result.verdict.status == "scored" {
                    manager.notice = "检测结果 · \(model)"
                } else {
                    manager.notice = "已取得 3/3 条有效样本 · 不可判定"
                }
            } catch is CancellationError {
                manager.notice = "已停止模型检测"
            } catch { manager.notice = error.localizedDescription }
        }
    }
}

@MainActor
private struct NativeHarkReplies: View {
    @ObservedObject var manager: NativeManager
    let account: NativeManager.Account
    @State private var replies: [HarkReplyTracker.Reply] = []
    @State private var pollStatus: Int?
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if loaded { Text("已读取 \(replies.count) 条回复") }
            if let pollStatus { Text("轮询补查 HTTP \(pollStatus)").font(.subheadline).foregroundStyle(.secondary) }
            ForEach(replies) { reply in
                let headline = reply.card?.title ?? (reply.text.isEmpty ? "文件" : String(reply.text.prefix(84)))
                let status = reply.completed ? "已完成" : "未确认完成"
                DisclosureGroup(headline + " · " + status + (reply.updatedByPoll ? " · 轮询补回" : "")) {
                    if !reply.text.isEmpty { Text(reply.text).textSelection(.enabled) }
                    if let card = reply.card {
                        DisclosureGroup("展开卡片内容") { Text(card.body).textSelection(.enabled) }
                    }
                    ForEach(reply.artifacts, id: \.name) { artifact in
                        Text(artifact.name + (artifact.mediaType.map { " · " + $0 } ?? ""))
                    }
                }
            }
            HStack {
                Button("在 Hark 打开") {
                    manager.perform { try manager.sessions.open(provider: "hark", id: account.id) }
                }
                Button("重新同步", action: refresh).buttonStyle(.borderedProminent)
            }
        }
        .disabled(manager.busy)
        .onAppear { if !loaded { refresh() } }
    }

    private func refresh() {
        manager.perform {
            let result = try await manager.sessions.harkRecovery(uuid: account.id, timezone: TimeZone.current.identifier)
            let data = try JSONSerialization.data(withJSONObject: result["replies"] as? [[String: Any]] ?? [])
            let received = try JSONDecoder().decode([HarkReplyTracker.Reply].self, from: data)
            if result["error"] as? String == nil || !received.isEmpty || !loaded {
                replies = received
                pollStatus = result["pollStatus"] as? Int
            }
            loaded = true
            manager.notice = result["error"] as? String
        }
    }
}

@MainActor
private struct NativeAccountEditor: View {
    @ObservedObject var manager: NativeManager
    let account: NativeManager.Account?
    @State private var alias = ""
    @State private var group = ""
    @State private var timezone = ""
    @State private var groupSelection: String? = ""
    @State private var timezoneSelection: String? = ""
    @State private var language = ""
    @State private var cookie = ""
    @State private var proxy = ""
    @State private var proxies: [[String: String]] = []

    private static let timezones = [
        ("Asia/Shanghai", "上海"), ("Asia/Singapore", "新加坡"), ("Asia/Tokyo", "东京"),
        ("Europe/London", "伦敦"), ("America/New_York", "纽约"), ("America/Los_Angeles", "洛杉矶"), ("UTC", "UTC"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TextField("备注", text: $alias).textFieldStyle(.roundedBorder)
            Picker("分组", selection: $groupSelection) {
                Text("未分组").tag(Optional(""))
                ForEach(manager.groups(for: account?.provider ?? manager.provider), id: \.self) { name in
                    Text(name).tag(Optional(name))
                }
                Text("新建分组").tag(String?.none)
            }.accessibilityIdentifier("account-editor-group")
            if groupSelection == nil {
                TextField("新分组名称", text: $group).textFieldStyle(.roundedBorder)
            }
            Picker("账号时区", selection: $timezoneSelection) {
                Text("跟随设备").tag(Optional(""))
                ForEach(Self.timezones.indices, id: \.self) { index in
                    let (identifier, name) = Self.timezones[index]
                    Text(name).tag(Optional(identifier))
                }
                Text("自定义 IANA 时区").tag(String?.none)
            }.accessibilityIdentifier("account-editor-timezone")
            if timezoneSelection == nil {
                TextField("IANA 时区", text: $timezone)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
            }
            Picker("账号语言", selection: $language) {
                Text("跟随系统").tag("")
                Text("简体中文").tag("zh-CN")
                Text("繁體中文").tag("zh-TW")
                Text("English").tag("en-US")
                Text("日本語").tag("ja-JP")
                Text("한국어").tag("ko-KR")
            }
            if account == nil {
                SecureField("Cookie（可选）", text: $cookie).textFieldStyle(.roundedBorder)
                Picker("账号代理", selection: $proxy) {
                    Text("系统网络").tag("")
                    ForEach(proxies.indices, id: \.self) { index in
                        if let id = proxies[index]["id"], let endpoint = proxies[index]["endpoint"] {
                            Text(endpoint).tag(id)
                        }
                    }
                }
            }
            Button(account == nil ? "创建并打开" : "保存") {
                manager.perform {
                    let selectedGroup = groupSelection ?? group
                    let selectedTimezone = timezoneSelection ?? timezone
                    if let identifier = try ManagerAccountFile.cleanTimezone(selectedTimezone),
                       identifier != account?.timezone, TimeZone(identifier: identifier) == nil {
                        throw SessionError(message: "请输入有效的 IANA 时区")
                    }
                    if let account { try manager.edit(account, alias: alias, group: selectedGroup, timezone: selectedTimezone, language: language) }
                    else {
                        var args: [String: Any] = ["providerId": manager.provider, "alias": alias,
                                                   "group": selectedGroup, "timezone": selectedTimezone, "language": language]
                        if !cookie.isEmpty { args["cookieInput"] = cookie }
                        if !proxy.isEmpty { args["proxyEntryId"] = proxy }
                        manager.apply(try await manager.sessions.add(args))
                        manager.navigate(.accounts)
                    }
                }
            }.buttonStyle(.borderedProminent).disabled(manager.busy)
        }
        .task {
            alias = account?.alias ?? ""
            group = account?.group ?? ""
            timezone = account?.timezone ?? ""
            groupSelection = group
            timezoneSelection = timezone.isEmpty || Self.timezones.contains(where: { $0.0 == timezone }) ? timezone : nil
            language = account?.language ?? ""
            if account == nil {
                do {
                    let result = try await manager.sessions.credentials("manage_proxy_pool", args: ["action": "list"])
                    let entries = (result as? [String: Any])?["entries"] as? [[String: Any]] ?? []
                    proxies = entries.filter { $0["missingCredentials"] as? Bool != true }.compactMap { row in
                        guard let id = row["id"] as? String, let endpoint = row["endpoint"] as? String else { return nil }
                        return ["id": id, "endpoint": endpoint]
                    }
                } catch { manager.notice = error.localizedDescription }
            }
        }
    }
}

@MainActor
private struct NativeCookieView: View {
    @ObservedObject var manager: NativeManager
    let account: NativeManager.Account
    @State private var raw = ""
    @State private var preview: String?
    @State private var confirmedInput: String?
    @State private var count: Int?
    @State private var clipboardSeconds = 60
    @State private var exportConfirmation = false
    @State private var importing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let count { Text("本机 Cookie · \(count) 条") }
            TextEditor(text: $raw).frame(minHeight: 108).padding(4)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityLabel("Cookie")
                .background(.background, in: RoundedRectangle(cornerRadius: 10))
            if let preview { Text(preview) }
            Button("选择 Cookie 文件") { importing = true }
            Button(confirmedInput == raw ? "确认导入" : "预览 Cookie") {
                manager.perform {
                    if confirmedInput == raw {
                        var args = account.args
                        args["raw"] = raw
                        _ = try await manager.sessions.credentials("transfer_account_cookies", args: args)
                        raw = ""
                        confirmedInput = nil
                        try manager.sessions.open(provider: account.provider, id: account.id)
                        manager.navigate(.accounts)
                    } else {
                        let result = try ManagerCookieCodec.observedPreview(raw, provider: account.provider,
                                                                           accountID: UUID(uuidString: account.id))
                        let count = result["count"] as? Int ?? 0
                        let domains = (result["domains"] as? [String] ?? []).joined(separator: "、")
                        preview = "共 \(count) 条 · \(domains)"
                        confirmedInput = raw
                    }
                }
            }.buttonStyle(.borderedProminent)
            Picker("剪贴板保留时间", selection: $clipboardSeconds) {
                Text("30 秒").tag(30)
                Text("60 秒").tag(60)
                Text("5 分钟").tag(300)
            }
            Button("复制本机 Cookie") { exportConfirmation = true }
        }
        .disabled(manager.busy)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data, .json, .plainText]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? .max
                guard size <= 2_800_000 else { throw SessionError(message: "Cookie 文件过大") }
                raw = try String(contentsOf: url, encoding: .utf8)
            } catch { manager.notice = error.localizedDescription }
        }
        .onChange(of: raw) { _, _ in
            confirmedInput = nil
            preview = nil
        }
        .confirmationDialog("导出登录 Cookie", isPresented: $exportConfirmation, titleVisibility: .visible) {
            Button("复制") {
                manager.perform {
                    var args = account.args
                    args["clipboardSeconds"] = clipboardSeconds
                    let result = try await manager.sessions.credentials("transfer_account_cookies", args: args)
                    if let count = (result as? [String: Any])?["count"] as? Int {
                        manager.notice = "已复制 \(count) 条 Cookie"
                    }
                }
            }
        } message: {
            Text("剪贴板内容可用于登录，\(clipboardSeconds) 秒后到期。")
        }
        .task {
            do {
                let result = try await manager.sessions.credentials("inspect_account_cookies", args: account.args)
                count = (result as? [String: Any])?["count"] as? Int
            } catch { manager.notice = error.localizedDescription }
        }
    }
}

@MainActor
private struct NativeProxyView: View {
    @ObservedObject var manager: NativeManager
    let account: NativeManager.Account?
    @State private var input = ""
    @State private var rows: [[String: Any]] = []
    @State private var setting: String?
    @State private var selection: String?
    @State private var manualEndpoint = ""
    @State private var manualUser = ""
    @State private var manualPassword = ""
    @State private var editEntry: String?
    @State private var removeEntry: String?
    @State private var confirmApply = false
    @State private var confirmClear = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let account {
                Text(setting ?? "未启用代理")
                Button("检测代理") {
                    manager.perform {
                        do {
                            let response = try await manager.sessions.credentials("measure_account_proxy", args: account.args)
                            let result = response as? [String: Any]
                            manager.proxyFaults[account.key] = nil
                            manager.notice = "HTTPS \(result?["status"] as? Int ?? 0) · \(result?["milliseconds"] as? Int ?? 0) ms"
                        } catch {
                            if setting != nil { manager.proxyFaults[account.key] = "代理连接失败" }
                            throw error
                        }
                    }
                }
                Button("清除账号代理", role: .destructive) { confirmClear = true }
                TextField("代理地址", text: $manualEndpoint).textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("用户名（可选）", text: $manualUser).textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("代理密码（可选）", text: $manualPassword).textFieldStyle(.roundedBorder)
                Button("保存账号代理") {
                    manager.perform {
                        let args = account.args.merging(["uri": manualEndpoint, "enabled": true,
                            "username": manualUser, "password": manualPassword]) { _, new in new }
                        defer { manualPassword = "" }
                        _ = try await manager.sessions.credentials("muse_native_set_account_proxy", args: args)
                        try await reload()
                    }
                }.disabled(manualEndpoint.isEmpty)
            } else {
                SecureField("代理地址或 HTTPS 订阅链接", text: $input).textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                HStack {
                    Button("导入代理") { change("import") }
                    Button("添加订阅") { change("subscribe") }
                    Button("刷新订阅") { change("refresh") }
                }.buttonStyle(.bordered)
            }
            if rows.isEmpty { Text("暂无代理").foregroundStyle(.secondary) }
            ForEach(rows.indices, id: \.self) { index in
                let endpoint = rows[index]["endpoint"] as? String ?? ""
                if let account, let id = rows[index]["id"] as? String {
                    Button(endpoint) { selection = id; confirmApply = true }
                        .disabled(rows[index]["missingCredentials"] as? Bool == true)
                        .accessibilityHint("为 \(account.alias) 选择代理")
                } else if let id = rows[index]["id"] as? String {
                    HStack {
                        Text(endpoint).textSelection(.enabled)
                        Spacer()
                        Menu("操作") {
                            Button("测速") { measure(id, exit: false) }
                            Button("检测出口") { measure(id, exit: true) }
                            Button("编辑") { manualEndpoint = endpoint; manualUser = ""; manualPassword = ""; editEntry = id }
                            Button("复制地址") {
                                manager.perform {
                                    _ = try await manager.sessions.credentials("proxy_pool_entry_credentials",
                                        args: ["entryId": id, "copy": true])
                                    manager.notice = "已复制代理地址，60 秒后到期"
                                }
                            }
                            Button("移出代理池", role: .destructive) { removeEntry = id }
                        }
                    }
                }
            }
        }
        .disabled(manager.busy)
        .alert("编辑代理", isPresented: Binding(get: { editEntry != nil }, set: { if !$0 { editEntry = nil } })) {
            TextField("代理地址", text: $manualEndpoint)
            TextField("用户名", text: $manualUser)
            SecureField("密码", text: $manualPassword)
            Button("取消", role: .cancel) { manualPassword = "" }
            Button("保存") {
                guard let id = editEntry else { return }
                let row = ["endpoint": manualEndpoint, "username": manualUser, "password": manualPassword]
                manualPassword = ""
                manager.perform {
                    let bytes = try JSONSerialization.data(withJSONObject: row)
                    _ = try await manager.sessions.credentials("manage_proxy_pool",
                        args: ["action": "edit", "entryId": id, "input": String(decoding: bytes, as: UTF8.self)])
                    try await reload()
                }
            }
        }
        .confirmationDialog("将代理移出代理池", isPresented: Binding(get: { removeEntry != nil }, set: { if !$0 { removeEntry = nil } })) {
            Button("移出", role: .destructive) {
                guard let id = removeEntry else { return }
                manager.perform {
                    _ = try await manager.sessions.credentials("manage_proxy_pool", args: ["action": "remove", "entryId": id])
                    try await reload()
                }
            }
        }
        .confirmationDialog("更换账号代理", isPresented: $confirmApply, titleVisibility: .visible) {
            Button("应用") {
                guard let account, let selection else { return }
                manager.perform {
                    var args = account.args
                    args["entryId"] = selection
                    _ = try await manager.sessions.credentials("apply_proxy_pool_entry", args: args)
                    try await reload()
                }
            }
        }
        .confirmationDialog("清除账号代理", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清除并使用系统网络", role: .destructive) {
                guard let account else { return }
                manager.perform {
                    _ = try await manager.sessions.credentials("muse_native_clear_account_proxy", args: account.args)
                    try await reload()
                }
            }
        }
        .task {
            do { try await reload() }
            catch { manager.notice = error.localizedDescription }
        }
    }

    private func change(_ action: String) {
        manager.perform {
            _ = try await manager.sessions.credentials("manage_proxy_pool", args: ["action": action, "input": input])
            input = ""
            try await reload()
        }
    }

    private func measure(_ id: String, exit: Bool) {
        manager.perform {
            let response = try await manager.sessions.credentials("measure_proxy_pool_entry",
                args: ["entryId": id, "providerId": manager.provider, "inspectExit": exit])
            let row = response as? [String: Any] ?? [:]
            var details: [String] = []
            if let status = row["status"] as? Int, let delay = row["milliseconds"] as? Int {
                details.append("HTTPS \(status) · \(delay) ms")
            }
            if let error = row["reachabilityError"] as? String { details.append(error) }
            if let info = row["exit"] as? [String: Any], let ip = info["ip"] as? String {
                details.append([ip, info["country"] as? String, info["region"] as? String, info["city"] as? String]
                    .compactMap { $0 }.joined(separator: " · "))
            }
            if let error = row["exitError"] as? String { details.append(error) }
            manager.notice = details.joined(separator: "\n")
        }
    }

    private func reload() async throws {
        let pool = try await manager.sessions.credentials("manage_proxy_pool", args: ["action": "list"])
        rows = (pool as? [String: Any])?["entries"] as? [[String: Any]] ?? []
        if let account {
            let response = try await manager.sessions.credentials("muse_native_get_account_proxy", args: account.args)
            let view = response as? [String: Any]
            let enabled = view?["enabled"] as? Bool == true
            let quarantined = (view?["webview"] as? [String: Any])?["quarantined"] as? Bool == true
            let unavailable = view?["credentialAvailable"] as? Bool == false
            setting = enabled ? view?["display"] as? String : nil
            manager.proxyFaults[account.key] = enabled && (quarantined || unavailable) ? "代理已阻断" : nil
        }
    }
}

@MainActor
private struct NativeTaskView: View {
    @ObservedObject var manager: NativeManager
    @Environment(\.openURL) private var openURL
    let account: NativeManager.Account
    @State private var enabled = false
    @State private var activity = "暂时无法确认任务状态"
    @State private var notificationStatus: UNAuthorizationStatus?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(activity)
            Toggle("启用任务监测和通知", isOn: Binding(get: { enabled }, set: { value in
                manager.perform {
                    let reply = try await manager.sessions.setTaskNotifications(provider: account.provider, uuid: account.id, enabled: value)
                    manager.apply(reply)
                    enabled = value
                    if value {
                        await readNotificationStatus()
                        try await observe()
                    }
                }
            }))
            if enabled {
                if notificationStatus == .denied {
                    Text("iOS 未允许通知。前台任务监测仍会运行。").foregroundStyle(.secondary)
                    Button("打开系统设置") {
                        if let settings = URL(string: UIApplication.openSettingsURLString) { openURL(settings) }
                    }.buttonStyle(.bordered)
                } else if notificationStatus == .notDetermined {
                    Text("iOS 通知权限尚未确认。").foregroundStyle(.secondary)
                    Button("允许系统通知") {
                        manager.perform {
                            await manager.sessions.requestTaskNotificationAuthorization()
                            await readNotificationStatus()
                        }
                    }.buttonStyle(.bordered)
                }
            }
            Button("检查任务") { manager.perform { try await observe() } }.buttonStyle(.bordered)
        }
        .disabled(manager.busy)
        .task {
            await readNotificationStatus()
            do {
                let payload = try ManagerSnapshot.load(from: manager.sessions.accountFile).payload
                enabled = (payload["accounts"] as? [[String: Any]])?.first {
                    $0["uuid"] as? String == account.id && $0["providerId"] as? String == account.provider
                }?["taskNotifications"] as? Bool == true
                try await observe()
            } catch { manager.notice = error.localizedDescription }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            Task { await readNotificationStatus() }
        }
    }

    private func readNotificationStatus() async {
        notificationStatus = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    private func observe() async throws {
        let result = try await manager.sessions.observeTasks(provider: account.provider, uuid: account.id,
                     timezone: account.timezone.isEmpty ? TimeZone.current.identifier : account.timezone,
                     tier: "watch", automatic: false)
        switch result["activity"] as? String {
        case "idle": activity = "当前没有生成任务"
        case "working": activity = "正在生成回复"
        case "approval": activity = "等待审批"
        default: activity = "暂时无法确认任务状态"
        }
    }
}

@MainActor
private struct NativeComposeView: View {
    @ObservedObject var manager: NativeManager
    @State private var target = ""
    @FocusState private var editing: Bool

    var body: some View {
        let accounts = manager.visibleAccounts.filter(\.authenticated)
        let draft = manager.drafts[target] ?? .init()
        let unknown = draft.status == .unknown
        VStack(alignment: .leading, spacing: 14) {
            Picker("发送账号", selection: $target) {
                Text("选择账号").tag("")
                ForEach(accounts, id: \.key) { Text($0.alias).tag($0.key) }
            }.disabled(manager.busy)
            TextEditor(text: Binding(get: { manager.drafts[target]?.text ?? "" }, set: { text in
                guard !target.isEmpty else { return }
                manager.drafts[target] = .init(text: String(text.prefix(16_000)))
            })).frame(minHeight: 108).padding(4)
                .background(.background, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityLabel("今天想聊些什么？")
                .focused($editing)
                .disabled(target.isEmpty || manager.busy || unknown || draft.threadID != nil)
            if unknown { Text("发送结果待核对。核对只读取此账号的记录。").foregroundStyle(.secondary) }
            if draft.threadID != nil { Text("消息已确认，可以重新打开会话。").foregroundStyle(.secondary) }
            Button(draft.threadID != nil ? "打开会话" : unknown ? "检查发送结果" : "发送并打开") {
                guard let account = manager.account(target) else { return }
                editing = false
                manager.perform {
                    var attempt = draft
                    if attempt.threadID == nil {
                        do {
                            let receipt = try await manager.sessions.sendConversation(provider: account.provider,
                                uuid: account.id, text: draft.text, verify: unknown)
                            switch receipt["status"] as? String {
                            case "CONFIRMED":
                                attempt.threadID = receipt["sessionId"] as? String
                                attempt.status = attempt.threadID == nil ? .unknown : .confirmed
                            case "DEFINITIVELY_FAILED": manager.notice = "发送未完成。请检查账号状态。"
                            case "BUSY": manager.notice = "该账号已有一条发送在进行中。"
                            default: attempt.status = .unknown
                            }
                        } catch {
                            attempt.status = .unknown
                            manager.drafts[account.key] = attempt
                            throw error
                        }
                        manager.drafts[account.key] = attempt
                    }
                    if let threadID = attempt.threadID {
                        try await manager.sessions.openThread(provider: account.provider, uuid: account.id, id: threadID)
                        manager.drafts[account.key] = nil
                        manager.navigate(.accounts)
                    }
                }
            }.buttonStyle(.borderedProminent)
                .disabled(manager.busy || target.isEmpty || draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .onAppear { if target.isEmpty, accounts.count == 1 { target = accounts[0].key } }
    }
}
