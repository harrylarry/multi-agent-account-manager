# GitHub 与 Git 取证清单

2026-12-01（北京时间）。基准 [6fef305](https://github.com/harrylarry/multi-agent-account-manager/commit/6fef3051b40df5934ef0653b440b4caa370f5a0e)。分支/标签以 Git HTTPS 与 GitHub REST 交叉校验，PR 合入以 merged_at 和主线提交为准。

## 分支与独有补丁

左/右分别为 main 和分支按拓扑计数。右独有补丁排除可匹配的非合并补丁。跨语言同功能以[迁移矩阵](../feature-matrix.md)逐项对照。

| 远端分支 | HEAD | merge-base | 左/右 | 右独有补丁 | 处置 |
| --- | --- | --- | --- | --- | --- |
| docs/iphone-project-status | [4eb40c9](https://github.com/harrylarry/multi-agent-account-manager/commit/4eb40c90cce007bf845273bd34eb87b62c0004dd) | [1155ef3](https://github.com/harrylarry/multi-agent-account-manager/commit/1155ef3f8706986cdd7e1b5c46af6a43e219fdbb) | 54 / 1 | 0 | #40 squash |
| feat/ios-native-conversation-preview | [c4643c2](https://github.com/harrylarry/multi-agent-account-manager/commit/c4643c2c96ed926084f7eec0ed5cc9dd50057ca1) | [6fef305](https://github.com/harrylarry/multi-agent-account-manager/commit/6fef3051b40df5934ef0653b440b4caa370f5a0e) | 0 / 6 | 6 | 现有未合入候选，保留原分支，CI 失败待诊断 |
| feat/swift-t1-foundation | [f05129d](https://github.com/harrylarry/multi-agent-account-manager/commit/f05129d10f1baff6db73960c1c7ec2216d88ccc3) | [0bd4341](https://github.com/harrylarry/multi-agent-account-manager/commit/0bd4341537516826ee957cf50bf69710e03572bc) | 55 / 3 | 3 | #19 squash |
| feat/swift-t10-noise | [0b0de36](https://github.com/harrylarry/multi-agent-account-manager/commit/0b0de36bc562c93bb22a9576e5aef7ead9a6ac89) | [1155ef3](https://github.com/harrylarry/multi-agent-account-manager/commit/1155ef3f8706986cdd7e1b5c46af6a43e219fdbb) | 54 / 24 | 24 | 独立 Swift 原型，参见对应 PR |
| feat/swift-t2-isolation | [73c0be3](https://github.com/harrylarry/multi-agent-account-manager/commit/73c0be314c8c571671d64d06cb24fb2e17565d2d) | [1155ef3](https://github.com/harrylarry/multi-agent-account-manager/commit/1155ef3f8706986cdd7e1b5c46af6a43e219fdbb) | 54 / 5 | 5 | 独立 Swift 原型，参见对应 PR |
| feat/swift-t3-dashboard | [113d87d](https://github.com/harrylarry/multi-agent-account-manager/commit/113d87d5c27082d9b825fb0615a242bd67c5d7ad) | [1155ef3](https://github.com/harrylarry/multi-agent-account-manager/commit/1155ef3f8706986cdd7e1b5c46af6a43e219fdbb) | 54 / 10 | 10 | 独立 Swift 原型，参见对应 PR |
| feat/swift-t4-quota | [d0e98ae](https://github.com/harrylarry/multi-agent-account-manager/commit/d0e98aea8afc13d2be4a21673dd12c711804e1f6) | [1155ef3](https://github.com/harrylarry/multi-agent-account-manager/commit/1155ef3f8706986cdd7e1b5c46af6a43e219fdbb) | 54 / 12 | 12 | 独立 Swift 原型，参见对应 PR |
| feat/swift-t5-subscriptions | [b502aae](https://github.com/harrylarry/multi-agent-account-manager/commit/b502aaee234cbfc0ab9fc3d619223e03b3a79513) | [1155ef3](https://github.com/harrylarry/multi-agent-account-manager/commit/1155ef3f8706986cdd7e1b5c46af6a43e219fdbb) | 54 / 13 | 13 | 独立 Swift 原型，参见对应 PR |
| feat/swift-t6-approvals | [5e3523e](https://github.com/harrylarry/multi-agent-account-manager/commit/5e3523e408b57df9f3695ab1f18ce74b06487dbd) | [1155ef3](https://github.com/harrylarry/multi-agent-account-manager/commit/1155ef3f8706986cdd7e1b5c46af6a43e219fdbb) | 54 / 15 | 15 | 独立 Swift 原型，参见对应 PR |
| feat/swift-t7-send | [fff605b](https://github.com/harrylarry/multi-agent-account-manager/commit/fff605b32405382f4b608d77e9bae3d90122e497) | [1155ef3](https://github.com/harrylarry/multi-agent-account-manager/commit/1155ef3f8706986cdd7e1b5c46af6a43e219fdbb) | 54 / 18 | 18 | 独立 Swift 原型，参见对应 PR |
| feat/swift-t8-backups | [2aec822](https://github.com/harrylarry/multi-agent-account-manager/commit/2aec82272f7e9f8e8de0382225425880ce701446) | [1155ef3](https://github.com/harrylarry/multi-agent-account-manager/commit/1155ef3f8706986cdd7e1b5c46af6a43e219fdbb) | 54 / 19 | 19 | 独立 Swift 原型，参见对应 PR |
| feat/swift-t9-fingerprint | [dba7e1f](https://github.com/harrylarry/multi-agent-account-manager/commit/dba7e1f8dca4fbc56f92055b2e4af485c405534b) | [1155ef3](https://github.com/harrylarry/multi-agent-account-manager/commit/1155ef3f8706986cdd7e1b5c46af6a43e219fdbb) | 54 / 22 | 22 | 独立 Swift 原型，参见对应 PR |
| feat/swift-tauri-host-migration | [ff1f44c](https://github.com/harrylarry/multi-agent-account-manager/commit/ff1f44c99722e0dbe6f97690e2d71533274b675e) | [ff1f44c](https://github.com/harrylarry/multi-agent-account-manager/commit/ff1f44c99722e0dbe6f97690e2d71533274b675e) | 1 / 0 | 0 | #39 真合并 |
| fix/swift-host-account-refresh | [0ee2580](https://github.com/harrylarry/multi-agent-account-manager/commit/0ee258086ebb9c756ce65e81047e43f9bca752fb) | [0ee2580](https://github.com/harrylarry/multi-agent-account-manager/commit/0ee258086ebb9c756ce65e81047e43f9bca752fb) | 5 / 0 | 0 | 通过 fc80c94 纳入 #39 |
| main | [6fef305](https://github.com/harrylarry/multi-agent-account-manager/commit/6fef3051b40df5934ef0653b440b4caa370f5a0e) | [6fef305](https://github.com/harrylarry/multi-agent-account-manager/commit/6fef3051b40df5934ef0653b440b4caa370f5a0e) | 0 / 0 | 0 | 正式 Swift 基准 |
| spike/native-methods | [909e5d7](https://github.com/harrylarry/multi-agent-account-manager/commit/909e5d71922560ac456de958381294c9f00a5a90) | [909e5d7](https://github.com/harrylarry/multi-agent-account-manager/commit/909e5d71922560ac456de958381294c9f00a5a90) | 60 / 0 | 0 | #16 真合并 |
| wb-push-test-20261124 | [bb0ef2d](https://github.com/harrylarry/multi-agent-account-manager/commit/bb0ef2d9afa65f078ab17e855a6df51180295280) | [d5cd5aa](https://github.com/harrylarry/multi-agent-account-manager/commit/d5cd5aa6a95cc4e0d4302f82f02ae2255b8dc94e) | 241 / 1 | 1 | 权限测试，保留，无产品移植 |

默认分支可达 381 个提交。加入已删除来源分支的八个 PR 头后，本地全部引用可达 489 个去重提交。upstream/main、upstream/v0.1.10、upstream-review/main 为历史本地快照，均指向 [0416f41](https://github.com/harrylarry/multi-agent-account-manager/commit/0416f41084ab5cc5261a9dbbf7d22b9ab10751a6)。其余本地 v0.1 系列标签也不属于 origin。逐个提交、父提交和标题见 [Git 提交索引](git-commits.tsv)，按审计基点的分支、标签、各 PR 头及上游对照快照去重。

本清单保留整改前快照。本轮新增 Issue 和草稿 PR 见[当前进度](../current-progress.md)。

## 全部 PR

| PR | 状态 | 原 HEAD | merge-base | 左/右 | 右独有补丁 | 合入提交 | 处置 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| [#1](https://github.com/harrylarry/multi-agent-account-manager/pull/1) | 已合入 | [3db50fd](https://github.com/harrylarry/multi-agent-account-manager/commit/3db50fda560c2d5f0a813d5fda13de92a1c6ee73) | [8d3d9b5](https://github.com/harrylarry/multi-agent-account-manager/commit/8d3d9b5383afc6b885b481af9a375c67abc1da4b) | 368 / 24 | 0 | [0fc607f](https://github.com/harrylarry/multi-agent-account-manager/commit/0fc607f7397b03f2240f4578a1b8de9587eb1df2) | iOS 移植起点 |
| [#2](https://github.com/harrylarry/multi-agent-account-manager/pull/2) | 关闭未合入（草稿） | [68c89f4](https://github.com/harrylarry/multi-agent-account-manager/commit/68c89f4ecc11fcbd13a8a0d2af72b197ae19a6c0) | [40b0c62](https://github.com/harrylarry/multi-agent-account-manager/commit/40b0c62663859f9fb192b85a495aa274b39666f4) | 259 / 1 | 1 | — | 权限测试 |
| [#3](https://github.com/harrylarry/multi-agent-account-manager/pull/3) | 关闭未合入 | [7ef35ac](https://github.com/harrylarry/multi-agent-account-manager/commit/7ef35ac7d77116e4185fc35ce469a944817fec65) | [40b0c62](https://github.com/harrylarry/multi-agent-account-manager/commit/40b0c62663859f9fb192b85a495aa274b39666f4) | 259 / 1 | 1 | — | 权限测试 |
| [#5](https://github.com/harrylarry/multi-agent-account-manager/pull/5) | 已合入 | [908cb8d](https://github.com/harrylarry/multi-agent-account-manager/commit/908cb8dbb2033e45291c23ecf3bb3702ee163794) | [40b0c62](https://github.com/harrylarry/multi-agent-account-manager/commit/40b0c62663859f9fb192b85a495aa274b39666f4) | 259 / 1 | 0 | [ae6432d](https://github.com/harrylarry/multi-agent-account-manager/commit/ae6432dacc12627f25ea7a2fab8a2f3dcf851fda) | iOS 文档 |
| [#7](https://github.com/harrylarry/multi-agent-account-manager/pull/7) | 已合入 | [a9f699a](https://github.com/harrylarry/multi-agent-account-manager/commit/a9f699a0b881e010c5746ee3f18e7683183bb199) | [ae6432d](https://github.com/harrylarry/multi-agent-account-manager/commit/ae6432dacc12627f25ea7a2fab8a2f3dcf851fda) | 258 / 5 | 5 | [a131907](https://github.com/harrylarry/multi-agent-account-manager/commit/a131907c8b7e1ff6cffe06376349e26b077e44d4) | 旧版顶栏 |
| [#9](https://github.com/harrylarry/multi-agent-account-manager/pull/9) | 已合入 | [141586f](https://github.com/harrylarry/multi-agent-account-manager/commit/141586fd50c5ca794b002ddd525bb82599198fda) | [2cde8be](https://github.com/harrylarry/multi-agent-account-manager/commit/2cde8be036e1ab37e9debe9834b8fc8a51cb37c1) | 252 / 15 | 15 | [290a7ff](https://github.com/harrylarry/multi-agent-account-manager/commit/290a7ff1bc557f5fda175290104a5648b9b00ddf) | 旧版 UI/性能 |
| [#11](https://github.com/harrylarry/multi-agent-account-manager/pull/11) | 已合入 | [fc43a0a](https://github.com/harrylarry/multi-agent-account-manager/commit/fc43a0a4e91aec5ac357bb237508c7096fb440b2) | [a98a4e3](https://github.com/harrylarry/multi-agent-account-manager/commit/a98a4e3349ec40c97c40ec7795d6506513de5006) | 250 / 2 | 2 | [d9fc9a9](https://github.com/harrylarry/multi-agent-account-manager/commit/d9fc9a9d23846b0beaefc31b71b41429f4294d7b) | 旧版文档 |
| [#15](https://github.com/harrylarry/multi-agent-account-manager/pull/15) | 已合入 | [8fe0d78](https://github.com/harrylarry/multi-agent-account-manager/commit/8fe0d78abf58fa9f90b3d796c7cafb09fdb063e5) | [feb023e](https://github.com/harrylarry/multi-agent-account-manager/commit/feb023e8d9163675096ed2c783cfedfe24662874) | 246 / 18 | 18 | [9f45a8e](https://github.com/harrylarry/multi-agent-account-manager/commit/9f45a8e16905a46d88225133a9b3998e6fe56150) | Issue #12，原生骨架 squash |
| [#16](https://github.com/harrylarry/multi-agent-account-manager/pull/16) | 已合入 | [909e5d7](https://github.com/harrylarry/multi-agent-account-manager/commit/909e5d71922560ac456de958381294c9f00a5a90) | [909e5d7](https://github.com/harrylarry/multi-agent-account-manager/commit/909e5d71922560ac456de958381294c9f00a5a90) | 60 / 0 | 0 | [d0a19ec](https://github.com/harrylarry/multi-agent-account-manager/commit/d0a19ecc1a2fc7b4acbc986654b876fd29e83552) | Issue #13/#14，实际合入范围大于标题 |
| [#19](https://github.com/harrylarry/multi-agent-account-manager/pull/19) | 已合入 | [f05129d](https://github.com/harrylarry/multi-agent-account-manager/commit/f05129d10f1baff6db73960c1c7ec2216d88ccc3) | [0bd4341](https://github.com/harrylarry/multi-agent-account-manager/commit/0bd4341537516826ee957cf50bf69710e03572bc) | 55 / 3 | 3 | [1155ef3](https://github.com/harrylarry/multi-agent-account-manager/commit/1155ef3f8706986cdd7e1b5c46af6a43e219fdbb) | Issue #18，T1 骨架 squash |
| [#21](https://github.com/harrylarry/multi-agent-account-manager/pull/21) | 关闭未合入（草稿） | [73c0be3](https://github.com/harrylarry/multi-agent-account-manager/commit/73c0be314c8c571671d64d06cb24fb2e17565d2d) | [1155ef3](https://github.com/harrylarry/multi-agent-account-manager/commit/1155ef3f8706986cdd7e1b5c46af6a43e219fdbb) | 54 / 5 | 5 | — | Issue #20，独立 T2 历史原型，定点参考 |
| [#23](https://github.com/harrylarry/multi-agent-account-manager/pull/23) | 关闭未合入（草稿） | [113d87d](https://github.com/harrylarry/multi-agent-account-manager/commit/113d87d5c27082d9b825fb0615a242bd67c5d7ad) | [1155ef3](https://github.com/harrylarry/multi-agent-account-manager/commit/1155ef3f8706986cdd7e1b5c46af6a43e219fdbb) | 54 / 10 | 10 | — | Issue #22，独立 T3 历史原型，定点参考 |
| [#25](https://github.com/harrylarry/multi-agent-account-manager/pull/25) | 关闭未合入（草稿） | [d0e98ae](https://github.com/harrylarry/multi-agent-account-manager/commit/d0e98aea8afc13d2be4a21673dd12c711804e1f6) | [1155ef3](https://github.com/harrylarry/multi-agent-account-manager/commit/1155ef3f8706986cdd7e1b5c46af6a43e219fdbb) | 54 / 12 | 12 | — | Issue #24，独立 T4 历史原型，定点参考 |
| [#27](https://github.com/harrylarry/multi-agent-account-manager/pull/27) | 关闭未合入（草稿） | [b502aae](https://github.com/harrylarry/multi-agent-account-manager/commit/b502aaee234cbfc0ab9fc3d619223e03b3a79513) | [1155ef3](https://github.com/harrylarry/multi-agent-account-manager/commit/1155ef3f8706986cdd7e1b5c46af6a43e219fdbb) | 54 / 13 | 13 | — | Issue #26，独立 T5 历史原型，定点参考 |
| [#29](https://github.com/harrylarry/multi-agent-account-manager/pull/29) | 关闭未合入（草稿） | [5e3523e](https://github.com/harrylarry/multi-agent-account-manager/commit/5e3523e408b57df9f3695ab1f18ce74b06487dbd) | [1155ef3](https://github.com/harrylarry/multi-agent-account-manager/commit/1155ef3f8706986cdd7e1b5c46af6a43e219fdbb) | 54 / 15 | 15 | — | Issue #28，独立 T6 历史原型，定点参考 |
| [#31](https://github.com/harrylarry/multi-agent-account-manager/pull/31) | 关闭未合入（草稿） | [fff605b](https://github.com/harrylarry/multi-agent-account-manager/commit/fff605b32405382f4b608d77e9bae3d90122e497) | [1155ef3](https://github.com/harrylarry/multi-agent-account-manager/commit/1155ef3f8706986cdd7e1b5c46af6a43e219fdbb) | 54 / 18 | 18 | — | Issue #30，独立 T7 历史原型，定点参考 |
| [#33](https://github.com/harrylarry/multi-agent-account-manager/pull/33) | 关闭未合入（草稿） | [2aec822](https://github.com/harrylarry/multi-agent-account-manager/commit/2aec82272f7e9f8e8de0382225425880ce701446) | [1155ef3](https://github.com/harrylarry/multi-agent-account-manager/commit/1155ef3f8706986cdd7e1b5c46af6a43e219fdbb) | 54 / 19 | 19 | — | Issue #32，独立 T8 历史原型，定点参考 |
| [#35](https://github.com/harrylarry/multi-agent-account-manager/pull/35) | 关闭未合入（草稿） | [dba7e1f](https://github.com/harrylarry/multi-agent-account-manager/commit/dba7e1f8dca4fbc56f92055b2e4af485c405534b) | [1155ef3](https://github.com/harrylarry/multi-agent-account-manager/commit/1155ef3f8706986cdd7e1b5c46af6a43e219fdbb) | 54 / 22 | 22 | — | Issue #34，独立 T9 历史原型，定点参考 |
| [#37](https://github.com/harrylarry/multi-agent-account-manager/pull/37) | 关闭未合入（草稿） | [0b0de36](https://github.com/harrylarry/multi-agent-account-manager/commit/0b0de36bc562c93bb22a9576e5aef7ead9a6ac89) | [1155ef3](https://github.com/harrylarry/multi-agent-account-manager/commit/1155ef3f8706986cdd7e1b5c46af6a43e219fdbb) | 54 / 24 | 24 | — | Issue #36，独立 T10 历史原型，定点参考 |
| [#39](https://github.com/harrylarry/multi-agent-account-manager/pull/39) | 已合入 | [ff1f44c](https://github.com/harrylarry/multi-agent-account-manager/commit/ff1f44c99722e0dbe6f97690e2d71533274b675e) | [ff1f44c](https://github.com/harrylarry/multi-agent-account-manager/commit/ff1f44c99722e0dbe6f97690e2d71533274b675e) | 1 / 0 | 0 | [6fef305](https://github.com/harrylarry/multi-agent-account-manager/commit/6fef3051b40df5934ef0653b440b4caa370f5a0e) | Issue #38，正式同容器 Swift |
| [#40](https://github.com/harrylarry/multi-agent-account-manager/pull/40) | 已合入 | [4eb40c9](https://github.com/harrylarry/multi-agent-account-manager/commit/4eb40c90cce007bf845273bd34eb87b62c0004dd) | [1155ef3](https://github.com/harrylarry/multi-agent-account-manager/commit/1155ef3f8706986cdd7e1b5c46af6a43e219fdbb) | 54 / 1 | 0 | [c3361aa](https://github.com/harrylarry/multi-agent-account-manager/commit/c3361aaac6e6850b837f227cf9de4e315c956a91) | 文档 squash，部分状态因随后发布过时 |

## 全部 Issue

| Issue | 状态 | 主题 |
| --- | --- | --- |
| [#4](https://github.com/harrylarry/multi-agent-account-manager/issues/4) | completed | [任务] 测试：README 增加 iOS 移植说明 |
| [#6](https://github.com/harrylarry/multi-agent-account-manager/issues/6) | completed | [任务] 0.1.20：修复会话页顶部栏布局（退回按钮偏右、红点位置） |
| [#8](https://github.com/harrylarry/multi-agent-account-manager/issues/8) | completed | [任务] 0.1.21：UI 与性能优化（不做功能增加） |
| [#10](https://github.com/harrylarry/multi-agent-account-manager/issues/10) | completed | [任务] 文档精修：README + CHANGELOG（纯文档，不升版本） |
| [#12](https://github.com/harrylarry/multi-agent-account-manager/issues/12) | completed | [Spike 0.1.22] 原生客户端骨架 + 握手 + 认证（#1–#4）+ 独立 Spike App |
| [#13](https://github.com/harrylarry/multi-agent-account-manager/issues/13) | not_planned | [Spike 0.1.22] 订阅 + 审批轮询 + 额度 + 发送（#5–#7、#15） |
| [#14](https://github.com/harrylarry/multi-agent-account-manager/issues/14) | not_planned | [Spike 0.1.22] 行为验证 + Hark + 指纹（#8–#11、#17–#18） |
| [#17](https://github.com/harrylarry/multi-agent-account-manager/issues/17) | completed | [任务] Swift 重构 T0：Muse 前置 Spike（S1–S6） |
| [#18](https://github.com/harrylarry/multi-agent-account-manager/issues/18) | completed | [任务] Swift 重构 T1：iOS 骨架、账号 DataStore 与隔离 A 组 |
| [#20](https://github.com/harrylarry/multi-agent-account-manager/issues/20) | not_planned | [任务] Swift T2：账号隔离、代理与双域 Cookie |
| [#22](https://github.com/harrylarry/multi-agent-account-manager/issues/22) | not_planned | Swift T3 总览、账号列表和 Compose |
| [#24](https://github.com/harrylarry/multi-agent-account-manager/issues/24) | not_planned | Swift T4 三层额度同步 |
| [#26](https://github.com/harrylarry/multi-agent-account-manager/issues/26) | not_planned | Swift T5 订阅、回填、未读和红点 |
| [#28](https://github.com/harrylarry/multi-agent-account-manager/issues/28) | not_planned | Swift T6 审批队列、权限约束与审计 |
| [#30](https://github.com/harrylarry/multi-agent-account-manager/issues/30) | not_planned | Swift T7 新对话发送与对账 |
| [#32](https://github.com/harrylarry/multi-agent-account-manager/issues/32) | not_planned | Swift T8 加密备份与恢复 |
| [#34](https://github.com/harrylarry/multi-agent-account-manager/issues/34) | not_planned | Swift T9 账号模型指纹 |
| [#36](https://github.com/harrylarry/multi-agent-account-manager/issues/36) | not_planned | Swift T10 CryptoKit Noise XX 与统一真机验收 |
| [#38](https://github.com/harrylarry/multi-agent-account-manager/issues/38) | completed | 以原 Tauri 日常版为基准迁移 Swift 宿主 |
| [#41](https://github.com/harrylarry/multi-agent-account-manager/issues/41) | open | [Swift iOS 真机] 同签名覆盖、账号与本地数据续用 |
| [#42](https://github.com/harrylarry/multi-agent-account-manager/issues/42) | open | [Swift iOS 真机] 刷新、额度、未读与回前台补查 |
| [#43](https://github.com/harrylarry/multi-agent-account-manager/issues/43) | open | [Swift iOS 真机] 隔离发送、Muse 审批通知与模型指纹 |

## 全部远端标签和正式发布

| 标签 | 提交 | Release | 正式附件 |
| --- | --- | --- | --- |
| ios-v0.2.1 | [6fef305](https://github.com/harrylarry/multi-agent-account-manager/commit/6fef3051b40df5934ef0653b440b4caa370f5a0e) | [叠号 Swift iOS 0.2.1](https://github.com/harrylarry/multi-agent-account-manager/releases/tag/ios-v0.2.1) | diehao-swift-upgrade-unsigned.ipa、diehao-swift-upgrade-unsigned.ipa.sha256、latest.json |
| ios-v0.1.21 | [290a7ff](https://github.com/harrylarry/multi-agent-account-manager/commit/290a7ff1bc557f5fda175290104a5648b9b00ddf) | [ios-v0.1.21](https://github.com/harrylarry/multi-agent-account-manager/releases/tag/ios-v0.1.21) | account-manager-ios-unsigned.ipa、latest.json |
| ios-v0.1.16 | [9bd190e](https://github.com/harrylarry/multi-agent-account-manager/commit/9bd190e00b1ed1451732fbc44d5273e98e03b29f) | [ios-v0.1.16](https://github.com/harrylarry/multi-agent-account-manager/releases/tag/ios-v0.1.16) | account-manager-ios-unsigned.ipa、latest.json |
| ios-v0.1.13 | [1efc273](https://github.com/harrylarry/multi-agent-account-manager/commit/1efc273d8920ac8df8fd36599f8b025e5283c85f) | [iOS 0.1.13](https://github.com/harrylarry/multi-agent-account-manager/releases/tag/ios-v0.1.13) | account-manager-ios-unsigned.ipa、latest.json |
| ios-v0.1.5 | [2fb4afc](https://github.com/harrylarry/multi-agent-account-manager/commit/2fb4afcd4ab9f3630d922aa2c5c7e33bd90c0716) | [叠号 ios-v0.1.5](https://github.com/harrylarry/multi-agent-account-manager/releases/tag/ios-v0.1.5) | account-manager-ios-unsigned.ipa、latest.json |

## GitHub Actions 与产物

| 工作流 | 总数 | 结果分布 |
| --- | --- | --- |
| Build unsigned Tauri iOS IPA | 1 | success 1 |
| Build unsigned iOS IPA | 213 | cancelled 18、failure 44、success 151 |
| Original manager on Swift host | 37 | cancelled 13、failure 16、success 8 |
| Quick checks | 180 | cancelled 11、failure 17、success 152 |
| Swift iOS foundation | 27 | cancelled 4、failure 11、success 12 |
| Swift manager and original comparison | 16 | cancelled 5、failure 5、success 6 |

REST 分页取回 474 次运行和 295 条可列举产物，其中过期 0 条。已被服务清理的附件通过历史运行和验收档案定位。

逐条索引见 [Actions 运行](actions-runs.tsv) 和 [Actions 产物](actions-artifacts.tsv)。正式发布的证据以指定 SHA 的作业为准。
