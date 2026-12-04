# 功能迁移与验收矩阵

> 本矩阵已冻结为 2026-12-04 周期档案。已测基线、实测故障及保留的安全门禁见[周期归档](archive/cycle-closeout.md)。

审计基线为 Swift 0.2.1 (2) / 6fef305。路径以下均相对仓库，原 Tauri 栏以 d0a19ec 为参照，T1–T10 路径以各自 PR 头为准。T2–T10 共同位于原型分支的 native-ios/Diehao/，旧 Rust 渠道在 src-tauri/src/ 与 src-tauri/muse-native/src/，正式 Swift 在 swift-host/。同名文件按表头解析。

E1 表示源码或文档证据。E2 是指定提交的自动化，单列测试名或运行。正式包各项设备状态均为 UNVERIFIED，受外部条件阻断的路径用 BLOCKED 描述。历史回执仅对应原包。

本轮继续按「迁移与历史证据」的 30 个功能 ID 统计。完整实现 10/30，完整进入主线 10/30，正式候选完整签名真机验收 0/30。#61 和 #63 的主线安全增量已合入，真实发送、归属回执、凭据恢复及正式同容器迁移仍按各行补证。[交付收口](current-progress.md#交付收口)

清单 v10 的 108 条事件给出独立预览 E3 证据。证据覆盖 M2 演练、M3-D 本机夹具、M4 路由和编解码以及 M3-C 的部分真实读路径。正式 Bundle ID 下的 E2 集成证据及待完成项单独记录，对应功能见本表。[v10 回执](../acceptance/gateway-and-sync-m3c.md#清单-v10-集中真机回执) · [正式集成状态](current-progress.md#v10-回执后的正式集成进度)

#52 M1 的 `DH-COOKIE-PREVIEW-01`（正式预览通过与外域拒绝）和 `DH-PLATFORM-DIAGNOSTICS-01`（重启保留、ZIP 导出和私有交接）在独立预览构建 `ea30190` 上获得 `DEVICE_VERIFIED`。两项由用户操作、仓库解析器取证。该回执对应此构建和场景。[M1 用例与证据约定](../acceptance/diagnostics-m1.md) · [验收进度](current-progress.md#52-里程碑)

## #52 验收用例编号

以下为现有功能预留首个稳定用例 ID。阶段是交付顺序。M1 两项已完成独立预览真机验证，其他用例保留为验收约定，设备结果按实际包独立记录。

| 用例 ID | 阶段 | 预期证据与前置条件 |
| --- | --- | --- |
| DH-MUSE-AUTH-01 | M3 | 非主力测试账号的真实认证与失效分流，核对是否分配 VM，涉及分配先授权 |
| DH-MUSE-ACCOUNT-STATE-01 | M3-A | `e4f706b` 独立预览真机证实未选账号阻断、已选账号的认证路由通过 |
| DH-NOISE-01 | M3 | 转录用于 CI，真机核对 TLS/WSS、握手阶段及失败终止 |
| DH-MUSE-SUB-01 | M3-C | `5d8e85a` 通过真机订阅 2xx、历史响应与原生未读写回读回，v7 重现这些阶段。v10 把历史增量与订阅完成交叉核对，真实实时样本和独立 Muse 断线重连待验 |
| DH-SEND-01 | M3 | #61 已合入。分配远端会话前验证当前路由和持久台账，正式设备上仍须单次授权发送并验证 ACK、会话归属与服务端可见结果。 |
| DH-SEND-LEDGER-01 | M3 | 隔离台账验证写前失败、重启 UNKNOWN、未决禁重发，真机覆盖受 #51 门禁 |
| DH-RECONCILE-01 | M3 | 丢 ACK 后仅只读对账，验证错账号、错会话与 26 秒核对窗口 |
| DH-RECONCILE-MATCH-01 | M3-D | 清单 v8 的本机夹具通过正式 Muse 匹配器验证同会话、同摘要，以及错误会话和摘要的拒绝。目标账号和线上 ACK 补查独立验收 |
| DH-PROXY-DNS-01 | M3 | 授权测试出口独立观察 HTTP CONNECT、HTTPS CONNECT、SOCKS5 及 DNS，验证 WebView、后台额度和故障阻断 |
| DH-PROXY-FAIL-CLOSED-01 | M3 | 受控代理注入错误密码或断连，独立观测同一窗口的直连、代理和替代代理。缺观测时保留 UNVERIFIED |
| DH-ENGINE-SENTINEL-01 / DH-ENGINE-CLEANUP-01 / DH-ENGINE-QUARANTINE-01 | M2 | `4c23d28` 独立预览真机验证本机取消、强退后恢复与哨兵未见重放、清理隔离、独立用例继续及定向重测。真实远端副作用另验 |
| DH-PROXY-BINDING-01 / DH-PROXY-INVALID-CONFIG-01 | M3-B | `79dbccf` 独立预览真机的 HTTP、HTTPS、SOCKS5 绑定及本机非法配置拒绝均通过。重启绑定与账号隔离仍需取证 |
| DH-PROXY-NATIVE-EXIT-01 / DH-PROXY-WEBVIEW-EXIT-01 | M3-B | `79dbccf` 独立预览真机的 HTTP、SOCKS5 及最新 HTTPS 原生和临时 WebKit 出口均匹配预期。HTTPS 首次不匹配原因未知，DNS 与 fail-closed 仍待独立观察 |
| DH-PROXY-NATIVE-QUOTA-01 / DH-PROXY-GATEWAY-01 | M3-B | `79dbccf` 原生额度通过、网关曾超时。`8de6746` HTTPS 定向复验的租约、令牌、三段 Noise 握手和 Ping 通过。旧超时根因、各业务出口与 DNS 待独立取证 |
| DH-PROXY-SUB-01 | M4 | #58 已合入 `1b5b571`。前台到期刷新及失败源保留原池有固定 SHA 的 Swift 回归，真实订阅样本和正式签名真机仍待验。[CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/47085851230) |
| DH-SECRETS-01 | M4 | 双账号槽钥匙串隔离和同签名访问验证，观察只记录分类及状态 |
| DH-COOKIE-PREVIEW-01 | M1 | 人工触发正式预览，跨进程 ZIP 校验通过与外域拒绝 |
| DH-COOKIE-PREVIEW-REJECTION-01 | M2 | 引擎调用正式预览并核查 `validateInput/domainOutsideProvider`，与通过路径独立出结果 |
| DH-COOKIE-TRANSFER-01 | M4 | 隔离资料验证实际账号槽、写后故障回滚、导出确认与剪贴板到期。 |
| DH-COOKIE-TRANSFER-LOCAL-01 | M4 | 清单 v15 在临时 WebKit 存储中验证 Muse 双域导入、只读导出、外域拒绝、跨槽隔离，以及模拟写后丢失时读回原 Cookie。已通过 Intel 模拟器定向 XCTest。正式持久槽、Keychain 和迁移验收仍为 `UNVERIFIED`。[CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/47080282465) |
| DH-ACCOUNT-ISOLATION-01 | M4 | 真实测试槽和 WebKit/Keychain 归属、跨服务/重启及取消 |
| DH-ACCOUNT-ROUTING-01 | M4 | 清单 v9 的隔离账号文件通过正式持久化入口检查跨账号和过期路由拒绝，核对未读状态及原文件内容。WebKit、Keychain 和真机隔离另验 |
| DH-ACCOUNT-UI-01 | M4 | #57 已合入；新增及编辑支持按服务隔离的分组和设备、预设、自定义时区。精确 HEAD 的 Swift XCTest、XCUITest、诊断 ZIP 和正式编译已通过。正式签名环境的真实设置待验 |
| DH-QUOTA-01 | M3 | 观测原生额度与 WebView 回退，比对来源、未见值、陈旧数据和后台代理 |
| DH-QUOTA-NATIVE-01 | M3-A | `e4f706b` 独立预览真机两次授权通过原生额度断言，并证实未授权时未启动 |
| DH-OVERVIEW-01 | M4 | 前台刷新、部分失败、导航和未读在各入口一致 |
| DH-SESSIONS-01 | M4 | 隔离缓存验证旧数据迁移、来源优先级、重启与归属 |
| DH-HARK-REST-01 / DH-HARK-LIST-01 / DH-HARK-UNREAD-01 | M3-C | `8de6746` 独立预览真机通过会话列表、未读、REST 主会话、SSE HTTP 回执和 poll 快照。`d708f07` 的 Swift 合成回归验证重复完成去重、冲突归属和消息快照证据。线上实时事件、重复、失效与重连仍待取证 |
| DH-HARK-LIVE-01 | M3-C | `5d8e85a` 真机通过首轮 SSE、poll 与重开订阅快照。`d4fab2d` 加入真实完成后设备断网、原 SSE 中断、恢复快照和跨传输同一完成核对，待真机 |
| DH-HARK-OUTAGE-01 | M3-C | v10 真机确认设备断线、原 SSE 中断和设备网络恢复，恢复后 poll 失败。#65 的 `37b9322` 通过有界补查、会话归属、新回复保留及旧管理页未读刷新回归。真实 poll 与重连仍待验。[定向回归](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/47179805826/job/144515592578) |
| DH-APPROVAL-01 | M4 | #56、#66 已合入。保留手动决定、危险请求拦截、回执约束、审计和预算。本版本延期按任务自动续批和自动提交硬拒绝。真实审批仍待授权样本。[定向补验](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/47164916642/job/144462241513) |
| DH-HARK-APPROVAL-01 | M4 | 人工在官方 WebView 操作获授权样本，取证会话与回执 |
| DH-NOTIFY-01 | M4 | 人工配合系统权限、锁屏及前后台，核对恢复与去重 |
| DH-FP-STREAM-01 | M3 | 授权限频探针、每题隔离及完成回复，区分实时流与补采，保留 #46 |
| DH-FP-SCORE-01 | M3 | CI 对照向量与获授权完整样本评分，保留不足和取消状态 |
| DH-HARK-PROOF-01 | M3 | #49 的 Swift 状态回放确认显式会话归属、完整终态文本以及冲突分流。清单 v13 的隔离批次要求单次显式授权，核对该运行的写前台账、ACK 和完整回复。已有证明或只读对账保留证据缺口。实际签名隔离和真实回执待验 |
| DH-BACKUP-01 | M4 | #63 已合入。已验证本地代理池变更后的重新预览、恢复排除范围及代理凭据读回。真实凭据恢复、局域网配对及回退仍须隔离容器证据。 |
| DH-BACKUP-RESTORE-LOCAL-01 | M4 | 临时账号文件复用正式预览和恢复事务，核对过期预览拒绝、文件未变和有效预览恢复后读回 |
| DH-BACKUP-CODEC-01 | M4 | 清单 v8 隔离资料调用正式加密子系统，断言往返、错误口令和认证标签被改动时的拒绝；恢复事务、钥匙串和局域网配对独立验收 |
| DH-UPGRADE-01 | M4 | v11 已通过正式标识的未签名构建与合成集成回归。先在可恢复测试容器核对签名、资料读回和回退；实际日用同容器覆盖仍为 `UNVERIFIED`，受 #51 门禁 |
| DH-ROOM-CLEANUP-01 | M4 | 仅核对清理和保留范围，以合成台账及隔离旧容器验证 #44 |
| DH-ROOM-CLEANUP-LOCAL-01 | M4 | 本机隔离夹具复用正式清理和旧台账迁移，复查幂等、普通未决发送禁重放、账号缓存和备份字节不变 |
| DH-ARTIFACTS-01 | M4 | 对照现有会话入口的产物归属，未决预览按规格 |
| DH-TASK-CANCEL-01 | M4 | 先验证远端入口与回执的可用性，再对已授权任务验收 |
| DH-VM-CVM-01 | M3 | 等待可用授权样本和 TTL 证据，保留外部阻断，避免采集恢复密钥 |
| DH-PLATFORM-DIAGNOSTICS-01 | M1 | iPhone 重启、实际 ZIP 分享、私有交接和 Codex 解析 |
| DH-PLATFORM-UI-01 | M4 | 人工配合验证更新入口、登录弹窗、系统外观与无障碍 |
| DH-FUTURE-SCOPE-01 | 待裁决 | 仅保留追溯编号，按产品裁决确定后续范围 |

## 迁移与历史证据

| 功能 ID／有效性 | 原 Tauri（#15/#16） | 独立 Swift 原型 | 正式 Swift（#39） | 自动化和 CI | 真机证据及下一步 |
| --- | --- | --- | --- | --- | --- |
| DH-MUSE-AUTH／有效 | muse-native/control_plane.rs、cookie.rs、gateway.rs，#15/9f45a8e | T2 MuseCookies、T10 MuseActivityTransport | MuseAccountReader.connect、ManagerSessions.query、共享 AccountSessionCoordinator | Tauri d32511e 构建；Swift E2 用协议转录和合成登录，真实认证属 E1 | d32511e Noise/Ping 实机通过；正式需 #41/#42 真实登录及认证失效 |
| DH-NOISE／有效 | muse-native/noise.rs、transport.rs（snow） | T10 SwiftNoiseXX.swift，7bb00d9，Rust/Swift 双模式 | MuseWire.swift、MuseTransport.swift、MuseAccountReader.establishNoise（CryptoKit） | testMuseNoiseMatchesOriginalWireTranscript、testMuseTransportMatchesOriginalFrameVectors、T10 构建 13 | T10 构建 12 两模式的部分真实请求失败；#42/#43 验真实 WSS、订阅和写入 |
| DH-MUSE-SUB／有效 | muse_watch.rs、muse-native/watch.rs、task_monitor.rs | T5 MuseActivity.swift / b502aae | MuseWatch.swift、MuseAccountReader.watch、ManagerSessions 观测 | testMuseTaskObservationUsesLiveCompletionOnly、testOriginalSessionsCacheAndForegroundUnread | d32511e 观察到订阅与空闲，生成/结束去重分项不足；#42 实测断流、重连、前台补查 |
| DH-SEND／有效 | muse_send.rs、hark_send.rs、product_send.rs | T7 MuseSend.swift，f703c6d、6ffdf85 | ManagerSessions.performSend、MuseAccountReader.sendConversation、HarkAccountReader.sendMessage | testNativeComposerUsesReceiptAndReadOnlyReconciliation；旧 Rust 用例含取消前后和错回执 | 旧 Spike Muse 正确 ACK；T7 构建 12 失败回执保留。#43 双服务核对单发与回执，服务端幂等未验证 |
| DH-SEND-LEDGER／有效 | send_ledger.rs：原子写、保留早期未决，#16 | T7 MuseSend.swift：重启保存待核对，fff605b/6ffdf85 | ManagerSendLedger.swift、ManagerSessions.performSend | testSendLedgerRestoresUnknownAndStopsDuplicateSend；当前目录 fsync 为尽力；旧 Rust 有损坏和写失败用例 | #41 验旧台账路径和未决记录；#43 验重启不重发；补旧房间排除、损坏及不可写失败注入 |
| DH-RECONCILE／有效 | muse_sessions.rs、product_send.rs、hark_send.rs | T0 S3、T7 MuseSend.swift | MuseAccountReader.matchesFirstMessage、HarkAccountReader.reconcile、HarkReplyTracker | testReconciliationDoesNotAcceptOtherConversationsOrMessages、testNativeComposerUsesReceiptAndReadOnlyReconciliation | 旧 Muse 降级 26 秒；#43 用丢 ACK、错会话、耗时和重启验证仅做读请求 |
| DH-PROXY-DNS／有效 | egress.rs、muse-native/proxy.rs、webview_proxy.rs；旧 Rust SOCKS5h 域名向代理发送 | T2 AccountProxySettings.swift、MuseAccountPage.swift；T7 回调/回滚保护 fff605b | 共享 AccountProxy.swift、AccountWebViewController.swift；Muse/HarkAccountReader 配置独立 URLSession | testOpeningSessionRejectsUnusableProxyAndWrongAccount、testNativeProxyAndDualDomainCookieRecovery；Rust 有本地代理协议失败用例 | 旧三协议有历史真机回执；#41 逐一观测出口、目标 DNS、错密码/断连及双槽 WebView/WSS/REST 无直连 |
| DH-PROXY-SUB／有效，正式主线已接入前台刷新 | proxy_pool.rs、lib.rs 定时触发 | T2 AccountProxySettings.swift | ManagerProxyPool.swift、ManagerCredentials.manageProxyPool、NativeProxyView、NativeManager 前台触发 | #58 固定 SHA 的原生、旧管理页及正式设备编译通过 | #47 仍需真实订阅样本验证到期刷新、故障保留与实际账号绑定；定时背景受 iOS 调度限制 |
| DH-SECRETS／有效 | secrets.rs、共享 AccountProxy.swift | T2 AccountProxySettings、T8 AccountBackup | ManagerCredentials、ManagerAccountFile、AccountProxyKeychain | testSwiftSnapshotReadsLegacyStoreWithoutExposingProxyReference、testOpeningSessionRejectsUnusableProxyAndWrongAccount | #41 验原签名访问组、双槽错凭据、池引用及持久化；设备证据待验 |
| DH-COOKIE／有效 | account_cookies.rs、共享 AccountCookieTransfer.swift | T2 MuseCookies.swift / 73c0be3；T8 逐条导出 | ManagerCookieCodec、ManagerCredentials、AccountCookieTransfer、NativeCookieView | `e145422` 原生及旧管理页的双域恢复用例通过，覆盖 #71 的 SameSite 属性保留。独立 Apple 作业未获 Runner。[原生](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/47088630512/job/144191338168) · [旧管理页](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/47088630512/job/144191338164) | #41 仍需正式持久槽、错误域、过期、中断回滚、重启和限时剪贴板的真机证据。CHIPS/DBSC/passkey 受样本阻断 |
| DH-ACCOUNT-ISOLATION／有效 | session_manager.rs、AccountSessionCoordinator/User WebKit 槽 | T1 AccountStoreRegistry/IsolationTests；T2 MuseAccountPage | ManagerSessions、ManagerAccountFile、共享 DataStoreRegistry | testMuseAndHarkSwitchPreservesOnlyTheirOriginalStore、testReservationRetainsAccountIDAndRejectsOtherProvider | #41 同邮箱双槽、一槽未登录、跨服务、OAuth 弹窗和进程重启 |
| DH-ACCOUNT-UI／有效，部分迁移 | src/main.ts、storage.rs，预设及自定义 | T3 Dashboard.swift、T2 AccountTools.swift | NativeManager／账号表单、ManagerAccountFile；#57 已合入分组、跟随设备、城市预设及自定义 IANA 时区 | testNativeManagerEditsOriginalAccountFile、testNativeNavigationAndSettings。#65 补齐 Hark 写入和指纹的设备时区回退并通过定向 XCTest，待合入 | #41/#42 验正式设备账号入口、真实语言与时区 |
| DH-QUOTA／有效 | quota.rs、muse_native.rs、QuotaSyncRunner | T4 MuseQuota.swift / b9a3b54、d0e98ae | MuseQuota.swift、ManagerSessions.refreshPageQuotas、NativeManager.refreshQuota、共享 QuotaSyncRunner | testMuseQuotaDiscoveryAndFlightKeepUnobservedUsageDistinct、testQuotaKeepsNativeObservationAndRejectsStaleRouting、testNativeAccountRefreshProgressQuotaAndUnread | 旧 9a7c229 原生更新；T4 构建 12 原生与网页更新失败。#42 测实际数值、来源、陈旧/离线和自动同步 |
| DH-OVERVIEW／有效 | src/main.ts、task_monitor.rs | T3 Dashboard.swift / 6ce5b0e、113d87d | NativeManager 总览、搜索、会话和 Compose | testNativeNavigationAndSettings、testNativeAccountRefreshProgressQuotaAndUnread | 刷新短回执无构建 SHA。#42 分项验进度、跨服务搜索返回、导航、空态、浅深色 |
| DH-SESSIONS／有效 | muse_sessions.rs、hark_sessions.rs、src/main.ts | T3 Dashboard、T5 MuseActivity.swift | ManagerSessionCache、ManagerSessions、NativeManager | 旧缓存迁移与补扫已有 XCTest。#73 冷缓存跨服务搜索与旧搜索刷新隔离通过定向 XCTest 和 XCUITest。[搜索回归](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/47162691458/job/144454259455) | #41/#42 验旧缓存优先级及离线、跨服务归属；Hark 精确会话跳转需样本 |
| DH-HARK-REST／有效 | hark_native.rs、hark_sessions.rs、hark_tauri.rs | T2–T10 通用外壳，无等价 Hark 主协议链 | HarkAccountReader.response/recover、HarkReplyTracker | testHarkReadResponseValidation、testHarkRecoveryKeepsNewerReplyAndVerifiesConversation | #42 核对 REST/SSE/poll 一次更新、401/403、掉线、顺序及卡片与网页比对 |
| DH-APPROVAL／有效 | account_services.rs、muse-native/approvals.rs | T6 MuseApprovals.swift / 0a45435、5e3523e | MuseApprovals.swift、MuseAccountReader.decide、ManagerAccountFile.recordApproval、NativeApprovalView。#66 已合入 | 预算、持久审计、按账号恢复未决及旧管理页定向回归通过 | #43 验真实手动审批及服务端任务和工具字段。按任务自动续批和自动提交硬拒绝留待后续版本 |
| DH-HARK-APPROVAL／网页有效 | Hark WebView、task_monitor.rs | 无已验原生审批链 | NativeManager 任务/账号入口、共享 AccountWebViewController | 界面可达为 E1；合成任务覆盖见 NativeManager 回归 | #43 用真实样本走网页，不具备证实的 Hark 原生决定 API |
| DH-NOTIFY／有效，后台受限 | task_monitor.rs、muse_watch.rs、TaskWatcher/ApprovalNotifications | T5/T6 MuseActivity、MuseApprovals | NativeManager、ManagerSessions、共享 TaskWatcher 与 ApprovalNotifications | #60 固定源码通过按账号去重、原生导航及旧管理页通知审批。[通知回归](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/47161173270/job/144448743215) | 旧 d32511e 后台 475 秒空窗，实时观察失败。#42/#43 验权限、一次性决定、锁屏、低电量及回前台去重 |
| DH-FP-STREAM／有效，Muse 核心已合入 | muse_native.rs + muse-native/gateway.rs 实时订阅和历史补采 | T9 MuseFingerprint.swift / 213e6ba | `191dfef` 的 Muse 每题建独立会话，核验实时终态并在需要时只读补采历史。Hark 保留独立证明门禁 | #59 包含实时及历史回放、Swift 回归、正式 arm64 编译及 Rust 对照 | #43/#46 仍需真实 Muse 完整样本及各自来源证明。#49 仍需合法 Hark 隔离证明和真实完整回复 |
| DH-FP-SCORE／有效 | muse_native.rs、muse-native/fingerprint.rs、lmfpd | T9 MuseFingerprint；构建 12 实机 error 2 | FingerprintDetector、FingerprintSequence、FingerprintReference、ManagerSessions 账号历史。#76 补齐两套管理页的样本不足和置信度显示 | testFingerprintParsingAndFeatureDimensionsMatchDetector 与 Rust 参考向量对照。#76 组合旧管理页构建及固定源码正式 iPhoneOS arm64 编译通过。[原生编译](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/47165144986/job/144463057496) | #43 验三条真实完整样本、无样本诚实返回、原会话未污染。沿用 T9 手动低频范围 |
| DH-HARK-PROOF／有效，受门禁 | hark_send.rs、hark_native.rs，隔离诊断 | 无等价已验 Hark 结果 | ManagerSessions.verifyHarkIsolation、ManagerSendLedger.hasHarkIsolationProof，隔离诊断版新增批次入口 | Hark 解析/归属有 E2；v13 门禁与取证仍待 Swift 组合回归 | #43/#49 需签名隔离、授权测试账号和完整真实回复。正式包无既有合法证明时保持锁定 |
| DH-BACKUP／有效 | account_backup.rs、lan_backup.rs、storage.rs | T8 AccountBackup/BackupView / 2aec822 | ManagerBackupCodec、ManagerBackup、NativeBackupView、ManagerLanBackup/Wire | `e145422` 的代理池冲突预览和受控空槽凭据读回 XCTest 均通过，局域网封装有独立自动化。#72 的代理 UUID 大小写归属隔离及失败时账号文件保持原样，在综合验证树 `dcbaa9d` 的定向 XCTest 通过。[集中候选 XCTest](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/47088630512/job/144191338168) · [定向回归](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/47115769924/job/144286233263) | #41 用坏密文、错口令、不同格式、故障、重启、两机和同 UUID 数据做真实往返。T8 独立恢复码与快照策略待裁决 |
| DH-UPGRADE／已调整且有效 | 原账号文件、Keychain、WebKit 数据槽、台账 | 独立 Bundle ID，无原容器 | App.accountFile、ManagerSnapshot、ManagerAccountFile、ManagerSessionCache、共享 DataStoreRegistry | 合成旧缓存和同 UUID 隔离存储；正式 IPA 校验见审计报告 | #41 用原身份覆盖，冷启动/重启/离线逐项核对；未提供 0.2.1 真机回执 |
| DH-ROOM／已取消，清理有效 | de509c8、c70c8ba；retired_data.rs、send_ledger.rs | 无产品入口 | Swift UI 已移除；发布基线仍解码保留旧 ROOM_MESSAGE 且无旧清理入口 | Tauri cleanup_is_idempotent_and_preserves_account_data；Swift 发布基线缺相应回归 | 纳入 DH-SEND-LEDGER 的整改；仅清理房间专属本机资料，普通账号/缓存/备份/未决发送保持完整 |
| DH-ARTIFACTS／分步评估 | muse_sessions.rs、hark_native.rs、src/main.ts | 无已验完整索引 | NativeManager 中 Muse 会话产物与 NativeHarkReplies；独有预览分支另见报告 | testMuseHistoryAndArtifactsRequireConversationOwnership、testHarkRecoveryKeepsNewerReplyAndVerifiesConversation | #42 对照有归属的会话入口；完整索引/常驻入口及空间/看板需独立证据 |
| DH-TASK-CANCEL／部分实现 | v4 Phase 2，历史参考客户端有按会话发送的 Muse 停止请求 | 原型有本机取消 | 已登录 Muse 账号的最近会话及搜索结果提供「在 Muse 停止生成」，打开所选账号的官方会话，由用户点击网页停止控件 | 官方网页受控会话在流式生成中停止，刷新后仍保留截断回复；正式 App 入口单独验证 | Muse 服务端取消回执及终态仍为 UNVERIFIED；Hark 公开产品说明未确认等价能力 |
| DH-VM-CVM／外部阻断 | muse_native.rs 探针，#14 | T0，正式方式前置结论 | MuseAccountReader 认证能力诊断及现有网页入口 | 静态区分身份与 VM 错误，未见可依赖的服务端 TTL/续租证据 | d32511e 只确认 VM 已分配；#42 有 CVM 实样才验，禁止接触 recovery key |
| DH-PLATFORM／有效 | updater.rs、UIKit、官网 WebView | T1–T3 独立 UI | ManagerPlatform、NativeManager、共享 UIKit/WebKit | 原生与原管理页均有 CI，正式清单与 IPA 摘要独立复核 | #42 核对应用内更新、登录弹窗、视频、键盘、缓存回收及系统无障碍 |
| DH-FUTURE／未决 | v4 Phase 5 | 无正式阶段 | 现有只读预览分支 c4643c2；Share Extension、Shortcuts 等未排期 | 预览分支 11 月 30 日多次 CI 失败／取消 | 在现有分支定位 CI 后再评估可用性，具体上线范围待裁决 |

Swift E2 统一参考 [PR #39 完整回归](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46295758427) 和[最终 main 构建](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46298000508)。测试位于 [ManagerCoreTests.swift](../../swift-host/ManagerCoreTests.swift) 与 [ManagerTests.swift](../../swift-host/ManagerTests.swift)。T1–T10 各次验证见 [Issue #38 历史阶段表](https://github.com/harrylarry/multi-agent-account-manager/issues/38)、[原型台账](../acceptance/swift-parity-ledger.md) 和 [PR/分支取证](archive/github-inventory.md)。旧真机逐版本回执见 [Tauri／Spike 档案](../acceptance/iphone-acceptance.md)。
