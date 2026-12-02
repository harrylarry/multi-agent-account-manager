import SwiftUI
import UIKit
import Darwin

@MainActor
enum AcceptanceCenter {
    static let engine: AcceptanceEngine? = {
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
        guard let catalog = try? AcceptanceCatalog([cookie, reject]) else { return nil }
        return AcceptanceEngine(catalog: catalog, store: AcceptanceStore(directory:
            URL.applicationSupportDirectory.appending(path: "Acceptance-v1", directoryHint: .isDirectory)))
    }()
}

@MainActor
struct AcceptanceCenterView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var history: [AcceptanceRun] = []
    @State private var running = false
    @State private var notice: String?
    @State private var export: Export?

    private struct Export: Identifiable {
        let id = UUID()
        let url: URL
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button("运行 Cookie 预览验收") { start() }.disabled(running)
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
                            let failures = Set(run.results.filter { $0.outcome == .fail }.map(\.testID))
                            if !failures.isEmpty {
                                Button("重跑失败项") { start(failures) }.disabled(running)
                            }
                            Button("导出验收 ZIP") { prepare(run) }
                        }
                    }
                }
            }
            .navigationTitle("开发者验收")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .task { await refresh() }
        }
        .sheet(item: $export) { file in
            DiagnosticShareSheet(url: file.url)
                .onDisappear { try? FileManager.default.removeItem(at: file.url) }
        }
    }

    private func start(_ selection: Set<String>? = nil) {
        guard let engine = AcceptanceCenter.engine else { notice = "无法加载验收用例。"; return }
        running = true
        notice = nil
        Task {
            do { _ = try await engine.run(selecting: selection) }
            catch { notice = "验收无法完成，请检查本机存储或重试。" }
            await refresh()
            running = false
        }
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
