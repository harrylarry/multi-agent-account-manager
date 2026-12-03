import Darwin
import SwiftUI
import UIKit

@MainActor
struct AcceptanceBatchView: View {
    @ObservedObject var manager: NativeManager
    @State private var accounts: [AcceptanceProxyProtocol: String] = [:]
    @State private var expected: [AcceptanceProxyProtocol: String] = [:]
    @State private var bindings: [String: Result<AcceptanceProxyProtocol, ProxyAcceptance.BindingFailure>] = [:]
    @State private var history: [AcceptanceRun] = []
    @State private var running = false
    @State private var showConfirmation = false
    @State private var showGatewayRetest = false
    @State private var gatewayProtocol = ""
    @State private var harkSyncAccount = ""
    @State private var museSyncAccount = ""
    @State private var includeOutage = false
    @State private var includeHarkIsolation = false
    @State private var syncHint: String?
    @State private var notice: String?
    @State private var export: Export?

    private struct Export: Identifiable {
        let id = UUID()
        let url: URL
    }

    private var batches: [[AcceptanceRun]] {
        Dictionary(grouping: history.filter { $0.batch != nil }, by: { $0.batch?.id })
            .values.sorted { ($0.first?.startedAt ?? .distantPast) > ($1.first?.startedAt ?? .distantPast) }
    }

