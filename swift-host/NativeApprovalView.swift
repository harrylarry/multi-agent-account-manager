import SwiftUI

@MainActor
struct NativeApprovalView: View {
    @ObservedObject var manager: NativeManager
    let account: NativeManager.Account

    struct Item: Identifiable {
        let id: String
        let title: String
        let scopeID: String
        let expiry: Int64
        let choices: [Choice]
        let submissionNotice: String?

        init?(_ row: [String: Any]) {
            guard let id = row["id"] as? String, let scope = row["sessionScopeId"] as? String,
                  let expires = row["expiresAtMs"] as? NSNumber, row["status"] as? String == "pending" else { return nil }
            self.id = id
            scopeID = scope
            expiry = expires.int64Value
            title = row["displayName"] as? String ?? row["kind"] as? String ?? "待审批"
            choices = (row["choices"] as? [[String: Any]] ?? []).compactMap(Choice.init)
            switch row["localSubmissionState"] as? String {
            case "unresolved": submissionNotice = "本机有提交记录，结果待核对。请打开账号查看。"
            case "confirmed": submissionNotice = "本机已有确认回执。请打开账号核对当前状态。"
            default: submissionNotice = nil
            }
        }
    }

    struct Choice: Identifiable {
        let id: String
        let scope: String?
        let binding: MuseApprovals.ScopeBinding?
        let title: String
        var permanent: Bool { id == "allow_always" }

        init?(_ row: [String: Any]) {
            guard let decision = row["decision"] as? String else { return nil }
            switch decision {
            case "allow_always": title = "始终允许"
            case "allow_once": title = "允许一次"
            case "deny": title = "拒绝"
            default: return nil
            }
            id = decision
            scope = row["scope"] as? String
            if let value = row["binding"] as? [String: String], let tool = value["tool"], let target = value["target"] {
                binding = .init(tool: tool, target: target)
            } else { binding = nil }
            if permanent && binding == nil { return nil }
        }
    }

    @State private var items: [Item] = []
    @State private var pendingReviews: [ManagerApprovalAudit.PendingReview] = []
    @State private var auditStatus: String?
    @State private var status = "正在读取待审批…"
    @State private var selected: (Item, Choice)?
    @State private var permanent: (Item, Choice)?
    @State private var showConfirmation = false
    @State private var showPermanent = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !status.isEmpty { Text(status).font(.subheadline) }
            if let auditStatus { Text(auditStatus).font(.subheadline) }
            if !pendingReviews.isEmpty {
                DisclosureGroup("本机待核对（\(pendingReviews.count)）") {
                    Text("这些提交尚无确认回执。请打开账号在服务页面核对。")
                    ForEach(pendingReviews) { entry in
                        Text(Date(timeIntervalSince1970: Double(entry.reservedAt) / 1_000),
                             format: .dateTime.month().day().hour().minute())
                    }
                }
            }
            ForEach(items) { item in
                DisclosureGroup(item.title) {
                    Text(Date(timeIntervalSince1970: Double(item.expiry) / 1000), style: .time)
                    if let notice = item.submissionNotice { Text(notice) }
                    ForEach(item.choices) { choice in
                        Button(choice.title, role: choice.id == "deny" ? .destructive : nil) {
                            selected = (item, choice)
                            showConfirmation = true
                        }
                    }
                }
            }
            Button("刷新待审批") { manager.perform { try await load() } }.buttonStyle(.bordered)
            Button("打开账号") {
                manager.perform { try manager.sessions.open(provider: account.provider, id: account.id) }
            }.buttonStyle(.borderedProminent)
        }
        .disabled(manager.busy)
        .task {
            do { try await load() }
            catch { status = error.localizedDescription }
        }
        .confirmationDialog(selected?.1.title ?? "审批", isPresented: $showConfirmation, titleVisibility: .visible) {
            Button("确认", role: selected?.1.id == "deny" ? .destructive : nil) {
                guard let selected else { return }
                if selected.1.permanent {
                    permanent = selected
                    showPermanent = true
                } else { submit(selected) }
            }
        } message: {
            if let selected { Text("在「\(account.alias)」对「\(selected.0.title)」执行「\(selected.1.title)」。") }
        }
        .alert("确认持久授权", isPresented: $showPermanent) {
            Button("取消", role: .cancel) { permanent = nil }
            Button("确认持久授权", role: .destructive) {
                if let permanent { submit(permanent) }
                permanent = nil
            }
        } message: {
            if let binding = permanent?.1.binding {
                Text("后续「\(binding.tool)」针对「\(binding.target)」的相关请求可能继续被允许。")
            }
        }
    }

    private func load() async throws {
        refreshPendingReviews()
        items = []
        status = "正在读取待审批…"
        let response: [String: Any]
        do {
            response = try await manager.sessions.approvals(uuid: account.id)
        } catch {
            status = "暂时无法确认待审批"
            throw error
        }
        guard response["ok"] as? Bool == true else {
            items = []
            status = "暂时无法确认待审批"
            return
        }
        items = (response["items"] as? [[String: Any]] ?? []).compactMap(Item.init)
        status = items.isEmpty ? "当前没有待审批" : ""
    }

    private func refreshPendingReviews() {
        do {
            pendingReviews = try manager.sessions.pendingApprovalReviews(uuid: account.id)
            auditStatus = nil
        } catch {
            pendingReviews = []
            auditStatus = error.localizedDescription
        }
    }

    private func submit(_ selected: (Item, Choice)) {
        manager.perform {
            defer { refreshPendingReviews() }
            let (item, choice) = selected
            var request: [String: Any] = ["approvalId": item.id, "sessionScopeId": item.scopeID,
                "expiresAtMs": item.expiry, "decision": choice.id, "permanentConfirmed": choice.permanent]
            request["scope"] = choice.scope
            if let binding = choice.binding { request["binding"] = ["tool": binding.tool, "target": binding.target] }
            try await manager.sessions.decideApproval(uuid: account.id, decision: request)
            manager.notice = "审批结果已确认。"
            try await load()
        }
    }
}
