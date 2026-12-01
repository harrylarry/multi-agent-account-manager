# 叠号全仓库审计报告

2026-12-01（北京时间）。主线审计基点是 6fef305。逐条 GitHub 元数据、远端分支、PR、Issue、标签、Actions 和产物见[取证清单](archive/github-inventory.md)。功能位置、提交和失败路径见[迁移矩阵](feature-matrix.md)。

## 开发路线与保留成果

- PR #15 合入 9f45a8e，提供原生客户端依赖、分槽 Cookie 桥、认证和 Noise 测试。PR #16 在 d0a19ec 真正合并 909e5d7。实际范围包括订阅、原生审批、额度、Muse/Hark 隔离发送和只读对账、账号代理和共享代理池、指纹、缓存、备份、局域网与 iPhone 导航。0.1.26 是主线 CI 包，无对应正式 Release。旧 room 工作用于历史追溯，其移除已经进入这条 Tauri 历史。 [PR #15](https://github.com/harrylarry/multi-agent-account-manager/pull/15) · [PR #16](https://github.com/harrylarry/multi-agent-account-manager/pull/16) · [Tauri 主线 IPA CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46003223632)
- PR #19 squash 为 1155ef3，保留独立 T1 宿主与隔离骨架。源分支的三个提交因 squash 在 Git 拓扑仍独有，结合合入元数据及目标源核对。T2–T10 的九个叠加草稿关闭未合入。最终 main 与 T10 的共同点为 1155ef3，24 个非等价独有提交留在原型；早期同容器头 1e2e7fb 与 T10 的共同点是 0bd4341，当时记录 25 个。变动来自最终 main 承接的 T1 历史。 [PR #19](https://github.com/harrylarry/multi-agent-account-manager/pull/19) · [T10](https://github.com/harrylarry/multi-agent-account-manager/pull/37)
- PR #39 从日常 Tauri 基线演进，接入原 Swift WebKit/导航并以 Swift 重建业务路径。它吸收 #40 的文档与 0ee2580 刷新链，PR 头 ff1f44c 与正式 6fef305 的树相同。正式代码保有账号隔离、旧账号格式、Noise/认证、基础订阅与前台补查、发送台账与只读对账、分槽凭据、Cookie、基础 Muse 审批、Hark REST/SSE/poll、文件与 LAN 加密备份及本地指纹评分。详见矩阵中的各自门禁。 [PR #39](https://github.com/harrylarry/multi-agent-account-manager/pull/39) · [PR #40](https://github.com/harrylarry/multi-agent-account-manager/pull/40)
- #13/#14 和 T2–T10 对应 Issue 的 not_planned 表示历史任务收口。#38 的 completed 表示交付已完成，#41–#43 承接测试。三个 Issue 在审计基点均开放且无分项设备回执。 [#38](https://github.com/harrylarry/multi-agent-account-manager/issues/38) · [#41](https://github.com/harrylarry/multi-agent-account-manager/issues/41) · [#42](https://github.com/harrylarry/multi-agent-account-manager/issues/42) · [#43](https://github.com/harrylarry/multi-agent-account-manager/issues/43)

## 发布独立复核

| 核对项 | 现场证据 |
| --- | --- |
| Release 与来源 | Git 标签、Release API target 和最终构建均为 6fef3051b40df5934ef0653b440b4caa370f5a0e，Release 标为 Latest。 |
| IPA 与清单 | 下载并核对 1,738,845 字节，SHA-256 为 7dc22802d037261f9be6039e0c5eb6910b355f24cbdda8160cdf7deb8e5115e6，等于 Release API 资产摘要、随附 SHA 文件及 latest.json。Latest 下载端点的清单与固定标签逐字节一致。 |
| 实际 IPA | plist 读取 com.ldjx.accountmanager、0.2.1、构建 2、iOS 26.0。Mach-O 为 arm64 / iOS，LC_BUILD_VERSION 最低 26.0，无 LC_CODE_SIGNATURE；归档无 _CodeSignature 或 embedded.mobileprovision。 |
| PR 回归 | 46295758427 在 ff1f44c 的 native-manager、original-manager-regression、original-tauri-ipa 与 original-rust 均成功。Release 记录对应 33、10、Tauri 构建和 95 项。 |
| 最终构建 | 46298000508 在 6fef305 的 native-manager 成功。三个 PR 对照作业按事件条件跳过。 |
| 设备 | 旧回执「已经可以正常刷新」的指引预期指向 0ee2580，实际 SHA 及刷新分项缺失。发布版仍逐项等待 #41–#43。 |