    var body: some View {
        List {
            Section("已绑定代理的测试账号") {
                ForEach(AcceptanceProxyProtocol.allCases) { kind in
                    Picker(kind.rawValue.uppercased(), selection: Binding(
                        get: { accounts[kind] ?? "" }, set: { accounts[kind] = $0 })) {
                        Text("跳过").tag("")
                        ForEach(manager.accounts.filter { eligible($0, for: kind) }, id: \.key) { account in
                            Text(account.alias).tag(account.key)
                        }
                    }
                    if let key = accounts[kind], !key.isEmpty {
                        TextField("用于比对的已知代理出口 IP", text: Binding(
                            get: { expected[kind] ?? "" }, set: { expected[kind] = $0 }))
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                }
                Picker("允许一次 Muse VM 与网关检测", selection: $gatewayProtocol) {
                    Text("不授权").tag("")
                    ForEach(AcceptanceProxyProtocol.allCases) { kind in
                        if manager.accounts.contains(where: { $0.key == accounts[kind] && $0.provider == "muse" }) {
                            Text(kind.rawValue.uppercased()).tag(kind.rawValue)
                        }
                    }
                }
                if let httpsMuseAccount {
                    Button("定向复验 HTTPS Noise 网关") { showGatewayRetest = true }
                        .confirmationDialog("授权一次 HTTPS 网关复验", isPresented: $showGatewayRetest, titleVisibility: .visible) {
                            Button("授权一次 VM 请求与 Ping") { startGatewayRetest(httpsMuseAccount) }
                        } message: {
                            Text("只检查 HTTPS 账号的绑定和登录前置，最多请求一次 VM 租约。握手成功后发一次 Ping。")
                        }
                }
                DisclosureGroup("查看账号代理绑定状态") {
                    ForEach(manager.accounts, id: \.key) { account in
                        LabeledContent(account.alias, value: bindingLabel(account.key))
                    }
                    Button("刷新绑定状态", action: refreshBindings)
                }
                Text("请先到账号详情的「账号代理」应用池条目或保存配置。导入代理池只会新增池条目。")
                    .font(.footnote).foregroundStyle(.secondary)
                if accounts.values.contains(where: { !$0.isEmpty }) {
                    Text("填写独立已知的代理出口 IP 才能验证原生和 WebKit 出口。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .disabled(running)
            Section("同步与本机安全回归") {
                Picker("Hark 测试账号", selection: $harkSyncAccount) {
                    Text("跳过").tag("")
                    ForEach(manager.accounts.filter { $0.provider == "hark" }, id: \.key) { Text($0.alias).tag($0.id) }
                }
                if !harkSyncAccount.isEmpty {
                    Toggle("同时检查实际断网恢复", isOn: $includeOutage)
                    if ManagerPlatform.allowsHarkIsolationVerification {
                        Toggle("另授权一次 Hark 隔离发送", isOn: $includeHarkIsolation)
                    }
                }
                Picker("Muse 测试账号", selection: $museSyncAccount) {
                    Text("跳过").tag("")
                    ForEach(manager.accounts.filter { $0.provider == "muse" }, id: \.key) { Text($0.alias).tag($0.id) }
                }
                Button("运行批次验收") {
                    if accounts.values.contains(where: { !$0.isEmpty }) || !harkSyncAccount.isEmpty || !museSyncAccount.isEmpty {
                        showConfirmation = true
                    } else { start() }
                }
            }
            .disabled(running)
            if running {
                Section {
                    ProgressView("验收运行中")
                    if let syncHint { Text(syncHint).font(.callout) }
                    Button("取消当前运行") { Task { await AcceptanceCenter.engine?.cancel() } }
                }
            }
            if let notice { Text(notice) }
            ForEach(batches, id: \.first?.id) { runs in
                if let batch = runs.first?.batch {
                    Section(runs.last?.startedAt.formatted(date: .abbreviated, time: .shortened) ?? "批次") {
                        Text("完成 \(runs.filter { $0.finishedAt != nil }.count) / \(batch.planned.count) 个场景")
                        ForEach(runs) { run in
                            LabeledContent(run.batch?.scenario.rawValue ?? "", value: run.finishedAt == nil ? "运行中" : "已记录")
                                .accessibilityIdentifier("batch-scenario-\(run.batch?.scenario.rawValue ?? "")")
                        }
                        if let active = runs.first(where: { $0.finishedAt == nil }),
                           active.results.contains(where: { $0.testID == AcceptanceRehearsal.sentinelID && $0.startedAt != nil }) {
                            Text(active.batch?.scenario == .engineInterruption
                                 ? "本机演练已启动。现在可强退并重开 App。"
                                 : "本机演练已启动。现在可点取消当前运行。")
                        }
                        if !running && runs.allSatisfy({ $0.finishedAt != nil }) {
                            if !runs.contains(where: { $0.batch?.scenario == .engineCancellation }) {
                                Button("演练运行中取消") { rehearse(.engineCancellation, batch: batch) }
                            }
                            if !runs.contains(where: { $0.batch?.scenario == .engineInterruption }) {
                                Button("演练强退与恢复") { rehearse(.engineInterruption, batch: batch) }
                            }
                            Button("导出整个批次 ZIP") { prepare(runs) }
                        }
                    }
                }
            }
        }
        .navigationTitle("代理与批次验收")
        .task { refreshBindings() }
        .onChange(of: manager.accounts.map(\.key)) { refreshBindings() }
        .onChange(of: harkSyncAccount) { includeHarkIsolation = false }
        .confirmationDialog("授权本批次所选操作", isPresented: $showConfirmation, titleVisibility: .visible) {
            Button("授权并运行已选场景") { start() }
        } message: {
            Text(authorizationSummary)
        }
        .task(id: running) {
            await refresh()
            while running && !Task.isCancelled {
                if let active = history.first(where: { $0.finishedAt == nil && $0.batch?.scenario == .providerSync }) {
                    let events = await DiagnosticRecorder.shared.snapshot().events
                    syncHint = AcceptanceCenter.syncPrompt(events.filter { $0.runID == active.id })
                } else { syncHint = nil }
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { await refresh() }
            }
        }
        .sheet(item: $export) { file in
            DiagnosticShareSheet(url: file.url)
                .onDisappear { try? FileManager.default.removeItem(at: file.url) }
        }
    }

    private var authorizationSummary: String {
        var details = ["只使用获准的非主力账号和代理。"]
        if accounts.values.contains(where: { !$0.isEmpty }) {
            details.append("所选代理将探测服务 HTTPS，并只读查询 Muse 额度。填入已知出口时访问 api.ipquery.io 比对。")
        }
        if !gatewayProtocol.isEmpty { details.append("代理网关最多请求一次 VM 租约并发送一次 Ping。") }
        if !harkSyncAccount.isEmpty { details.append("Hark 只读取实时与 poll 事件。") }
        if !harkSyncAccount.isEmpty && includeOutage { details.append("Hark 会提示短暂断网并恢复。") }
        if !harkSyncAccount.isEmpty && includeHarkIsolation && ManagerPlatform.allowsHarkIsolationVerification {
            details.append("Hark 隔离验收最多在新会话发送一条测试消息。上次结果待核对时只读取，已有通过记录时跳过发送。")
        }
        if !museSyncAccount.isEmpty { details.append("Muse 同步最多请求一次 VM 租约，观察完成事件、补查历史并回写该账号的本机未读。") }
        return details.joined(separator: "\n")
    }

    private func eligible(_ account: NativeManager.Account, for kind: AcceptanceProxyProtocol) -> Bool {
        guard case .success(let bound)? = bindings[account.key] else { return false }
        return bound == kind
    }

    private var httpsMuseAccount: NativeManager.Account? {
        manager.accounts.first { $0.key == accounts[.https] && $0.provider == "muse" && eligible($0, for: .https) }
    }

    private func startGatewayRetest(_ account: NativeManager.Account) {
        guard let engine = AcceptanceCenter.engine, let id = UUID(uuidString: account.id) else { return }
        do {
            let plan = try ProxyAcceptance.plan(sessions: manager.sessions, account: id, provider: "muse",
                                                protocol: .https, expectedIP: nil, authorizeGateway: true, gatewayOnly: true)
            perform { _ = try await engine.runBatch([plan]) }
        } catch { notice = "无法加载 HTTPS 网关复验。" }
    }

    private func bindingLabel(_ key: String) -> String {
        switch bindings[key] {
        case .success(let kind)?: return kind.rawValue.uppercased()
        case .failure(let failure)?: return failure.message
        case nil: return "待检查"
        }
    }

    private func refreshBindings() {
        let file = try? ProxyAcceptance.bindingFile(manager.sessions)
        let checked = manager.accounts.map { account -> (String, Result<AcceptanceProxyProtocol, ProxyAcceptance.BindingFailure>) in
            guard let file else { return (account.key, .failure(.init(.proxyAccountStoreUnreadable))) }
            guard let uuid = UUID(uuidString: account.id) else { return (account.key, .failure(.init(.proxyAccountUnavailable))) }
            do {
                let binding = try ProxyAcceptance.inspectBinding(in: file, account: uuid, provider: account.provider)
                return (account.key, .success(binding.kind))
            } catch let failure as ProxyAcceptance.BindingFailure { return (account.key, .failure(failure)) }
            catch { return (account.key, .failure(.init(.proxyBindingInvalid))) }
        }
        bindings = Dictionary(uniqueKeysWithValues: checked)
        accounts = accounts.filter { kind, key in
            manager.accounts.contains { $0.key == key && eligible($0, for: kind) }
        }
        if let gateway = AcceptanceProxyProtocol(rawValue: gatewayProtocol), accounts[gateway] == nil {
            gatewayProtocol = ""
        }
    }

    private func start() {
        guard let engine = AcceptanceCenter.engine else { notice = "无法加载验收引擎。"; return }
        do {
            let independent = AcceptanceCenter.cookieTests
            var plans = [try AcceptanceRehearsal.isolation(independent: independent),
                         try AcceptanceRehearsal.isolation(independent: independent, retest: true),
                         try AcceptanceLocalSafety.plan()]
            for kind in AcceptanceProxyProtocol.allCases {
                guard let key = accounts[kind], !key.isEmpty else { continue }
                guard let account = manager.accounts.first(where: { $0.key == key }),
                      let uuid = UUID(uuidString: account.id) else {
                    notice = "找不到所选测试账号。"; return
                }
                let raw = expected[kind, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
                let ip = ManagerProxyMeasurement.exitReport(["ip": raw])?["ip"] as? String
                guard raw.isEmpty || ip != nil else { notice = "请输入有效的出口 IP，或留空。"; return }
                plans.append(try ProxyAcceptance.plan(sessions: manager.sessions, account: uuid,
                    provider: account.provider, protocol: kind, expectedIP: ip,
                    authorizeGateway: gatewayProtocol == kind.rawValue))
            }
            if !harkSyncAccount.isEmpty || !museSyncAccount.isEmpty {
                let hark = manager.accounts.first { $0.provider == "hark" && $0.id == harkSyncAccount }
                    .flatMap { UUID(uuidString: $0.id) }
                let muse = manager.accounts.first { $0.provider == "muse" && $0.id == museSyncAccount }
                    .flatMap { UUID(uuidString: $0.id) }
                guard (harkSyncAccount.isEmpty || hark != nil), (museSyncAccount.isEmpty || muse != nil) else {
                    notice = "找不到所选同步测试账号。"; return
                }
                var selected: Set<String> = []
                if hark != nil {
                    selected.insert(AcceptanceCenter.harkLiveID)
                    if includeOutage { selected.insert(AcceptanceCenter.harkOutageID) }
                    if includeHarkIsolation && ManagerPlatform.allowsHarkIsolationVerification {
                        selected.insert(AcceptanceCenter.harkIsolationID)
                    }
                }
                if muse != nil { selected.insert(AcceptanceCenter.museSyncID) }
                let catalog = try AcceptanceCenter.catalog(sessions: manager.sessions, account: muse, hark: hark)
                plans.append(AcceptancePlan(scenario: .providerSync, catalog: catalog, selected: selected, authorized: selected))
            }
            let selection = plans
            includeHarkIsolation = false
            perform { _ = try await engine.runBatch(selection, rehearsals: [.engineCancellation, .engineInterruption]) }
        } catch { notice = "无法加载批次用例。" }
    }

    private func rehearse(_ scenario: AcceptanceScenario, batch: AcceptanceBatchContext) {
        guard let engine = AcceptanceCenter.engine else { return }
        perform { try await engine.rehearse(AcceptanceRehearsal.pause(scenario), in: batch) }
    }

    private func perform(_ work: @escaping @MainActor () async throws -> Void) {
        running = true
        notice = nil
        Task {
            do { try await work() }
            catch { notice = "未能完成批次。已保存的场景仍可导出。" }
            running = false
            await refresh()
        }
    }

    private func refresh() async {
        do { history = try await AcceptanceCenter.engine?.history() ?? [] }
        catch { notice = "无法读取批次历史。" }
    }

    private func prepare(_ runs: [AcceptanceRun]) {
        let system = UIDevice.current.systemVersion
        var info = utsname()
        _ = uname(&info)
        let model = withUnsafeBytes(of: info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        Task {
            do {
                let snapshot = await DiagnosticRecorder.shared.snapshot()
                let state = DiagnosticStateSnapshot.capture(accountFile: manager.sessions.accountFile)
                let url = try await Task.detached(priority: .utility) {
                    try DiagnosticReport.exportBatch(runs, snapshot: snapshot, deviceModel: model,
                                                     systemVersion: system, state: state)
                }.value
                export = Export(url: url)
            } catch { notice = "无法导出批次 ZIP。" }
        }
    }
}
