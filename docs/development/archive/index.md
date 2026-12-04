# 历史开发与验收档案

- [2026-12-04 周期归档与后续产品基线](cycle-closeout.md)保存完整产品 IPA 来源、真实反馈、关闭事项及验收边界。

- [GitHub 与 Git 取证清单](github-inventory.md)覆盖各远端分支、全部 PR/Issue、标签、正式发布、Actions 和构建附件索引。
- [审计前的 current-progress.md](https://github.com/harrylarry/multi-agent-account-manager/blob/6fef3051b40df5934ef0653b440b4caa370f5a0e/docs/development/current-progress.md)固定到原主线 SHA，保留各阶段原始叙述、相对路径、回执及证据链接。
- [v4 设计](<../../叠号 iOS 借鉴 BotArk 优化设计规划 v4.md>)、[v2.1 执行计划](../../叠号开发计划-严谨执行版-v2.1-2026-11-23.md)、[v2.2 执行计划](../development-plan-v2.2.md)和[决策记录](../../开发决策记录.md)按原文保存。
- [Tauri / Spike iPhone 回执](../../acceptance/iphone-acceptance.md)、[独立 Swift T1–T10 台账](../../acceptance/swift-parity-ledger.md)和[原 #39 候选对照](../../acceptance/swift-host-parity.md)均按各自版本解释。[#38](https://github.com/harrylarry/multi-agent-account-manager/issues/38)保留阶段表、提交、失败回执和各次 CI。

0.1.24 代理重启退化、0.1.25 两次指纹零样本和 0.1.26 历史补采修复见 b8ffb6b、8eed8ff、034415b，对照 [0.1.25 构建](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/45389039398)、[Hark 只读 CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/45390431182)与 [0.1.26 补采](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/45394618651)。

## Spike 编号对照

原文局部编号保留。这里的 SP 前缀仅用于引用原实验。正式功能 ID 在[迁移矩阵](../feature-matrix.md)。

| 局部实验 ID | 范围 | GitHub 锚点 |
| --- | --- | --- |
| SP-01～SP-04 | 编译依赖、Cookie 桥、认证链、Noise 握手 | Issue #12、PR #15 |
| SP-05～SP-07、SP-15 | Muse 订阅、审批只读、额度、单发 | Issue #13、PR #16 |
| SP-08～SP-11 | VM 租约、CVM、后台 WSS、原生代理 | Issue #14、PR #16 |
| SP-12～SP-14、SP-16 | 原规划剩余编号按历史文档语境核查 | v4/v2.1 与原 Spike 文档 |
| SP-17～SP-19 | Hark REST/SSE、模型指纹、Hark 审批探查 | Issue #14、v4 Phase 0；当时 Hark 审批未列入 #14 写接口 |

2026-11-28 工作区独立 Swift 交接稿用于判读 T1–T10，当时的仅 Muse 范围已被 #39 的双服务同容器实现及验收任务覆盖。可公开复核的逐项引用见 [T0 #17](https://github.com/harrylarry/multi-agent-account-manager/issues/17)、[T2 #20](https://github.com/harrylarry/multi-agent-account-manager/issues/20)、[T9 #34](https://github.com/harrylarry/multi-agent-account-manager/issues/34) 及 [#38 的阶段档案](https://github.com/harrylarry/multi-agent-account-manager/issues/38)。

旧周期时间线见[开发进度快照](../current-progress.md)。
