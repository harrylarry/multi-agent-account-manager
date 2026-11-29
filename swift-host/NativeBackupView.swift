import SwiftUI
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
            Button("选择备份文件") { importing = true }
            if !filename.isEmpty { Text(filename).font(.subheadline) }
            Button("预览恢复") {
                let secret = password
                password = ""
                preview = nil
                manager.perform { preview = try await manager.sessions.backupPreview(encrypted: encrypted, password: secret) }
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
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            encrypted = ""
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
}
