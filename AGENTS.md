# AGENTS.md — 叠号项目开发约定

> 以[产品基线与周期归档](docs/development/archive/cycle-closeout.md)核对已测 IPA、主线和现有产品限制。涉及当前需求时读取[产品规格](docs/development/product-spec.md)和[技术架构](docs/development/architecture.md)。功能矩阵、#52、历史计划和验收档案可供追溯。

## 一、用户驱动的单任务迭代

- 由用户提出一个明确的功能需求、使用问题或优化建议后启动迭代。当前任务由同一负责人完成需求确认、定位、实现、自检、合并准备及交付。
- 原则上一项任务对应一个 Issue 和一个 PR。沿用仍适用的现有记录，工作范围限于该任务。历史遗留项只有在用户明确提出后才进入实施范围。
- 以实际产品改善、对应 SHA 的可测试 IPA 和定向验收为交付。测试、诊断及文档服务于当前改动，复用已经有效的证据。
- 涉及产品取舍、真实写入或资料安全时集中提出所需授权。完成当前任务后等待用户提出下一项需求。

## 二、GitHub 是可接续的项目记录

- **版本化需求与 ADR**：长期产品约束、重要技术取舍与决策变更。
- **GitHub Issue**：单个任务的范围、验收项、依赖、状态、阻断、下一动作。
- PR、commit 和 SHA 记录实际差异，Actions 保存关联的验证结果。测试基线标签固定已测工件的源码，正式发布由独立 Release 记录。
- [当前进度](docs/development/current-progress.md)保存阶段接续快照和证据链接。候选包、主要阻断或下一步变化时更新快照，逐项结果记录在关联 Issue 或 PR。
- `.muse-graph/`、邮件、聊天可以作为辅助线索，但不得成为唯一来源，也不得与 Issue/PR 的事实冲突。图谱更新不再是每个任务的必需交接环节；需要时按其协议同步，且必须引用 Issue/PR/SHA。
- 每次接续先读 Issue、关联 PR、最近提交与 Checks，再核对仓库代码；有分支/PR 就在原上下文继续。
- 只有发生 Agent 切换或长时间阻塞时才写简短接续评论：当前 Issue/PR、main 与 HEAD SHA、已完成和未完成项、测试/真机结果、阻断、下一动作。能安全推送的 WIP 留在原分支，禁止将未验收的 WIP 直接合入主线。
- 如果前任的本地修改未提交/未推送，必须说明无法从 GitHub 恢复的部分，从最后可见 SHA 继续。不得声称已接收到不可见的上下文。

## 三、状态与证据

- 任务状态：`NOT_STARTED` / `IN_PROGRESS` / `CODE_READY` / `CI_PASSED` / `DEVICE_VERIFIED` / `MERGED` / `BLOCKED` / `FALLBACK_ACCEPTED`。
- 证据等级：E0 推测、E1 文档/静态源码、E2 自动化测试与 CI、E3 真机可复现步骤与日志、E4 发布包真实使用。
- 代码写完不等于 CI 通过、真机验收、合入或发布；每个事实都用对应 SHA、Actions Run、构建和设备证据支持。未验证记 `UNVERIFIED`，遇阻记 `BLOCKED`。

## 四、本仓库的验证入口

| 范围 | 命令 / 位置 |
|---|---|
| 前端类型与打包 | `npm ci && npm run build`（`tsc && vite build`） |
| 工作流语法 | `.github/workflows/checks.yml` 的 actionlint job；本地可用 `actionlint` |
| Rust（muse-native） | `cargo test --manifest-path src-tauri/muse-native/Cargo.toml`；`cargo clippy --manifest-path src-tauri/muse-native/Cargo.toml --all-targets` |
| Rust（主 crate） | 由 iOS 构建验证（本机无完整 SDK 时不得伪报通过） |
| iOS IPA | Swift 发布在最终 `main` 上手动运行 `Swift manager and original comparison`，产物 `diehao-swift-release-unsigned`。`Build unsigned Tauri iOS IPA` 产出对照包 `ios-unsigned-ipa` |
| 快速检查 | `main`、`spike/**` 的 push 触发 [Quick checks](.github/workflows/checks.yml)；其他分支按各工作流触发条件核对 |

正式 Swift iPhone 构建使用 Xcode 26，最低 iOS 26.0。Rust 的 iOS target 检查在 macOS 上执行。已发布旧包的系统要求以对应 Release 为准。Swift 迁移候选的构建与验收见 [当前 Swift 验收指南](docs/acceptance/swift-iphone-current.md)。

## 五、测试、安全和权限

- 认证、发送、审批、代理 fail-closed、备份恢复、同容器升级等高风险改动必须遵守开发计划中的失败路径测试、真机验证和回滚门禁。当前 Agent 负责自检，必要时按风险另请复核，**但复核不是某个固定 Agent 的独占职责**。
- 不得向公开仓库、Issue、PR、Actions 日志或构建产物泄漏 Cookie、token、代理密码及真实账号隐私；不要随意 force-push 已公开提交。
- 保留 iPhone App、Muse 与 Hark、WebView 会话及本机多账号隔离、切换、代理和额度同步。协作房间已取消。现行 iPhone 正式路线为同容器 Swift，逐版本设备结果独立记录。
- `main` 的版本号、Bundle ID（`com.ldjx.accountmanager`）、签名与发布流程不随开发分支改动；Spike 版独立的 bundle id 只在 Spike 分支使用。
- 仅为当前改动补充必要的诊断、验收和回归。诊断采用允许列表和关联 ID。由用户主动导出并私下交接设备报告，按实际构建回填到当前 Issue。[诊断操作与格式](docs/acceptance/diagnostics-m1.md)

## 六、每次开始的动作

1. 同步 main，核对当前 Issue、关联 PR、检查与工作树状态。
2. 核对本任务的范围和验收要求，在对应分支或 PR 内实施。
3. 按「核对、实现、必要测试、合并授权、IPA 交付与定向验收」完成当前任务。正式发布、日用 App 覆盖、真实服务写入、删除历史成果和改写公开历史各自需要明确授权。
4. 阻塞时记录原因、证据和可行方案，先完成当前任务内的独立部分。
