import SwiftUI
import UIKit
import Darwin

@MainActor
enum AcceptanceCenter {
    static let cookieIDs: Set<String> = ["DH-COOKIE-PREVIEW-01", "DH-COOKIE-PREVIEW-REJECTION-01"]
    static let quotaID = "DH-QUOTA-NATIVE-01"
    static let gatewayID = "DH-NOISE-01"

    private static var cookieTests: [AcceptanceCase] {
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

    static func catalog(sessions: ManagerSessions, account: UUID?) throws -> AcceptanceCatalog {
        let accountID = "DH-MUSE-ACCOUNT-STATE-01"
        let resources = account.map { Set([AcceptanceResource.account($0)]) } ?? []
        let local = AcceptanceCase(id: accountID, feature: "DH-MUSE-AUTH", issue: 42, version: 1, kind: .local,
            resources: resources, operation: { context in
                guard let account else { return .init(.blocked, .prerequisite) }
                do {
                    try await sessions.checkMuseAcceptanceAccount(account, context: context)
                    return .init(.pass)
                } catch is CancellationError { throw CancellationError() }
                catch { return .init(.blocked, .prerequisite) }
            })
        let quota = AcceptanceCase(id: quotaID, feature: "DH-QUOTA", issue: 42, version: 1, kind: .remoteRead,
            dependencies: [accountID], resources: resources, timeout: .seconds(65), operation: { context in
                guard let account else { return .init(.blocked, .prerequisite) }
                let observed = try await sessions.readMuseAcceptanceQuota(account, context: context)
                return observed ? .init(.pass) : .init(.fail, .assertion)
            })
        let gateway = AcceptanceCase(id: gatewayID, feature: "DH-NOISE", issue: 42, version: 1, kind: .sideEffect,
            dependencies: [accountID], resources: resources, timeout: .seconds(40), operation: { context in
                guard let account else { return .init(.blocked, .prerequisite) }
                return try await sessions.acceptanceMuseGateway(account, context: context)
                    ? .init(.pass) : .init(.fail, .assertion)
            })
        return try AcceptanceCatalog(cookieTests + [local, quota, gateway])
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
                    if running {
                        ProgressView("正在执行")
                        Button("取消") { Task { await AcceptanceCenter.engine?.cancel() } }
                    }
                    if let notice { Text(notice) }
                }
                ForEach(history) { run in
                    Section(run.startedAt.formatted(date: .abbreviated, time: .shortened)) {
                        ForEach(run.results, id: \.testID) { result in
                            LabeledContent(result.testID, value: result.outcome?.rawValue ?? "等待中")
                                .accessibilityIdentifier("acceptance-result-\(result.testID)-\(result.outcome?.rawValue ?? "pending")")
                            if let reason = result.reason { Text(reason.rawValue).font(.caption).foregroundStyle(.secondary) }
                        }
                        if run.finishedAt != nil {
                            let failures = retryableFailures(in: run)
                            if !failures.isEmpty {
                                Button("重跑失败项") { requestRun(failures) }.disabled(running)
                            }
                            Button("导出验收 ZIP") { prepare(run) }
                        }
                    }
                }
            }
            .navigationTitle("开发者验收")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .task { await refresh() }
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
        pendingSelection = selection
        let remote = selection.map { !$0.isDisjoint(with: [AcceptanceCenter.quotaID, AcceptanceCenter.gatewayID]) } ?? true
        if accountID != nil && remote {
            confirmation = true
        } else {
            start(selection)
        }
    }

    private func start(_ selection: Set<String>? = nil, authorized: Set<String> = []) {
        guard let engine = AcceptanceCenter.engine else { notice = "无法加载验收用例。"; return }
        let account = museAccounts.first { $0.id == accountID }.flatMap { UUID(uuidString: $0.id) }
        running = true
        notice = nil
        Task {
            do {
                let catalog = try AcceptanceCenter.catalog(sessions: manager.sessions, account: account)
                _ = try await engine.run(selecting: selection, authorized: authorized, catalog: catalog)
            }
            catch { notice = "验收无法完成，请检查本机存储或重试。" }
            await refresh()
            running = false
        }
    }

    private func retryableFailures(in run: AcceptanceRun) -> Set<String> {
        var selected: Set<String> = []
        for result in run.results where result.kind == .local || result.kind == .remoteRead {
            if result.outcome == .fail || !selected.isDisjoint(with: result.blockingTests) {
                selected.insert(result.testID)
            }
        }
        return selected
    }

    private func refresh() async {
        do { history = try await AcceptanceCenter.engine?.history() ?? [] }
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
                let report = DiagnosticReport(snapshot: snapshot, scope: scope, deviceModel: model,
                                              systemVersion: system, run: run)
                export = Export(url: try await Task.detached(priority: .utility) { try report.export() }.value)
            } catch { notice = "无法写入验收 ZIP。" }
        }
    }
}
