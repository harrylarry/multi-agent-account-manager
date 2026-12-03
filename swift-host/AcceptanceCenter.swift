import SwiftUI
import UIKit
import Darwin

@MainActor
enum AcceptanceCenter {
    static let cookieIDs: Set<String> = ["DH-COOKIE-PREVIEW-01", "DH-COOKIE-PREVIEW-REJECTION-01"]
    static let quotaID = "DH-QUOTA-NATIVE-01"
    static let gatewayID = "DH-NOISE-01"
    static let harkSyncIDs: Set<String> = ["DH-HARK-REST-01", "DH-HARK-UNREAD-01", "DH-HARK-LIST-01"]
    static let harkLiveID = "DH-HARK-LIVE-01"
    static let harkOutageID = "DH-HARK-OUTAGE-01"
    static let harkIsolationID = "DH-HARK-PROOF-01"
    static let museSyncID = "DH-MUSE-SUB-01"

    static var cookieTests: [AcceptanceCase] {
        let cookie = AcceptanceCase(id: "DH-COOKIE-PREVIEW-01", feature: "DH-COOKIE", issue: 54,
                                    version: 1, kind: .local, operation: { context in
            let input = "sample=synthetic"
            let result = try await MainActor.run {
                try ManagerCookieCodec.observedPreview(input, provider: "muse", acceptance: context)["count"] as? Int
            }
            return result == 1 ? .init(.pass) : .init(.fail, .assertion)
        })
        let reject = AcceptanceCase(id: "DH-COOKIE-PREVIEW-REJECTION-01", feature: "DH-COOKIE", issue: 54,
                                     version: 1, kind: .local, operation: { context in
            let input = """
            [{"name":"sample","value":"synthetic","domain":"example.invalid","path":"/"}]
            """
            do {
                try await MainActor.run {
                    _ = try ManagerCookieCodec.observedPreview(input, provider: "muse", acceptance: context)
                }
                return .init(.fail, .assertion)
            } catch is CancellationError { throw CancellationError() }
            catch {
                let evidence = await DiagnosticRecorder.shared.snapshot().events.contains {
                    $0.traceID == context.traceID && $0.stage == .validateInput &&
                    $0.kind == .failed && $0.code == .domainOutsideProvider
                }
                return evidence ? .init(.pass) : .init(.unverified, .evidenceMissing)
            }
        })
        return [cookie, reject]
    }

    static let engine: AcceptanceEngine? = {
        guard let catalog = try? AcceptanceCatalog(cookieTests) else { return nil }
        return AcceptanceEngine(catalog: catalog, store: AcceptanceStore(directory:
            URL.applicationSupportDirectory.appending(path: "Acceptance-v1", directoryHint: .isDirectory)))
    }()

