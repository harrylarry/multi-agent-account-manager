# 原生对话预览与独立网页入口

当前本地实现状态与所有证据请见工作树根目录 [`CONVERSATION_PREVIEW_HANDOFF.md`](../../CONVERSATION_PREVIEW_HANDOFF.md)。

实现涵盖：按账号上下文读取 Muse 可核验文本、完整性提示、原生 SwiftUI 消息预览、会话行独立网页按钮、过期请求状态机、Hark 的明确不支持提示、模型与模拟器 UI 回归测试。Muse 分页协议未查明，不猜 cursor；Hark 快照不能冒充完整历史。无离线正文缓存。

**状态：BLOCKED，需 macOS/Xcode 26 执行新增测试及 iOS 构建。** Windows 本地现有 JavaScript/IPC 回归 14/14 通过；这不能替代 Swift 编译和真机验收。实现分支 `feat/ios-native-conversation-preview`，HEAD `6fef3051b40df5934ef0653b440b4caa370f5a0e`，未提交/推送。
