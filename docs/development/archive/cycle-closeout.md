# 本周期归档与后续产品基线

收尾日期 2026-12-04。后续由用户逐项提出需求，历史开发计划、30 项功能矩阵、[#52](https://github.com/harrylarry/multi-agent-account-manager/issues/52) 和各版本验收资料保留为档案。

## 已安装测试版的源码与工件

| 项目 | 核对结果 |
| --- | --- |
| 版本标签 | `baseline/ios-0.2.1-a674ef1` |
| 测试版源码 | `a674ef1e99f010a297b3d0043611670f8ca14213` |
| 版本与平台 | 叠号测试 Swift 0.2.1 (2)，arm64，iOS 26.0+，验收清单 2 |
| 测试 Bundle ID | `com.ldjx.accountmanager.product-test`，双代迁移另用 `com.ldjx.accountmanager.migration-test` |
| IPA SHA-256（发出的未签名原件） | `52f64d749faec6d4487f6bf0519c74d4c01ca362b4a0b02016d3442ab0482fb7` |
| 工件 | [完整 Swift IPA](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/47248641834/artifacts/15797875525)（本机文件名 `diehao-swift-product-test-a674ef1-unsigned.ipa`） |
| 周期收尾时的产品主线 | `92cad6d2862fbde56c4eafd36104f35a28c94586`。测试版是其祖先，后续产品增量为 [#78](https://github.com/harrylarry/multi-agent-account-manager/pull/78) 的 Muse 官方会话停止入口 |
| 最新正式 Release | [ios-v0.2.1](https://github.com/harrylarry/multi-agent-account-manager/releases/tag/ios-v0.2.1)，源码 `6fef3051b40df5934ef0653b440b4caa370f5a0e` |

IPA 的 ZIP 完整性、内嵌 SHA、Bundle ID、版本和 SHA-256 已复核。用户实测对应最近交付的完整产品包，本次回执为用户文字反馈，未收到签名后文件摘要或设备诊断包。

## 产品能力及真实验收边界

- 已实现能力包括 Muse/Hark 多账号管理、隔离官网会话、分组和时区、跨服务搜索、代理池和前台订阅刷新、额度与未读同步、发送台账和只读对账、Muse 手动审批和审计、通知、Cookie 与加密备份、指纹入口、结构化诊断和导出。各场景有各自的验收证据。
- 用户回执确认双代隔离迁移实测未发现问题。范围为隔离标识 Build 2 `6fef305` 到 Build 3 `0db9174` 的实际操作，按文字证据保留。正式日用容器的签名兼容、覆盖和真实资料可恢复性仍为 UNVERIFIED。
- 用户报告完整测试版的**模型指纹存在实际故障**。失败阶段及根因未知，按 [#46](https://github.com/harrylarry/multi-agent-account-manager/issues/46) 留档。已有模拟器和历史样本不改变本次故障状态。
- Muse 网页受控样本已有截断及刷新后保留证据。#78 已进入主线，原生与旧页回归已通过，已测 IPA 早于该 PR。Muse 原生服务端取消仍为 UNVERIFIED，Hark 停止能力尚未证实。Muse 按任务自动续批和自动提交硬拒绝保持延期。
- 正式实际发送与完整回复、真实审批及通知、实时完成与协议去重、真实代理订阅样本仍有验收缺口。代理 DNS 及 fail-closed 需要独立出口和 DNS 观测，保持 UNVERIFIED。未知发送只读对账，保留账号归属、发送台账、审批预算和安全阻断。覆盖日用 App 及正式发布继续分别取得授权。
- 冻结的历史未决事项包括独立 Cookie 池与绑定规则、独立恢复码和快照策略、分享／快捷指令和只读入口扩展、自动指纹调度与服务方空间／看板能力验证。参见[产品规格](../product-spec.md)中的原决策记录。

## 事项最终状态

| Issue | 关闭原因 | 归档说明 |
| --- | --- | --- |
| [#41](https://github.com/harrylarry/multi-agent-account-manager/issues/41) | 归档，未标记完成 | 双代隔离迁移实测未发现问题（用户回执）。日用 App 原签名、生产同容器覆盖、真实资料恢复、独立 DNS 和 fail-closed 仍未验证。 |
| [#42](https://github.com/harrylarry/multi-agent-account-manager/issues/42) | 归档，未标记完成 | 保留独立预览的刷新、额度和只读同步证据。正式设备完整回归、真实实时完成、重复事件与断线补查仍缺对应取证。 |
| [#43](https://github.com/harrylarry/multi-agent-account-manager/issues/43) | 归档，未标记完成 | 已合入持久发送台账、审批约束和指纹入口，保留自动化证据。真实发送、完整回复、真实审批和系统通知仍缺完整回执。用户实测发现模型指纹故障，见 #46。 |
| [#44](https://github.com/harrylarry/multi-agent-account-manager/issues/44) | 已完成本 Issue 范围 | 旧房间专属资料清理、普通未决发送保留、损坏台账或写盘失败阻止新发送已集成。日用容器升级验收另见 #41。 |
| [#45](https://github.com/harrylarry/multi-agent-account-manager/issues/45) | 已完成本 Issue 范围 | 本版确认范围内的手动审批、危险请求拦截、回执约束、预算和持久审计已合入。按任务自动续批及自动提交硬拒绝延期，真实审批和系统通知另见 #43。 |
| [#46](https://github.com/harrylarry/multi-agent-account-manager/issues/46) | 归档，未标记完成 | 实时采集、隔离样本和只读补采已有实现及自动化证据。用户本轮实测发现模型指纹故障，具体失败阶段和根因未知，按已知故障冻结，未修复。 |
| [#47](https://github.com/harrylarry/multi-agent-account-manager/issues/47) | 已完成本 Issue 范围 | 前台到期自动刷新、失败保留原池和账号引用已合入并通过自动化验证。真实订阅样本和实际出口另见 #41。 |
| [#48](https://github.com/harrylarry/multi-agent-account-manager/issues/48) | 已完成本 Issue 范围 | 账号分组、设备／城市／自定义时区及空组复核已在 #57 合入，原生和旧页回归通过。 |
| [#49](https://github.com/harrylarry/multi-agent-account-manager/issues/49) | 已完成本 Issue 范围 | 已交付含 Hark 隔离发送证明入口的完整测试候选，证明绑定和未确认时禁止解锁已自动验证。真实同账号完整回执待证，设备范围另见 #43。 |
| [#52](https://github.com/harrylarry/multi-agent-account-manager/issues/52) | 归档，未标记完成 | 长期任务按用户决定结束。保留已合入诊断、验收引擎、测试和 CI，M1–M5 未完成和未验证内容以功能矩阵为历史记录。 |
| [#54](https://github.com/harrylarry/multi-agent-account-manager/issues/54) | 已完成本 Issue 范围 | 独立预览实测完成 Cookie 预览成功、外域拒绝、重启持久化及私有 ZIP 交接；解析核对 SHA、最后成功和首次拒绝阶段。原侧载签名未单独核验，正式同容器证据另见 #41。 |

[#64](https://github.com/harrylarry/multi-agent-account-manager/pull/64) 的定向建议已有独立 Linux 证据，原生作业取消。此项属于本周期验收辅助工具，按用户收尾范围归档关闭。保留 PR、分支、提交和既有 CI 证据。

历史证据冻结点为 `92cad6d2862fbde56c4eafd36104f35a28c94586` 的[功能矩阵](https://github.com/harrylarry/multi-agent-account-manager/blob/92cad6d2862fbde56c4eafd36104f35a28c94586/docs/development/feature-matrix.md)、[开发进度](https://github.com/harrylarry/multi-agent-account-manager/blob/92cad6d2862fbde56c4eafd36104f35a28c94586/docs/development/current-progress.md)及[历史档案](index.md)。仓库中已经存在的诊断、测试和 CI 保持可用。
