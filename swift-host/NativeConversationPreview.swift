import SwiftUI

@MainActor
struct NativeConversationPreview: View {
    private struct TaskIdentity: Equatable {
        let key: ManagerConversationPreviewState.Key?
        let retry: Int
    }

    @ObservedObject var manager: NativeManager
    let thread: NativeManager.Thread
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var state = ManagerConversationPreviewState()
    @State private var retry = 0

    private var available: Bool {
        manager.account(thread.account.key)?.authenticated == true &&
            !manager.conflicts.contains { $0.id == thread.account.id } &&
            manager.activeKey == nil && manager.switchingKey == nil
    }

    private var requestKey: ManagerConversationPreviewState.Key? {
        guard available, scenePhase == .active,
              let context = try? manager.sessions.conversationContext(provider: thread.account.provider, uuid: thread.account.id) else {
            return nil
        }
        return .init(provider: thread.account.provider, account: thread.account.id, thread: thread.threadID, context: context)
    }

    private var identity: TaskIdentity { .init(key: requestKey, retry: retry) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(verbatim: thread.title).font(.title2.bold())
                    Text((thread.account.provider == "muse" ? "Muse" : "Hark") + " · " + thread.account.alias)
                        .font(.subheadline).foregroundStyle(NativeManagerPalette.secondary)
                    Text("按需联网读取正文，仅在此预览中暂存；会话列表缓存不包含正文。")
                        .font(.footnote).foregroundStyle(NativeManagerPalette.secondary)
                    if !available {
                        Text("账号已不可用或页面已切换，请关闭预览后重新选择。")
                    } else if scenePhase != .active {
                        Text("预览已暂停。")
                    } else if let key = requestKey {
                        // Hide an old body synchronously, before SwiftUI schedules the replacement task.
                        if state.key == key { content } else { loading }
                    } else {
                        Text("账号设置已变化或登录状态不可用，请关闭预览后重新选择。")
                    }
                }
                .frame(maxWidth: 680, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(16)
            }
            .background(NativeManagerPalette.page)
            .foregroundStyle(NativeManagerPalette.ink)
            .navigationTitle("对话预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { state.invalidate(); dismiss() }
                        .accessibilityIdentifier("conversation.close")
                }
            }
        }
        .tint(NativeManagerPalette.blue)
        .privacySensitive()
        .task(id: identity) { await load(key: requestKey) }
        .onChange(of: scenePhase) { _, phase in if phase != .active { state.invalidate() } }
        .onDisappear { state.invalidate() }
    }

    private var loading: some View {
        ProgressView("正在读取对话…").accessibilityIdentifier("conversation.loading")
    }

    @ViewBuilder private var content: some View {
        switch state.phase {
        case .idle, .loading:
            loading
        case .failed(let message):
            Text(verbatim: message).accessibilityIdentifier("conversation.error")
            Button("重试") {
                guard case .failed = state.phase else { return }
                state.invalidate()
                retry += 1
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("conversation.retry")
        case .loaded(let conversation):
            Text(conversation.completeness.notice)
                .font(.footnote).foregroundStyle(NativeManagerPalette.secondary)
                .accessibilityIdentifier("conversation.completeness")
            if conversation.hasOmittedContent {
                Text("部分消息含图片/附件或其他事件，已略过，请在网页核对。")
                    .font(.footnote).foregroundStyle(NativeManagerPalette.secondary)
                    .accessibilityIdentifier("conversation.omitted")
            }
            if conversation.messages.isEmpty {
                Text(conversation.completeness == .complete ? "此对话暂无消息。" : "本次读取未返回可预览消息，请在网页核对。")
                    .accessibilityIdentifier("conversation.empty")
            } else {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(conversation.messages) { message in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(message.role == .user ? "你" : "助手")
                                .font(.caption.bold()).foregroundStyle(NativeManagerPalette.secondary)
                            Text(verbatim: message.text).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(14)
                        .background(NativeManagerPalette.surface, in: RoundedRectangle(cornerRadius: 16))
                        .accessibilityIdentifier("conversation.message.\(message.id)")
                    }
                }
            }
        }
    }

    private func load(key: ManagerConversationPreviewState.Key?) async {
        guard !Task.isCancelled, let request = state.begin(key) else { return }
        do {
            let conversation = try await manager.sessions.conversation(provider: request.key.provider,
                uuid: request.key.account, thread: request.key.thread)
            try Task.checkCancellation()
            guard requestKey == request.key else { state.cancel(request); return }
            state.finish(.success(conversation), for: request)
        } catch {
            guard !Task.isCancelled, !(error is CancellationError), requestKey == request.key else {
                state.cancel(request)
                return
            }
            state.finish(.failure(error), for: request)
        }
    }
}