    static func catalog(sessions: ManagerSessions, account: UUID?, hark: UUID? = nil) throws -> AcceptanceCatalog {
        let accountID = "DH-MUSE-ACCOUNT-STATE-01"
        let resources = account.map { Set([AcceptanceResource.account($0)]) } ?? []
        let local = AcceptanceCase(id: accountID, feature: "DH-MUSE-AUTH", issue: 42, version: 1, kind: .local,
            resources: resources, operation: { context in
                guard let account else { return .init(.blocked, .prerequisite) }
                do {
                    return try await sessions.checkMuseAcceptanceAccount(account, context: context)
                } catch is CancellationError { throw CancellationError() }
                catch { return .init(.blocked, .prerequisite) }
            })
        let quota = AcceptanceCase(id: quotaID, feature: "DH-QUOTA", issue: 42, version: 1, kind: .remoteRead,
            dependencies: [accountID], resources: resources, timeout: .seconds(65), operation: { context in
                guard let account else { return .init(.blocked, .prerequisite) }
                return try await sessions.readMuseAcceptanceQuota(account, context: context)
            })
        let gateway = AcceptanceCase(id: gatewayID, feature: "DH-NOISE", issue: 42, version: 1, kind: .sideEffect,
            dependencies: [accountID], resources: resources, timeout: .seconds(40), operation: { context in
                guard let account else { return .init(.blocked, .prerequisite) }
                return try await sessions.acceptanceMuseGateway(account, context: context)
                    ? .init(.pass) : .init(.fail, .assertion)
            })
        let museSync = AcceptanceCase(id: museSyncID, feature: "DH-MUSE-SUB", issue: 42, version: 3, kind: .sideEffect,
            dependencies: [accountID], afterIfSelected: [harkLiveID, harkOutageID, harkIsolationID],
            resources: resources.union([.sharedNetwork]),
            timeout: .seconds(115), operation: { context in
                guard let account else { return .init(.blocked, .prerequisite) }
                return try await sessions.runMuseSyncAcceptance(account, context: context)
            })
        let harkAccount = "DH-HARK-ACCOUNT-STATE-01"
        let harkResources = hark.map { Set([AcceptanceResource.account($0)]) } ?? []
        let harkCheck = AcceptanceCase(id: harkAccount, feature: "DH-HARK-REST", issue: 42, version: 1,
            kind: .local, resources: harkResources, operation: { context in
                guard let hark else { return .init(.blocked, .prerequisite) }
                do { return try await sessions.checkAcceptanceAccount(hark, provider: "hark", context: context) }
                catch is CancellationError { throw CancellationError() }
                catch { return .init(.blocked, .prerequisite) }
            })
        let harkReads: [(String, String, DiagnosticStage, Duration)] = [
            ("DH-HARK-LIST-01", "list", .harkList, .seconds(30)),
            ("DH-HARK-UNREAD-01", "unreadCount", .harkUnread, .seconds(25)),
            ("DH-HARK-REST-01", "harkDiagnostic", .harkMain, .seconds(50)),
            (harkLiveID, "harkLiveAcceptance", .harkMain, .seconds(130)),
            (harkOutageID, "harkOutageAcceptance", .harkMain, .seconds(130)),
        ]
        let harkCases = harkReads.map { id, kind, stage, timeout in
            let live = id == harkLiveID
            let outage = id == harkOutageID
            return AcceptanceCase(id: id, feature: "DH-HARK-REST", issue: 42, version: live ? 3 : (outage ? 2 : 1), kind: .remoteRead,
                dependencies: [harkAccount], afterIfSelected: outage ? [harkLiveID] : [],
                resources: live || outage ? harkResources.union([.sharedNetwork]) : harkResources,
                timeout: timeout, operation: { context in
                    guard let hark else { return .init(.blocked, .prerequisite) }
                    return try await sessions.readHarkAcceptance(hark, kind: kind, stage: stage, context: context)
                })
        }
        let harkIsolation = AcceptanceCase(id: harkIsolationID, feature: "DH-HARK-PROOF", issue: 49, version: 1,
            kind: .sideEffect, dependencies: [harkAccount], afterIfSelected: [harkLiveID, harkOutageID],
            resources: harkResources.union([.sharedNetwork]), timeout: .seconds(135), operation: { context in
                guard let hark else { return .init(.blocked, .prerequisite) }
                return try await sessions.runHarkIsolationAcceptance(hark, context: context)
            })
        return try AcceptanceCatalog(cookieTests + [local, quota, gateway, harkCheck] + harkCases + [harkIsolation, museSync])
    }

    static func syncPrompt(_ events: [DiagnosticEvent]) -> String {
        for event in events.reversed() where event.kind == .succeeded {
            switch event.stage {
            case .harkListening where event.testID == harkOutageID:
                return "Hark 已连接。现在可打开飞行模式并关闭 Wi-Fi，保持约 5 秒，然后恢复原网络。"
            case .harkListening: return "Hark 已监听。等待已有测试任务完成。"
            case .harkCompletionSeen where event.testID == harkLiveID: return "已观察到 Hark 完成，正在等待 poll 对照。"
            case .harkNetworkDown: return "已记录断网。保持断网约 5 秒后恢复原网络。"
            case .harkNetworkRestored: return "已记录网络恢复。正在检查 Hark 补查与重新订阅。"
            case .sendLedgerStart where event.testID == harkIsolationID:
                return "Hark 测试发送已记入台账，正在核对回执与完整回复。"
            case .museListening: return "Muse 已监听。等待已有测试任务完成。"
            default: continue
            }
        }
        return "等待订阅连接。"
    }
}

@MainActor
struct AcceptanceCenterView: View {
    @ObservedObject var manager: NativeManager
    @Environment(\.dismiss) private var dismiss
    @State private var history: [AcceptanceRun] = []
    @State private var running = false
    @State private var notice: String?
    @State private var export: Export?
    @State private var accountID: String?
    @State private var harkID: String?
    @State private var confirmHark = false
    @State private var confirmSync = false
    @State private var syncStarted: Date?
    @State private var syncHint: String?
    @State private var harkSelection: Set<String> = []
    @State private var confirmation = false
    @State private var pendingSelection: Set<String>?

