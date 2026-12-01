# 当前开发进度

2026-12-01（北京时间）。正式 iPhone 路线是同容器 Swift。发布基线 Swift 0.2.1 (2) 为 6fef305，arm64、iOS 26.0+。公开 IPA 已核对哈希和包体。完整 PR 回归在 ff1f44c，最终主线打包在 6fef305。设备逐项待验。[Release](https://github.com/harrylarry/multi-agent-account-manager/releases/tag/ios-v0.2.1) · [回归](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46295758427) · [打包](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46298000508)

## 当前入口

- 产品与架构由[有效规格](product-spec.md)和[技术架构](architecture.md)定义；具体代码、测试、旧依据和差异见[功能矩阵](feature-matrix.md)。
- [全仓审计](repository-audit.md)记录三路线关系、发布证据与迁移缺口。[历史开发与验收档案](archive/index.md)保留旧阶段原文和完整 GitHub 取证。
- 真机只使用[当前指南](../acceptance/swift-iphone-current.md)，按版本分别回填 [#41 覆盖与本机数据](https://github.com/harrylarry/multi-agent-account-manager/issues/41)、[#42 刷新、未读及 Hark 只读](https://github.com/harrylarry/multi-agent-account-manager/issues/42)、[#43 发送、审批及指纹](https://github.com/harrylarry/multi-agent-account-manager/issues/43)。

## 实施顺序

| 优先级 | 当前行动 | 完成条件 |
| --- | --- | --- |
| P0 | [#44 旧台账和房间资料迁移](https://github.com/harrylarry/multi-agent-account-manager/issues/44) | [草稿 PR #51](https://github.com/harrylarry/multi-agent-account-manager/pull/51) 已提交启动迁移与三项 Swift 回归。保留普通未决发送，房间资料按明确归属清理；损坏/写失败阻断新发送。[首轮 CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46637564953/attempts/1) 的 Windows Rust 和原 Tauri IPA 通过，两个 Apple Silicon 作业等候约 15 分钟后取消，Swift XCTest 未执行。[原生作业重试](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46637564953/attempts/2) 已排队。#41/#43 覆盖升级待验。 |
| P0 | [#45 Muse 审批风险控制](https://github.com/harrylarry/multi-agent-account-manager/issues/45) | 逐项迁移硬约束、审计及重启失败测试；开放产品问题按有效规格裁决，真机留 #43。 |
| P1 | [#46 Muse 指纹实时采集](https://github.com/harrylarry/multi-agent-account-manager/issues/46) | 真实完整流与只读补采都按发送归属验证，#43 回填。 |
| P1 | [#47 代理订阅自动刷新](https://github.com/harrylarry/multi-agent-account-manager/issues/47) | 安全刷新与失败保留，端到端 DNS/出口及订阅样本在 #41。 |
| P1 | [#48 账号时区和分组选项](https://github.com/harrylarry/multi-agent-account-manager/issues/48) | 恢复已确认交互，沿 #41/#42 验证实际设置。 |
| P1 | [#49 Hark 隔离证明候选](https://github.com/harrylarry/multi-agent-account-manager/issues/49) | 可追溯验证候选，真实完整回复后按 #43 核对。 |
| 后续 | 原生只读会话预览已在 feat/ios-native-conversation-preview | 沿原分支诊断 CI，已有代码和测试可复用，等范围裁决。 |

测试账号、原签名及设备缺失时继续推进静态与自动化。产品裁决见[规格待决项](product-spec.md#已调整与已取消)。正式功能合入及正式发布需要用户明确授权。
