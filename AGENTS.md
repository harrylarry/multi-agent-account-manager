# AGENTS.md — 叠号项目开发约定

> 本文件约束仓库开发。接续工作先读[有效产品规格](docs/development/product-spec.md)、[当前进度](docs/development/current-progress.md)、[技术架构](docs/development/architecture.md)及[迁移矩阵](docs/development/feature-matrix.md)。
> [历史档案](docs/development/archive/index.md)保留 v4、v2.1/v2.2、已确认决策、Tauri Spike 和独立 Swift 证据。实质需求冲突提交用户裁决，其他独立切片继续。
> 同容器 Swift 已通过 [PR #39](https://github.com/harrylarry/multi-agent-account-manager/pull/39) 合入。真机使用[当前指南](docs/acceptance/swift-iphone-current.md)并回填 Issue #41–#43。新功能编号使用 DH- 前缀，历史 Spike 局部编号写为 SP-，GitHub 引用保留 Issue # 或 PR #。

## 一、优先一个 Agent 连续开发

- 尽量由同一个 Agent 连续推进整个项目或阶段，包括核查需求、设计、编码、测试、自检、更新 PR 和收尾。**不按 Agent 名字预设规划、开发、审核、集成等固定分工**。
- 当前接手的 Agent 对当前任务完整负责。即使 Issue、PR 或代码由另一个 Agent 创建，也应在授权范围内继续，不得以“不是我的任务”“我只负责审核”为由推诿。
- 同一时刻只推进一个主开发任务；已有 Issue/PR 必须优先沿用，不得因更换 Agent 新开重复任务或平行实现。
- 改变用户已决定的产品功能、降低安全限制或越过审批，必须先取得用户明确同意。
- 沿用 [#52 真机自动化验收、结构化诊断与反馈闭环](https://github.com/harrylarry/multi-agent-account-manager/issues/52)。诊断和批次具备条件后优先用于正式 Swift 集成、迁移回归和已确认的 #41–#49 缺口修复，按功能 ID、证据级别和实际构建归档。新增产品范围及四项待定决策仍须产品确认。
- 四项待产品裁决保持待确认，独立的验收基础设施可按现有规格推进。遇 Apple Runner 排队或设备条件缺失时，记录阻断、对应 SHA 和作业链接，保持原验收标准。
- 区分 Runner 排队、设备初始化失败、实际测试失败和已通过的作业。补跑缺失项时固定源 SHA、核对范围并保留已通过的证据。对审批或覆盖准备完成的候选保持 HEAD 稳定，继续独立开发。

## 二、GitHub 是可接续的项目记录

- **版本化需求与 ADR**：长期产品约束、重要技术取舍与决策变更。
- **GitHub Issue**：单个任务的范围、验收项、依赖、状态、阻断、下一动作。
- **PR、commit、SHA**：实际代码、修改原因和差异；**GitHub Actions**：与 SHA 关联的测试结果；**Release/tag**：真正发布的交付。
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
- 新增或修改业务功能时随改动补齐适用的诊断事件、验收用例与回归测试。诊断采用允许列表和关联 ID。由用户主动导出并私下交接设备报告，按实际构建回填。[M1 诊断操作与格式](docs/acceptance/diagnostics-m1.md)
- #52 优先完成代码审查、CI、模拟器、协议回放和受控故障回归。未取得的真机证据按功能、构建和缺口记录，继续无依赖的工作。合成样本、真实服务与真机证据分别记录。
- 集中交付多个可验收场景，优先合并账号与代理准备、授权确认和诊断导出。缺少实时样本先补齐受控触发与关联，同一手工场景只在新增证据条件成立时复验。使用真实测试账号自动触发前须取得对应远端操作与副作用授权，保留发送、fail-closed、隔离和迁移门禁。

## 六、每次开始的动作

1. `git fetch`，确认 `main`、当前 Issue、关联 PR、最近 Checks 与工作树状态。
2. 读 Issue 的验收清单与最近一条进度评论；有分支/PR 就在原上下文续做。
3. 只推进一个主任务。按 `核对 → 连续实现和自动化验证 → 更新 Issue/PR → 集中真机验收 → 授权合入` 闭环。正式功能 PR 合入、正式发布、删除历史成果和改写公开历史须取得明确授权。
4. 阻塞时记录原因、证据和可行方案，继续处理不受阻的部分，不擅自简化目标。
