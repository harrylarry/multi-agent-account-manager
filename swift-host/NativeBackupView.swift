import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor
struct NativeBackupView: View {
    @ObservedObject var manager: NativeManager
    @State private var mode = "基本资料"
    @State private var password = ""
    @State private var includeGroups = true
    @State private var includeProxy = false
    @State private var includeCredentials = false
    @State private var expiry = 0
    @State private var importing = false
    @State private var filename = ""
    @State private var encrypted = ""
    @State private var preview: [String: Any]?
    @State private var confirmRestore = false
    @State private var overwrite = false
    @State private var lanCode = ""
    @State private var shareCode = ""
    @State private var shareQR: UIImage?
    @State private var receivedOverLAN = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SecureField("备份口令", text: $password).textFieldStyle(.roundedBorder)
            Picker("备份内容", selection: $mode) {
                Text("基本资料").tag("基本资料")
                Text("全部资料").tag("全部资料")
                Text("自选项目").tag("自选项目")
            }.pickerStyle(.segmented)
            if mode == "自选项目" {
                Toggle("账号分组", isOn: $includeGroups)
                Toggle("账号代理端点", isOn: $includeProxy)
            }
            Toggle("包含登录 Cookie 和代理凭据", isOn: $includeCredentials)
            Picker("过期时间", selection: $expiry) {
                Text("不限").tag(0)
                ForEach([1, 7, 30], id: \.self) { Text("\($0) 天").tag($0) }
            }
            Button("加密导出") {
                let secret = password
                password = ""
                manager.perform {
                    let shared = try await manager.sessions.exportBackup(password: secret,
                        includeGroups: mode != "自选项目" || includeGroups,
                        includeProxyEndpoints: mode == "全部资料" || (mode == "自选项目" && includeProxy),
                        includeCredentials: includeCredentials, expiryDays: expiry)
                    manager.notice = shared ? "备份已导出。" : "已取消导出。"
                }
            }.buttonStyle(.borderedProminent).disabled(password.isEmpty)
            Divider()
            Text("局域网迁移").font(.headline)
            HStack {
                Button("生成配对码") {
                    let secret = password
                    password = ""
                    clearShare()
                    manager.perform {
                        let share = try await manager.sessions.startLanBackup(password: secret)
                        shareCode = share["code"] as? String ?? ""
                        shareQR = (share["png"] as? String).flatMap { Data(base64Encoded: $0) }.flatMap { UIImage(data: $0) }
                    }
                }.disabled(password.isEmpty)
                Button("扫描配对码") {
                    manager.perform {
                        let scanned = try await ManagerLanBackup.scan()
                        if !scanned.isEmpty { lanCode = scanned }
                    }
                }
            }.buttonStyle(.bordered)
            if let shareQR {
                Image(uiImage: shareQR).interpolation(.none).resizable().scaledToFit()
                    .frame(width: 192, height: 192).accessibilityLabel("局域网配对二维码")
                Text(shareCode).font(.footnote.monospaced()).textSelection(.enabled)
                Button("停止分享", action: clearShare)
            }
            TextField("填写配对码", text: $lanCode).textInputAutocapitalization(.never).autocorrectionDisabled()
                .textFieldStyle(.roundedBorder)
            Button("接收加密备份") {
                let code = lanCode
                lanCode = ""
                manager.perform {
                    let received = try await ManagerLanBackup.receive(code)
                    encrypted = received
                    receivedOverLAN = true
                    filename = "Wi-Fi 加密备份"
                    preview = nil
                    manager.notice = "已接收，请输入发送方口令并预览恢复。"
                }
            }.buttonStyle(.bordered).disabled(lanCode.isEmpty)
            Divider()
            Button("选择备份文件") { importing = true }
            if !filename.isEmpty { Text(filename).font(.subheadline) }
            Button("预览恢复") {
                let secret = password
                password = ""
                preview = nil
                manager.perform {
                    let candidate = try await manager.sessions.backupPreview(encrypted: encrypted, password: secret)
                    if receivedOverLAN,
                       !(candidate["credentials"] as? [[String: Any]] ?? []).isEmpty {
                        throw SessionError(message: "局域网迁移仅支持账号资料，请通过文件导入含登录态的加密备份。")
                    }
                    preview = candidate
                }
            }.buttonStyle(.bordered).disabled(encrypted.isEmpty || password.isEmpty)
            if let preview {
                Text("新增 \(preview["added"] as? Int ?? 0) · 已有 \(preview["existing"] as? Int ?? 0) · 代理池 \(preview["proxyPoolCount"] as? Int ?? 0) 条")
                ForEach((preview["conflicts"] as? [String] ?? []).indices, id: \.self) { index in
                    let conflicts = preview["conflicts"] as? [String] ?? []
                    Text(conflicts[index]).foregroundStyle(.secondary)
                }
                ForEach((preview["credentials"] as? [[String: Any]] ?? []).indices, id: \.self) { index in
                    let row = (preview["credentials"] as? [[String: Any]] ?? [])[index]
                    Text("\(row["alias"] as? String ?? "") · \(row["cookieCount"] as? Int ?? 0) 条 Cookie · \(row["willRestore"] as? Bool == true ? "新增账号" : "已有账号保留本机凭据")")
                        .font(.subheadline)
                }
                HStack {
                    Button("合并恢复") { overwrite = false; confirmRestore = true }
                    Button("覆盖恢复", role: .destructive) { overwrite = true; confirmRestore = true }
                }.buttonStyle(.bordered).disabled(password.isEmpty)
            }
        }
        .disabled(manager.busy)
        .task(id: shareCode) {
            guard !shareCode.isEmpty else { return }
            do { try await Task.sleep(for: .seconds(120)) } catch { return }
            clearShare()
            manager.notice = "配对码已到期。"
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in clearShare() }
        .onDisappear(perform: clearShare)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            encrypted = ""
            receivedOverLAN = false
            preview = nil
            filename = ""
            do {
                let file = try result.get()
                let scoped = file.startAccessingSecurityScopedResource()
                defer { if scoped { file.stopAccessingSecurityScopedResource() } }
                let length = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize
                guard let length, length <= 2_800_000 else { throw SessionError(message: "备份文件过大") }
                encrypted = try String(contentsOf: file, encoding: .utf8)
                filename = file.lastPathComponent
            } catch { manager.notice = error.localizedDescription }
        }
        .confirmationDialog(overwrite ? "覆盖冲突资料" : "确认合并恢复", isPresented: $confirmRestore, titleVisibility: .visible) {
            Button("确认恢复", role: overwrite ? .destructive : nil) {
                guard let preview, let checksum = preview["checksum"] as? String else { return }
                let secret = password
                password = ""
                manager.perform {
                    do {
                        let result = try await manager.sessions.restoreBackup(encrypted: encrypted, password: secret,
                            checksum: checksum, overwrite: overwrite,
                            confirmedCredentials: !(preview["credentials"] as? [[String: Any]] ?? []).isEmpty)
                        manager.apply(result)
                        manager.notice = "账号资料已恢复。"
                        encrypted = ""
                        filename = ""
                        self.preview = nil
                    } catch {
                        self.preview = nil
                        throw error
                    }
                }
            }
        } message: {
            Text("登录 Cookie 和代理密码只恢复到预览标示的新增账号。")
        }
    }

    private func clearShare() {
        manager.sessions.lanBackup.stop()
        shareCode = ""
        shareQR = nil
    }
}