    private var museAccounts: [NativeManager.Account] { manager.accounts.filter { $0.provider == "muse" } }

    private struct Export: Identifiable {
        let id = UUID()
        let url: URL
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button("运行 Cookie 预览验收") { start(AcceptanceCenter.cookieIDs) }.disabled(running)
                    Picker("Muse 非主力测试账号", selection: $accountID) {
                        Text("未选择").tag(String?.none)
                        ForEach(museAccounts) { account in
                            Text(account.alias).tag(Optional(account.id))
                        }
                    }.disabled(running)
                    Button("运行核心验收") { requestRun() }.disabled(running)
                    NavigationLink("代理与批次验收") { AcceptanceBatchView(manager: manager) }.disabled(running)
                    if running {
                        ProgressView("正在执行")
                        if let syncHint { Text(syncHint).font(.callout) }
                        Button("取消") { Task { await AcceptanceCenter.engine?.cancel() } }
                    }
                    if let notice { Text(notice) }
                }
                Section("Hark 同步验收") {
                    Picker("Hark 非主力测试账号", selection: $harkID) {
                        Text("未选择").tag(String?.none)
                        ForEach(manager.accounts.filter { $0.provider == "hark" }) { account in
                            Text(account.alias).tag(Optional(account.id))
                        }
                    }.disabled(running)
                    Button("运行 Hark 只读同步验收") { requestHark(AcceptanceCenter.harkSyncIDs) }.disabled(running)
                    Button("运行实时同步验收") { confirmSync = true }
                        .disabled(running || (harkID == nil && accountID == nil))
                        .confirmationDialog("授权所选账号的同步验收", isPresented: $confirmSync, titleVisibility: .visible) {
                            Button("开始授权范围内的同步验收") {
                                var selected: Set<String> = []
                                if harkID != nil { selected.formUnion([AcceptanceCenter.harkLiveID, AcceptanceCenter.harkOutageID]) }
                                if accountID != nil { selected.insert(AcceptanceCenter.museSyncID) }
                                if !selected.isEmpty { start(selected, authorized: selected) }
                            }
                        } message: {
                            Text("Hark 分别检查实时完成和断网恢复。可按提示短暂断网。Muse 随后最多请求一次 VM 租约，观察实时完成、复查历史并回写本机未读。请只使用已授权的非主力账号和测试任务。")
                        }
                }
                .confirmationDialog("授权 Hark 只读同步", isPresented: $confirmHark, titleVisibility: .visible) {
                    Button("授权只读同步") {
                        start(harkSelection, authorized: harkSelection.intersection(AcceptanceCenter.harkSyncIDs.union([AcceptanceCenter.harkLiveID, AcceptanceCenter.harkOutageID])))
                    }
                } message: {
                    Text("使用所选非主力账号读取会话列表、未读及 REST/SSE/poll。报告只保留脱敏阶段和结果。")
                }
                ForEach(history) { run in
                    Section(run.startedAt.formatted(date: .abbreviated, time: .shortened)) {
                        ForEach(run.results, id: \.testID) { result in
                            LabeledContent(result.testID, value: result.outcome?.rawValue ?? "等待中")
                                .accessibilityIdentifier("acceptance-result-\(result.testID)-\(result.outcome?.rawValue ?? "pending")")
                            if let reason = result.reason { Text(reason.rawValue).font(.caption).foregroundStyle(.secondary) }
                        }
                        if run.finishedAt != nil {
                            let failures = run.retryableFailures
                            if !failures.isEmpty {
                                Button("重跑失败项") {
                                    requestRetest(failures)
                                }.disabled(running)
                            }
                            Button("导出验收 ZIP") { prepare(run) }
                        }
                    }
                }
            }
            .navigationTitle("开发者验收")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .task { await refresh() }
            .task(id: syncStarted) {
                guard let began = syncStarted else { return }
                while !Task.isCancelled {
                    let events = await DiagnosticRecorder.shared.snapshot().events
                    syncHint = AcceptanceCenter.syncPrompt(events.filter { $0.timestamp >= began })
                    try? await Task.sleep(for: .milliseconds(650))
                }
            }
            .confirmationDialog("使用所选 Muse 测试账号", isPresented: $confirmation, titleVisibility: .visible) {
                Button("授权额度查询") { start(pendingSelection, authorized: [AcceptanceCenter.quotaID]) }
                Button("授权额度及网关检测") {
                    start(pendingSelection, authorized: [AcceptanceCenter.quotaID, AcceptanceCenter.gatewayID])
                }
                Button("仅运行本机用例") { start(pendingSelection) }
            } message: {
                Text("仅选用已获授权的非主力账号。额度查询读取订阅数据。网关检测可能分配 VM 并提交一次 Ping。")
            }
        }
        .sheet(item: $export) { file in
            DiagnosticShareSheet(url: file.url)
                .onDisappear { try? FileManager.default.removeItem(at: file.url) }
        }
    }

    private func requestRun(_ selection: Set<String>? = nil) {
        let selection = selection ?? AcceptanceCenter.cookieIDs.union([AcceptanceCenter.quotaID, AcceptanceCenter.gatewayID])
        pendingSelection = selection
        let remote = !selection.isDisjoint(with: [AcceptanceCenter.quotaID, AcceptanceCenter.gatewayID])
        if accountID != nil && remote {
            confirmation = true
        } else {
            start(selection)
        }
    }

    private func requestHark(_ selection: Set<String>) {
        harkSelection = selection
        if harkID != nil { confirmHark = true }
        else { start(selection) }
    }

    private func requestRetest(_ failures: Set<String>) {
        guard let catalog = try? currentCatalog() else { notice = "无法加载验收用例。"; return }
        let selection = catalog.safeRetestTargets(failures)
        guard !selection.isEmpty else { notice = "当前没有可安全重跑的用例。"; return }
        if !selection.isDisjoint(with: AcceptanceCenter.harkSyncIDs.union([AcceptanceCenter.harkLiveID, AcceptanceCenter.harkOutageID])) ||
            selection.contains("DH-HARK-ACCOUNT-STATE-01") { requestHark(selection) }
        else { requestRun(selection) }
    }

    private func currentCatalog() throws -> AcceptanceCatalog {
        let account = museAccounts.first { $0.id == accountID }.flatMap { UUID(uuidString: $0.id) }
        let hark = manager.accounts.first { $0.provider == "hark" && $0.id == harkID }.flatMap { UUID(uuidString: $0.id) }
        return try AcceptanceCenter.catalog(sessions: manager.sessions, account: account, hark: hark)
    }

    private func start(_ selection: Set<String>?, authorized: Set<String> = []) {
        guard let engine = AcceptanceCenter.engine else { notice = "无法加载验收用例。"; return }
        guard let catalog = try? currentCatalog() else { notice = "无法加载验收用例。"; return }
        running = true
        notice = nil
        if let selection, !selection.isDisjoint(with: [AcceptanceCenter.harkLiveID, AcceptanceCenter.harkOutageID, AcceptanceCenter.museSyncID]) {
            syncStarted = .now
            syncHint = "等待订阅连接。"
        }
        Task {
            do {
                _ = try await engine.run(selecting: selection, authorized: authorized, catalog: catalog)
            }
            catch { notice = "验收无法完成，请检查本机存储或重试。" }
            await refresh()
            running = false
            syncStarted = nil
            syncHint = nil
        }
    }

    private func refresh() async {
        do { history = (try await AcceptanceCenter.engine?.history() ?? []).filter { $0.batch == nil } }
        catch { notice = "无法读取验收历史。" }
    }

    private func prepare(_ run: AcceptanceRun) {
        let system = UIDevice.current.systemVersion
        var info = utsname()
        _ = uname(&info)
        let model = withUnsafeBytes(of: info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        Task {
            do {
                let snapshot = await DiagnosticRecorder.shared.snapshot()
                let scope = DiagnosticReport.Scope(from: run.startedAt, through: .now, feature: nil, latestFailure: false)
                let state = DiagnosticStateSnapshot.capture(accountFile: manager.sessions.accountFile)
                let report = DiagnosticReport(snapshot: snapshot, scope: scope, deviceModel: model,
                                              systemVersion: system, run: run, state: state)
                export = Export(url: try await Task.detached(priority: .utility) { try report.export() }.value)
            } catch { notice = "无法写入验收 ZIP。" }
        }
    }
}
