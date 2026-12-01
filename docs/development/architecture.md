# 叠号 iPhone 当前技术架构

基准 [6fef305](https://github.com/harrylarry/multi-agent-account-manager/commit/6fef3051b40df5934ef0653b440b4caa370f5a0e)，正式目标由 [swift-host/project.yml](../../swift-host/project.yml) 列出。XcodeGen 生成工程，正式打包使用 iOS 26.0、原应用 ID 和 Xcode 26；预览打包采用独立标识。Swift Release 编译目标没有链接 swift-host/core 的 Rust 桥。

| 层 | 正式实现和边界 |
| --- | --- |
| App / UI | App.swift 负责 UIKit 生命周期与导航衔接，NativeManager.swift 管理 SwiftUI 状态、菜单、会话与诊断。原 UIKit Liquid Glass、WKWebView 控制器、Cookie 桥及账号停驻页沿用旧插件中的 Swift 源文件。对照编译分支可加载原管理页；发布包以 SwiftUI 为入口。 |
| 账号边界 | ManagerSnapshot/ManagerAccountFile 读取原 Application Support 包标识目录中的 accounts.json，快照对 UI 去敏。DataStoreRegistry 按 UUID 定位持久 WKWebsiteDataStore；ManagerCredentials 与 AccountProxyKeychain 负责按账号和池项访问凭据。打开、写回、跨服务查询要重复验证服务、UUID 及路由身份。 |
| 迁移 | ManagerSessionCache 读取旧 tauri://localhost WebKit localStorage，写入 sessions-cache-v2.json，已有账号原生缓存优先。ManagerSendLedger 解码旧 v1 台账并将未结束发送转 UNKNOWN。备份编解码读取原兼容版本，凭据恢复经独立槽、落盘预留及清理。 |
| 连接与协议 | ManagerSessions 负责作用域、取消、前台补查和写入协调。MuseAccountReader 处理 Cookie、账户认证及 gateway，MuseWire/MuseTransport 实现 CryptoKit Noise XX、加密帧及流通道。HarkAccountReader/HarkReplyTracker 使用 REST、SSE、poll 和归属去重。 |
| 代理 | WebKit 与 URLSession 都经 AccountProxyApplier 建立每账号配置。账号路由有变化时丢弃旧结果。旧 Rust egress/proxy 具备显式隧道与远端 DNS 行为，Swift 借系统网络栈，跨协议 DNS 和出站验证见 #41。订阅通过控制面 URL，账号业务请求遵循本账号代理。 |
| 写路径 | 发送先持久化 PREPARED，发出前持久化 IN_FLIGHT，再转 CONFIRMED/UNKNOWN/DEFINITIVELY_FAILED。未知对账仅查询原绑定目标。Muse 审批先重新读取服务端详情，校验 ID、会话、时限、选项与路由，持久化尝试后发一次并记回执。 |
| 状态、数据恢复 | MuseQuota/MuseWatch、QuotaSyncRunner、TaskWatcher 与 ApprovalNotifications 负责观测和本地通知。ManagerBackupCodec、ManagerBackup、ManagerLanBackup/Wire 分别承担格式、恢复事务和配对传输；FingerprintDetector/Sequence/Reference 负责本地解析评分，采样由 ManagerSessions 发起。 |

## 仍维护的对照面

- src-tauri、src 和旧构建工作流保留 Tauri 平台及对照能力。swift-host/core 及桥头文件保留早期迁移实现；以 XcodeGen 源清单、编译条件和 IPA 验证实际路径。
- native-ios 保留已合入的 T1 独立目标，T2–T10 递进实现留在原分支。跨路线共享功能从当前正式源改动，移植历史测试或安全规则时引用源提交。
- 版本以 Swift XcodeGen 配置、实际 plist 和发布标签为准。package.json 及 Tauri 0.2.0 配置属于旧对照链路，静态版本值不能用来识别 Swift 包。
- 发布前分别记录完整 PR 回归、最终提交打包、真机设备结果。工作流的原管理页对照测试和 Swift 核心测试分别归档，测试数量也随分支变化。

## 构建与证据入口

在 Apple Silicon Mac 上使用 Xcode 26 / iOS 26 Simulator 与 XcodeGen：

~~~sh
xcodegen generate --spec swift-host/project.yml
open swift-host/DiehaoManager.xcodeproj
~~~

在 DiehaoManager scheme 运行核心与 UI 测试。[Swift 对照与原生工作流](../../.github/workflows/swift-host.yml)定义与 CI 一致的设备选择、测试分组、预览包和同标识构建。[当前真机指南](../acceptance/swift-iphone-current.md)列出签名、构建绑定和设备回执步骤。
