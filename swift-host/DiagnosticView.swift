import SwiftUI
import UIKit
import Darwin

@MainActor
struct DiagnosticView: View {
    @Environment(\.dismiss) private var dismiss
    @FocusState private var editingInput: Bool
    @State private var from = Date().addingTimeInterval(-3600)
    @State private var through = Date()
    @State private var useNow = true
    @State private var feature: DiagnosticFeature?
    @State private var latestFailure = false
    @State private var inProgress = false
    @State private var delivery: Delivery?
    @State private var message: String?
    @State private var input = ""
    @State private var previewResult: String?

    private struct Delivery: Identifiable {
        let id = UUID()
        let url: URL
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("诊断范围") {
                    DatePicker("开始", selection: $from, in: ...Date())
                    Toggle("截至导出时", isOn: $useNow)
                    if !useNow { DatePicker("结束", selection: $through, in: ...Date()) }
                    Picker("功能", selection: $feature) {
                        Text("全部").tag(DiagnosticFeature?.none)
                        Text("Cookie 预览").tag(Optional(DiagnosticFeature.cookie))
                        Text("应用生命周期").tag(Optional(DiagnosticFeature.platform))
                        Text("Muse 账号与认证").tag(Optional(DiagnosticFeature.museAuth))
                        Text("Noise 网关").tag(Optional(DiagnosticFeature.noise))
                        Text("Muse 额度").tag(Optional(DiagnosticFeature.quota))
                    }
                    Toggle("仅最近一次失败及关联操作", isOn: $latestFailure)
                    if let message { Text(message) }
                    Button("导出诊断 ZIP") { prepare(share: true) }
                        .accessibilityIdentifier("diagnostics-export")
                    Button("复制摘要") { prepare(share: false) }
                }
                .disabled(inProgress)

                Section("Cookie 预览") {
                    Text("在这里检查测试输入的格式和服务范围。预览不会导入登录信息。")
                    TextField("测试输入", text: $input)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($editingInput)
                        .submitLabel(.done)
                        .onSubmit { editingInput = false }
                        .accessibilityIdentifier("diagnostics-cookie-input")
                    Button("预览 Cookie") {
                        editingInput = false
                        do {
                            let result = try ManagerCookieCodec.observedPreview(input, provider: "muse")
                            previewResult = "预览通过 · \(result["count"] as? Int ?? 0) 条"
                        } catch {
                            previewResult = error.localizedDescription
                        }
                    }
                    .accessibilityIdentifier("diagnostics-cookie-preview")
                    if let previewResult { Text(previewResult).accessibilityIdentifier("diagnostics-cookie-result") }
                }
            }
            .navigationTitle("日常故障诊断")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .sheet(item: $delivery) { delivery in
            DiagnosticShareSheet(url: delivery.url)
                .onDisappear { try? FileManager.default.removeItem(at: delivery.url) }
        }
    }

    private func prepare(share: Bool) {
        let end = useNow ? Date() : through
        guard end >= from else {
            message = "结束时间必须晚于开始时间。"
            return
        }
        let scope = DiagnosticReport.Scope(from: from, through: end, feature: feature, latestFailure: latestFailure)
        var info = utsname()
        _ = uname(&info)
        let model = withUnsafeBytes(of: info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let system = UIDevice.current.systemVersion
        inProgress = true
        message = nil
        Task {
            defer { inProgress = false }
            do {
                let snapshot = await DiagnosticRecorder.shared.snapshot()
                let report = DiagnosticReport(snapshot: snapshot, scope: scope, deviceModel: model, systemVersion: system)
                if share {
                    let url = try await Task.detached(priority: .utility) { try report.export() }.value
                    delivery = Delivery(url: url)
                } else {
                    UIPasteboard.general.setItems([["public.utf8-plain-text": report.summary]],
                                                  options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(600)])
                    message = "已复制摘要。"
                }
            } catch {
                message = "无法写入诊断文件，请检查可用空间后重试。"
            }
        }
    }
}

struct DiagnosticShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