[正式 Release](https://github.com/harrylarry/multi-agent-account-manager/releases/tag/ios-v0.2.1) · [PR 完整回归](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46295758427) · [正式构建](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46298000508)

## 已定位的缺失、独有提交及技术债务

| 发现 | 证据与处置 |
| --- | --- |
| 旧房间迁移清理缺失 | Swift ManagerSendLedger 解码旧 ROOM_MESSAGE 并保留，Swift App 无 Rust retired_data 启动清理。定点清理房间条目和仅属旧房间的资料，并保留普通未决发送与用户备份。 |
| 审批风险控制不完整 | 正式路径有账户、路由、待决状态、到期和选项校验及持久去重。T6 的 0a45435 独有硬拒绝、任务和工具匹配、预算、待决数据与 HMAC 审计。移植约束和回归时应保留人工审批裁决。 |
| 实时指纹流回退为历史轮询 | 原 Rust 指纹有实时订阅、解析与历史补采。正式 MuseAccountReader.fingerprintReply 仅轮询历史；历史完成样本曾在 Tauri 真机可用，实时流在既有回执仍未验证。当前 Muse 样本沿用同一隔离会话，独立 T9 要求每条样本独立。Swift 历史解析未检查分页 has_more 或同一轮次的第二个未完成助手结果。Rust collect.rs 明确拒绝截断历史、未完成回复和不唯一结果。#46 定点迁回采集、隔离和历史拒绝条件。 |
| 代理自动刷新和账号设置退化 | Swift 代理池实现六小时判断，但调用点只有手动刷新；旧 Tauri 管理页有周期触发。账号表单仅提供 IANA 输入，缺已确认的设备／城市预设交互。 |
| Hark 指纹验证入口受限 | 生成 HARK_VERIFIED_PROBE 需 Spike，正式 IPA 无入口；只有已有合法证明才可进指纹。按 #43 验已绑定的真实样本并保留门禁。 |
| 需核对的安全差异 | Rust 明确在 SOCKS5 握手传目标域名，并有 no-retry HTTP 客户端。Swift 委托 Apple 网络栈，需用可控出口和故障注入证明 HTTPS/WSS/REST 不直连、DNS 不泄漏且单写。Swift 与 Rust 文件同步后的目录同步均为尽力；故障后必须 fail-closed。旧发送回执没有证明 Muse 服务端键可查。 |
| 备份和账号安全未完成设备验收 | Swift 已有格式、坏包拒绝、事务暂存及清理。T8 的 2aec822 提供独立恢复码、快照留存和事务回归对照。T2 73c0be3、T7 fff605b 提供双域 Cookie、WebKit 回调超时及失败回滚样本；按账号复用测试和可证实规则。 |
| 重复路径 | 正式 Swift 与 swift-host/core Rust、Tauri 及 T1 分别存在。正式 project.yml 未纳入 Rust 桥；旧代码继续用于对照，验证时以运行目标区分。部分对照用例名包含 OriginalManager，不能替代正式 UI 结果。 |
| 有价值的独立分支 | feat/ios-native-conversation-preview 的 6fcac7c、e6890b0 提供按会话归属的只读预览、原网页跳转、未知分段提示与回归。HEAD c4643c2 移除临时 CI 触发。使用原分支续作，最后一轮 native-manager 作业等待约 15 分钟后取消，无 runner 和执行步骤记录。优先证实有可用 macOS runner，再重跑。 [最后一次启用触发的 CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46449147517) |
| 其他有价值的历史提交 | T4 b9a3b54（额度层次和回退），T5 b502aae（订阅断流与回填），T9 213e6ba（手动采样与账号历史），T10 7bb00d9（Noise Rust/Swift 互通用例）。先比较正式路径已有测试，用新增差分回归来移植缺口。 |

## 编号与档案

历史 Spike 原文中的 #1…#19 是局部编号。新文档使用 DH- 功能 ID；需要引用旧清单时使用带前缀的 SP-01…SP-19。GitHub 任务写 Issue # 或 PR #。旧任务和历史结果保留在[历史开发与验收档案](archive/index.md)。

产品裁决记录在[当前规格](product-spec.md)。设备执行入口为[正式验收指南](../acceptance/swift-iphone-current.md)。本轮后续工作顺序见[当前进度](current-progress.md)。
