# 当前开发进度

> 2026-12-04 周期已收尾。当前产品基线与用户实测反馈见[周期归档](archive/cycle-closeout.md)。下文为历史进度快照，后续迭代由用户逐项提出。

## 交付收口

- **Muse 停止范围已确认**。本版采用账号隔离 WebView 打开所选 Muse 官方会话，由用户停止生成。受控网页复验观察到回复截断且刷新后保留。Muse 原生服务端取消仍为 UNVERIFIED，留待后续开发；第三次受控测试仅在具备新的同一生成取证能力时执行。Hark 暂不加入未证实的停止能力。[产品决策与取证](https://github.com/harrylarry/multi-agent-account-manager/issues/52#issuecomment-7398583346) · [Swift 入口 #78](https://github.com/harrylarry/multi-agent-account-manager/pull/78)
- **已合入，待现实样本**。Muse #66 的手动审批保留危险请求拦截、回执核验、持久审计、按账号恢复待核对队列和使用服务端确认标识的预算。本版本延期按任务自动续批及自动提交硬拒绝。Hark #65 已通过回复归属、时区、重启证明、断线恢复及旧管理页未读回归。真实审批、Hark 恢复、实时完成和授权发送各自待验。[审批补验](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/47164916642/job/144462241513) · [Hark 证据](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/47179805826/job/144515592578)
- **仍需外部证据**。正式签名与原容器覆盖、真实发送及完整回复、实时指纹、真实订阅刷新、通知投递、备份实机恢复、代理 DNS 与故障阻断分别验收。代理 DNS 和 fail-closed 保持 `UNVERIFIED`。
- **下一次集中真机入口**。沿用已经交付的双代隔离迁移 IPA，先替换工件中旧版 Python 签名校验脚本。使用修正版在本机核对两代测试签名及与日用 App 的访问组隔离。预检通过后，用合成资料做备份读回、覆盖、冷启动和回退演练。日用 App 保留原安装。正式包的同容器测试需可恢复的正式身份测试容器及独立签名匹配；真实写入仅在明确授权的非主力账号、场景和次数内执行。回传一份批次报告和脱敏签名结果即可。[双代交接与回退](https://github.com/harrylarry/multi-agent-account-manager/blob/a94b837/docs/acceptance/isolated-migration-batch.md) · [签名脚本修正版](https://github.com/harrylarry/multi-agent-account-manager/blob/74f3a7b/scripts/compare-apple-app-identity.py) · [工件差异证据](https://github.com/harrylarry/multi-agent-account-manager/issues/41#issuecomment-7385341523)

正式产品集中候选 `e145422` 包含前台代理订阅、跨服务搜索、通知、Hark 回复归属与断线恢复、Muse 审批和隔离指纹、Cookie 属性保留及备份预览。固定提交的原生 Swift、UIKit、旧管理页、协议回放和正式标识未签名设备构建均通过。已下载验证 IPA 的源码 SHA、正式 Bundle ID、显示名、arm64、iOS 26.0 和哈希。此候选使用 `0.2.1` Build `2` 用于集成取证。正式签名、日用原容器覆盖、授权业务写入和发布各自保留独立门禁。新增的额度回退和审批终态校验保存在后续验证树 `9210e2e`。[集中验证](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/47088630512) · [已验证 IPA](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/47088630512/artifacts/15711579022) · [后续验证树](https://github.com/harrylarry/multi-agent-account-manager/commit/9210e2e)

主线候选来自 `d601a59`，已包含本批 11 个 PR。63 项核心和 8 项 UI 通过固定源码分批验证，已核对正式 Bundle ID 的未签名 IPA 与 SHA-256。签名和设备验收依实际回执更新。[主线候选](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/47227057103/artifacts/15786332646) · [合入证据](https://github.com/harrylarry/multi-agent-account-manager/issues/52#issuecomment-7386374982)

本批合入前的主线为 `191dfef`。#61 发送前持久记账、#63 备份范围与凭据读回、#58 前台到期刷新与失败保留代理池均已按授权合入。实际合入树已逐项核对。正式 Release 仍为 `ios-v0.2.1`。完整实现 10/30，完整合入 10/30，正式候选完整签名真机验收 0/30。此次合入推进代理订阅行，仍缺真实订阅样本的正式验证。[组合补验](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/47078076468) · [发送安全](https://github.com/harrylarry/multi-agent-account-manager/pull/61) · [备份安全](https://github.com/harrylarry/multi-agent-account-manager/pull/63) · [代理订阅](https://github.com/harrylarry/multi-agent-account-manager/pull/58)

#59 已合入 `191dfef`，已核验正式主线树和双亲。Muse 指纹每题使用新会话，按真实终态收集并区分实时与历史，实际授权样本仍待取得。同一 HEAD 的旧管理页十项分批全部通过。Hark 回复归属与断线恢复在 #65 统一评审；审批在 #66 统一评审，审批预算定向补验已通过。[#59](https://github.com/harrylarry/multi-agent-account-manager/pull/59) · [旧管理页最后一项](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/47146841980) · [#65](https://github.com/harrylarry/multi-agent-account-manager/pull/65) · [#66 预算补验](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/47146841539)

#62 的 `160829f` 已通过正式显示名「叠号」及 Bundle ID、源码 SHA、最低 iOS 和 arm64 校验，测试树与 GitHub 预期合并树一致。#71 的两个变更文件与 `e145422` 完全一致，原生和旧管理页双域回归均通过，独立 Apple 作业保留原取消记录。综合验证树 `dcbaa9d` 对 #72 通过冲突预览与代理 UUID 大小写归属隔离的 XCTest，对 #74 通过无新额度读数时保留旧值的 XCUITest。#76 补齐样本不足时的指纹结果展示，组合验证树 `0232303` 的旧管理页构建通过。真实恢复、签名、指纹及实际额度继续独立验收。[#62 精确构建](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/47150913542/job/144411800913) · [#71](https://github.com/harrylarry/multi-agent-account-manager/pull/71) · [备份和额度回归](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/47115769924/job/144286233263) · [#76](https://github.com/harrylarry/multi-agent-account-manager/pull/76)

12 月 3 日收口前的 `deaef2c` 已包含 #53 诊断、#55 M2、#51 启动迁移和发送台账、#57 分组与时区及 #56 审批回执。正式 iPhone 路线为同容器 Swift。已发布的 Swift 0.2.1 (2) 为 `6fef305`，arm64、iOS 26.0+。签名及日用容器覆盖仍待实际证据。[收口前主线](https://github.com/harrylarry/multi-agent-account-manager/commit/deaef2c) · [发布基线](https://github.com/harrylarry/multi-agent-account-manager/releases/tag/ios-v0.2.1) · [#52 接续证据](https://github.com/harrylarry/multi-agent-account-manager/issues/52#issuecomment-7361859409)

Cookie 恢复候选 `d766455` 的定向 XCTest 已验证临时 WebKit 存储发生写后读回失败时恢复原 Cookie 的路径。正式持久槽、Keychain 与覆盖迁移仍需独立验收。Muse 审批 #66 修复内外两层审批标识或决定矛盾时仍被记为确认的问题，拒绝永久授权与单次授权的矛盾回执，定向 Swift 回放已通过。[Cookie 回归](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/47080282465) · [审批回放](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/47083007136)

清单 v11 集中隔离预览 `4908d6e` 已核对 IPA 哈希、内嵌 SHA、arm64 和隔离 Bundle ID。运行基线 `d1e5307` 的 58 项核心与 3 项原生 UI 已通过，两提交之间只有打包变更。清单 v13 的 `f292e8c` 已通过正式标识 arm64 编译。额度 XCTest 的主线程隔离错误修复后，在 `7b0fa2a` 补跑最新发送、备份和报告回归。[隔离预览 IPA](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/47015312305/artifacts/15678211849) · [正式 Swift 复跑](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/47025262018)

验收补证已完成。#72 与 #74 在拟合并源码树 `30387c3b` 上通过代理池冲突、账号归属和额度陈旧状态回归。#65 的最终源码 `37b9322` 已通过设备时区优先级、回复归属、断线恢复及旧管理页未读刷新定向回归。上述 PR 继续等待独立合并授权，真实恢复、授权写入和正式签名真机仍须分别验收。[备份与额度](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/47175292208/job/144499360706) · [Hark](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/47179805826/job/144515592578)

## 当前入口

- 产品与架构由[有效规格](product-spec.md)和[技术架构](architecture.md)定义；具体代码、测试、旧依据和差异见[功能矩阵](feature-matrix.md)。
- [全仓审计](repository-audit.md)记录三路线关系、发布证据与迁移缺口。[历史开发与验收档案](archive/index.md)保留旧阶段原文和完整 GitHub 取证。
- 真机只使用[当前指南](../acceptance/swift-iphone-current.md)，按版本分别回填 [#41 覆盖与本机数据](https://github.com/harrylarry/multi-agent-account-manager/issues/41)、[#42 刷新、未读及 Hark 只读](https://github.com/harrylarry/multi-agent-account-manager/issues/42)、[#43 发送、审批及指纹](https://github.com/harrylarry/multi-agent-account-manager/issues/43)。

## 当前优先级

### #52 可执行队列

| 执行条件 | 工作与验证入口 |
| --- | --- |
| 可直接开发 | #43/#46 把完整回复、发送归属和取样来源沿正式发送服务串联。#45 按有效规格补风险门禁、持久审计及故障回退。#41 补凭据恢复、缓存保留和旧资料夹具。#42 补受控实时完成触发、传输关联与恢复诊断。通知与后台保留生命周期和去重测试。 |
| 可做自动化 | 继续跑正式标识下的备份事务、启动迁移、发送台账中断和不重放、账号 UI、审批回执、订阅刷新、协议回放与解析器。用两个隔离版本准备覆盖和回退演练。查看本分支 `swift-host.yml` 和 `isolated-migration-pair.yml`。 |
| 可做合并准备 | #66 已改向含 #56 的 `main`，继续独立评审硬拒绝和作用域。#58、#59、#63、#64、#65、#69、#70 保留各自门禁，门禁完成后集中呈报。 |
| 需要外部证据 | #41 日用同容器需原签名及恢复演练，隔离演练使用测试标识。#42 线上实时完成需受控事件。#43/#45/#46/#49 真实发送、审批及指纹需授权隔离账号和完整回执。代理 DNS 与故障阻断需独立观察，继续 `UNVERIFIED`。发布和其余功能 PR 分别受现有授权约束。 |

1. 在独立分支推进 [#52 真机自动化验收、结构化诊断与反馈闭环](https://github.com/harrylarry/multi-agent-account-manager/issues/52)。首个闭环将设备运行、功能 ID、提交与 IPA SHA、脱敏诊断和可重跑证据关联起来。
2. 用已有体系优先推进 Swift 正式集成和遗留缺口。#41–#49 全部保留，按对应候选和场景回填。新增产品范围继续等裁决。
3. [#44](https://github.com/harrylarry/multi-agent-account-manager/issues/44) 的修复已随 #51 合入。保留原容器签名、数据读回和覆盖回退的独立验收。

## #52 里程碑

| 里程碑 | 状态与验收门禁 |
| --- | --- |
| M1 结构化诊断 | #53 已合入。独立预览 `ea30190` 的两次 Cookie 预览、外域拒绝、重启持久与私有文件交接为 `DEVICE_VERIFIED`。扩展格式增加脱敏协议事件、原生阶段耗时和导出时账号聚合状态，Linux 解析器通过 19 项。新版 Swift 导出与真实签名分别待验。[验收与格式](../acceptance/diagnostics-m1.md) · [#54](https://github.com/harrylarry/multi-agent-account-manager/issues/54) |
| M2 验收引擎 | #55 已合入。独立预览 `4c23d28` 的本机取消、强退后状态保留、清理隔离和重测有真机证据。新版 Linux 回放补验写盘失败、清理期间取消与时钟回拨，真实远端副作用仍走各业务的授权和取证。[验收引擎契约](../acceptance/acceptance-engine.md) · [组合 Linux CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/47020483062) |
| M3 核心业务 | M3-A 独立预览构建 `e4f706b` 已有真机回执。本机 Muse 账号、原生额度、授权后的 VM、认证、Noise、Ping，以及依赖阻断与独立 Cookie 用例通过。运行中取消等未观察场景分别待验。[M3-A 验收](../acceptance/muse-basics-m3a.md) · [CI 与预览 IPA](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46676437136)。M3-B/C/D 保留代理和独立出口、同步、发送台账、ACK、回复与指纹。 |
| M4 全功能验收 | #57 分组与时区已合入。#63 增加代理凭据读回，通知、前台订阅、审批审计以及覆盖与恢复保留各自的独立门禁。已有双代隔离迁移包用于签名和数据演练。 |
| M5 CI 与维护 | 变更影响、稳定错误指纹和批次依赖已可解析，#64 补诊断工具变更的保守 CI 分类。真机 Runner 接口、正式故障归属和完整接续证据继续沿 #52 维护。 |

M3-B 首批代理与 M2 中断演练纳入同一批次。报告格式支持批次索引、独立 run ID、授权范围和一键导出。HTTP、HTTPS、SOCKS5、原生和非持久 WebKit 探测、授权后的 Muse 额度与网关已接入。实际设备结果、正式账号 WebView、网页额度回退、DNS 泄漏与故障出站、重启和代理切换留独立证据。候选功能提交 `3a54f5d` 的 Swift 模拟器作业退出 65，`cc92c76` 再现，未产出 IPA。`467fd82` 的设备编译也失败，独立作业确认为诊断包初始化在 manifest 赋值前捕获 self。`d7237eb` 修正后通过独立 arm64 编译，完整模拟器作业随后取消。`4c23d28` 已通过独立设备作业，构建了未签名的 arm64 IPA 并生成 SHA-256 文件。相同 SHA 的 Swift 模拟器 XCTest、XCUITest 与真实 Swift 生成的日常、单次、批次 ZIP 解析通过。独立预览真机已验证 M2 本机取消、强退恢复及哨兵未见重放、清理隔离和定向重测。三种代理在绑定阶段阻断，实际出口未验证。[脱敏真机回执](../acceptance/proxy-batch-m3b.md#独立预览真机回执2026-12-02)#53 原版管理页首次复跑失败，二次整套复跑取消，拆分为三组后全部通过。#51 临时集成树的旧版对照二次复跑通过。[M3-B 批次指南](../acceptance/proxy-batch-m3b.md) · [当前 Swift CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46710140233) · [独立预览 IPA](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46710140233/artifacts/15521666043) · [已定位的编译错误](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46707314589/job/142858289868) · [旧版管理页首次复跑](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46693276137) · [#53 旧版分组复跑](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46710233447)

M3-B 绑定修订候选 `79dbccf` 只列出已保存同协议绑定的账号，并显示账号当前绑定状态。Swift CI 通过正式保存路径和脱敏原因分类回归。旧报告锁定在 `proxyBinding/operationFailed`，历史具体根因仍未知。下一次使用同一批次复验三种代理的原生及 WebKit 出口。DNS 和网络 fail-closed 继续等待独立观测。[CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46723401015) · [独立预览 IPA](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46723401015/artifacts/15528621120)

`79dbccf` 真机复验导出 5 个运行和 75 条事件，SHA 核对通过。唯一代理场景 SOCKS5 绑定、原生 HTTPS 可达、Muse 额度与授权网关均通过。未输入预期出口，SOCKS5 原生及 WebKit 出口仍为 `UNVERIFIED`。HTTP、HTTPS 本轮未执行，DNS 与 fail-closed 继续缺独立观测。[脱敏回执](../acceptance/proxy-batch-m3b.md#绑定修订版真机回执2026-12-02)

`79dbccf` 后续三份独立代理批次通过 SHA 校验，合计 15 次运行、231 条事件。三种绑定通过。HTTP 与 SOCKS5 的原生及 WebKit 出口均匹配各自输入的预期值。HTTPS 两条出口均不匹配，根因未知。DNS 与 fail-closed 继续 `UNVERIFIED`。[三协议脱敏回执](../acceptance/proxy-batch-m3b.md#httphttpssocks5-分批复验)

`79dbccf` 的 HTTPS 单独复验中，绑定、原生 HTTPS 可达、原生及临时 WebKit 出口比对均通过。首次出口不匹配原因未知。授权网关在 VM 租约和令牌取得后，于 `noiseHandshake/requestTimedOut` 失败，未观测到 Ping。DNS 与 fail-closed 继续 `UNVERIFIED`。[HTTPS 单独复验](../acceptance/proxy-batch-m3b.md#https-单独复验)

M3-C 首批 Hark 只读验收接入会话列表、未读，以及 REST、SSE 响应与 poll 快照。HTTPS 网关增加单次定向复验和三段 Noise 取证。`79dbccf` 的超时留在历史回执，约 10.002 秒与原请求配置吻合，根因待真机复验。`8de6746` 在恢复分配的 Intel Runner 上通过 Swift 模拟器、三种 ZIP 解析和 arm64 IPA 构建。DNS 与 fail-closed 仍为 `UNVERIFIED`。[复验入口和范围](../acceptance/gateway-and-sync-m3c.md) · [精确候选 CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46764305951)

等待 Apple Runner 期间，M3-C 在后续提交 `d708f07` 修复 Muse 先到的历史结束帧吞掉后续实时完成的问题，补强 Hark 同一事件跨 SSE/poll 去重、帧归属冲突和 poll 消息快照取证。Linux 上直接编译两个生产状态跟踪器，合成 Swift 回归及诊断解析器均通过。线上失效与重连、设备端实时事件、Muse 历史补查仍待对应验收。[同步状态 CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46763356393)

`8de6746` 两份真机报告共 60 条事件、7 项 PASS。HTTPS Noise 三个握手阶段与 Ping 均通过。Hark 的会话列表、未读、REST 主会话、SSE HTTP 响应与 poll 快照通过。DNS 泄漏及故障后的 fail-closed 继续 `UNVERIFIED`。[真机回执](../acceptance/gateway-and-sync-m3c.md#独立预览真机回执)

M3-C 集中候选接入 Hark 实时完成、SSE/poll 去重与一次重开订阅，以及 Muse 一次租约内的正式历史、原生未读本机写回和订阅观察。缺失实时样本明确记 `UNVERIFIED`。DNS 和 fail-closed 继续等待独立观测。[实时同步验收步骤](../acceptance/gateway-and-sync-m3c.md#hark-与-muse-实时同步验收) · [候选 CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46777990904)

`5d8e85a` 的真机报告含 49 条事件。Hark 首轮 SSE、poll 与重开 SSE 后的快照通过，缺少实时完成及跨传输重叠样本。Muse 订阅、历史响应和未读回写读回通过，缺少订阅内的实时完成。两项实时同步用例整体 `UNVERIFIED/evidenceMissing`，DNS 与 fail-closed 仍为 `UNVERIFIED`。[实时同步真机回执](../acceptance/gateway-and-sync-m3c.md#实时同步真机回执)

`d4fab2d` 定向复验将 Hark 和 Muse 顺序放入同一份报告。Hark 要求实际完成与 SSE/poll 重叠、设备网络断开/恢复、原 SSE 网络中断和恢复快照。Muse 在同一租约内比对订阅完成与历史补查，区分历史响应、发现新完成和同一完成。等候真实事件样本，DNS 与 fail-closed 继续 `UNVERIFIED`。[定向复验步骤](../acceptance/gateway-and-sync-m3c.md#有实时完成的定向复验)

v7 真机回执已通过构建 SHA 和清单一致性检查。53 条事件证实账号前置、Hark 启动同步与 Muse 订阅、历史响应及本机未读读回。实时完成样本缺失，旧 Hark 断网窗口未启动。DNS 与 fail-closed 继续 `UNVERIFIED`。[#52 关联回执](https://github.com/harrylarry/multi-agent-account-manager/commit/bef2e250f46c348fe6a2b97e9184c5b535c73123)

清单 v8 的集中候选拆分 Hark 实时去重与实际断网恢复，两者各自取证。批次可同时纳入 M2 演练、既有代理探测、Hark/Muse 同步、M3-D 隔离发送台账与 Muse 对账匹配、M4 备份编解码正反例。同期在临时树 `2f64065` 集成 #51，执行 Swift 测试、隔离历史资料回归和未签名同 Bundle ID 构建。模拟器、合成测试及构建检查各存独立证据。真实发送、指纹、真实备份恢复、正式同容器升级及签名凭据仍需对应授权和安全条件。[集成 CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46856590272)

M5 的解析器输出稳定失败键及对应 Issue，要求清单版本时会核对导出、运行和全部事件。CI 按实际 Git 变更生成 `acceptance-impact.json`，给出本机夹具回归、需门禁的用例以及尚未映射的文件。工具可在仓库中运行 `python3 scripts/recommend-acceptance.py --base <baseline> --head <candidate>`。

清单 v9 集成提交 `3dfa82d6e73ab81714bc1237b6d83502033c9ae7` 增加账号路由隔离回归，并采用 #51 的最新发送台账校验。#51 的 `4f97c4b` 在裁剪旧房间记录前验证完整日志的唯一 ID，合成样本覆盖旧房间和普通发送 ID 冲突，断言台账不可用、禁止新发送且日志逐字节保留。M2 的 `0f77660` 只更新两份记录，与 `eb952e0` 的 XCTest 代码一致。#51、#53 仍是以 `main` 为目标的独立草稿。M2 的建议 PR 以 `feat/issue-52-m1-diagnostics` 为基准，待 M1 合入再同步和验证增量。[v9 集成 CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46857593976) · [M5 定向 CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46857015614) · [#51](https://github.com/harrylarry/multi-agent-account-manager/pull/51) · [#53](https://github.com/harrylarry/multi-agent-account-manager/pull/53) · [M2 递增差异](https://github.com/harrylarry/multi-agent-account-manager/compare/feat/issue-52-m1-diagnostics...feat/issue-52-m2-engine)

#43 的独立修复 `089313e` 把 Hark 会话分配前的 `PREPARED` 记账与发消息前的目标绑定顺序统一到正式发送入口。重启用例断言按同一目标核对 `UNKNOWN`，同内容发送受未决项阻断。保留实时 ACK、完整回复和实测指纹前置条件。[#43 独立 CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46857873952)

集中交付候选更新为清单 v10、提交 `7d4b5d0248ba48801812b453bce5c7bff76355ef`。v9 只保留内部构建证据。v10 修复备份无凭据被正常解码为空数组时的误报，纳入 #43 发前台账顺序和 Muse 历史增量关联。后者以订阅前实际返回的完成集合为基线，比较订阅后快照，确认新完成是否与实时事件重合。缺基线或缺样本保留 `UNVERIFIED`。[v10 CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46859818565) · [Muse 独立 CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46858744612)

v10 的未签名 arm64 预览 IPA 通过构建和嵌入 SHA 校验，Swift 指纹参考向量对照通过。首轮 XCUITest 在批次历史行的定位断言处失败，后续 ZIP 解析与正式标识编译被跳过。定向提交 `82fc32f` 增加滚动定位，只改批次界面测试和流水线，保留 `7d4b5d0` 的预览产物。#51 直接 PR 的 ARM Runner 验证取消，保留临时树集成证据。[独立预览 IPA](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46859818565/artifacts/15593513452) · [原回归](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46859818565/job/143387411931) · [定向回归](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46866776867) · [#51 直接 CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46857347691)

定向树 `82fc32f16b330d1c8c238e314c44afbcbc9d945b` 的 Swift XCTest、批次 XCUITest、三种 Swift 生成 ZIP 的严格 SHA 与清单解析、指纹参考向量以及同 Bundle ID `com.ldjx.accountmanager` 的未签名 arm64 构建均通过。回归代码已同步回 M3-D。独立预览使用 `7d4b5d0` 原 IPA，正式签名、覆盖和同容器数据迁移保持待验。[定向作业](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46866776867/job/143410155786) · [正式标识构建证据](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46866776867/artifacts/15597313705)

后续 M4 在独立提交 `08f4b2c` 增加无凭据恢复事务的跨服务冲突回滚用例，保留后续 Apple 回归。M5 的账号路由与 Hark 只读映射补充 `d2882ba` 已通过独立 CI。[M4 源码](https://github.com/harrylarry/multi-agent-account-manager/commit/08f4b2c) · [M5 CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46864888928)

## 迁移回归与遗留问题

最新合并门禁以 `main` 的 `cfafbc2` 为基线。用户仅授权在门禁满足后合入 #53。直接 PR 的 `06ffa4e` 通过诊断解析、arm64 编译、Rust、Tauri 构建和代理对照。旧管理页的账号存储对照有两条断言失败，原生作业在时限内未完成。`bc0658a` 修复模拟器专用夹具复用停放 WebView 时缺少登录态控件的问题，并为 #53 的 Intel 原生作业增加时间。新提交直接检查已通过解析、arm64 编译和 Rust，仍等待原生 UI 和其他对照。PR 保持草稿。M2 的 `60eb003` 已纳入上一轮 #53 基线，解析器及 Swift 模拟器回归已通过。完整增量在 #53 合入后重新核对。[#53 直接检查](https://github.com/harrylarry/multi-agent-account-manager/pull/53/checks) · [旧存储对照失败](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46910836621/job/143565485820) · [M2 回归](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46911011099)

#51 的直接 Intel 首轮停在 `FingerprintSequence.swift` 的表达式类型推导。`2d6b6e6` 采用此前正式集成树已通过的等价拆分。直接安全作业已通过 Swift 核心 XCTest、指纹参考校验和正式 Bundle ID 的 arm64 构建。原生界面作业未完成，v11 正式标识集成通过证据单列。#51 继续暂缓合并。[首次直接失败](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46875624226/job/143440905960) · [直接安全作业](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46912067403/job/143569969198) · [v11 集成](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46875102149)

#41 的 `638fa3d` 把恢复范围内的本地代理池元数据加入预览校验。新增隔离 XCTest 断言代理池在确认前变化时，旧预览须被拒绝且资料原字节保留，重新预览后可恢复。正式标识分支 Swift 回归待回执，真实凭据恢复仍待验。[Swift 回归](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46918540436)

#45 的 `1faf22d` 补齐错误、会话不符和矛盾审批回执断言，Swift 回归已通过，保留待核对的台账状态。#47 的 `ad04e75` 把定向 XCTest 的刷新时间戳修正为 `UInt64`，定向 Swift 作业通过，真实订阅及正式集成仍待验。代理独立 DNS 与故障后出口为 `UNVERIFIED`。M5 的 `7db7631` 已通过 CI，把 WebKit、审批、通知、代理订阅和账号界面的变更加入对应回归推荐，保留真实设备和远端授权门禁。[#45 回归](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46911390303) · [#47 回归](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46912052331) · [M5 回归](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46919133214)

#49 在 `2e8e689` 加强用于隔离发送证明和指纹取样的 Hark 回执要求。状态回放验证显式会话归属、指定发送标识、终态随附的有效文本，并拒绝互相冲突的终态文本。真实发送、完整回复与服务帧格式继续等待受控样本。M5 的 `80b9633` 通过 CI，预检涵盖正式签名匹配和测试组与日用 App 的访问组隔离。[#49 状态回放](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46913781573) · [签名预检 CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46912559637)

### v10 回执后的正式集成进度

| 阶段 | 已取得 | 待完成 |
| --- | --- | --- |
| M1 | 诊断持久化、脱敏导出、解析和真机私有交接已验证，v10 六场景复现。#53 仍为草稿。 | 正式签名下诊断及容器身份核对。 |
| M2 | v10 真机复核独立用例、清理隔离、定向重测、取消、强退后保留和一次哨兵事件。 | M2 分支待单独评审合入，正式设备原身份回归待验。 |
| M3 | v10 验证设备断线与原 SSE 中断、Muse 基础读写和 M3-D 本机台账及对账。正式树修复 Hark 恢复路径并隔离 Muse 每条指纹探针，会话分页或多份完整回复均不入样。 | Hark 恢复后 poll 与重连、真实实时完成、真实发送／ACK／回复／指纹、独立 DNS/fail-closed。 |
| M4 | v10 真机本机夹具的账号路由及备份编解码通过。正式树接入跨服务冲突的元数据恢复事务回滚测试。 | 正式 WebKit/Keychain 隔离、实际恢复与升级、审批策略、通知、代理订阅与产品 UI 的分项回归。 |
| M5 | 失败键、脱敏档案与按变更推荐回归已入 CI，正式树验证目录版本、正式标识构建和原生路径回归。 | 完成正式签名和持续发布门禁，补齐功能变更映射及正式验收证据。 |

当前正式集成核验采用 `verify/issue-52-formal-product`，以原生 Swift 产品路径和 `com.ldjx.accountmanager` 运行模拟器并生成带诊断的未签名候选。未签名包留作真机门禁通过后的集中交付，避免对同一通过场景重复打包。正式设备必须先核对已安装签名与候选的 Team、应用标识及 Keychain 访问组、备份和可恢复测试容器。真实发送、真实资料恢复、指纹与审批分别受授权及次数、归属、不可重放门禁约束。[v10 回执](../acceptance/gateway-and-sync-m3c.md#清单-v10-集中真机回执) · [正式集成 CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46875102149)

合并建议为先分别审阅 #51 安全迁移和 #53 诊断，各自保留直接检查结果与集成证据。两条改动通过直接检查及授权后，再把 M2 与后续产品改动按增量差异拆分确认。发前台账、Hark 恢复、Muse 每题隔离及 M4/M5 变更均可从验证树审查。正式签名与实际同容器迁移独立记录。[#51](https://github.com/harrylarry/multi-agent-account-manager/pull/51) · [#53](https://github.com/harrylarry/multi-agent-account-manager/pull/53) · [M2 增量](https://github.com/harrylarry/multi-agent-account-manager/compare/feat/issue-52-m1-diagnostics...feat/issue-52-m2-engine) · [当前功能矩阵](feature-matrix.md)

#41 到 #49 均保持开放。#41 仍需同签名容器、账号隔离、Cookie 和真实恢复，#42 仍需 Hark 恢复后补查/重连、实时完成以及正式账号状态，#43 仍需按授权验证真实发送、回复及指纹。#44 安全改动由 #51 承载。#45 仍有审批风险规则、可恢复队列与审计缺口。#46 已补每题隔离与拒收不完整历史，实时流采样仍待完成。#49 继续要求独立合法的同账号隔离发送证明和完整真实回复。

#47 的 `c210aaf` 接回前台到期刷新，按源保留故障数据，为同一完整代理配置延续有效池标识，当前账号绑定不会因刷新切换。首轮 Apple 作业退出 65，公开检查未给出具体断言，单用例复跑待回执。#48 的 `36602ce` 恢复新增与编辑的设备／城市／自定义时区和已存在／新建分组选项，保留按服务归属和占用复核。两项独立保存，待各自成功回归后按增量集成。M5 的 `a1a2b23` 提供脱敏签名身份核对并把预期演练清理故障从产品失败键中区分，CI 已通过。[#47 定向复跑](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46879327289) · [#48 回归](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46876642163) · [M5 CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46875719872)

正式验收候选 `20881b81b76d3dfdacea5b1ab3b6b5f76b2d77a6`、清单 v11，使用 `com.ldjx.accountmanager` 和带诊断的内部 arm64 构建。正式标识下的 Swift XCTest、原生界面 XCUITest、三类 Swift ZIP 严格解析、同步回放与指纹参考向量对照通过。未签名 IPA 已归档，签名预检和可恢复测试容器仍是覆盖阻断。下一轮把旧容器迁移和 Hark 恢复等有新增证据价值的场景集中成一轮。#51 直接 Swift 首轮 Intel 检查失败，已经添加脱敏失败摘要并重新运行。集成通过的证据单列。#53 自身诊断、Swift XCTest/XCUITest 与设备编译通过，原管理页对照作业取消，后续分组对照通过。[正式验收候选](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46875102149/artifacts/15602241348) · [正式集成 CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46875102149) · [#51 直接复跑](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46879032092) · [#53 直接 CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46675630798) · [#53 分组对照](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46710233447)

#48 的独立 Swift XCTest、定向账号编辑 XCUITest 和 Swift ZIP 解析均通过。该提交可在基础 PR 合入后进入产品增量评审，正式清单 v11 的 IPA 仍按 `20881b8` 记录。[#48 通过的定向回归](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46876642163)

#53 已获独立合并授权，以当前 SHA 和 GitHub 检查为门禁。旧 HEAD 的原管理页取消作业在 GitHub 显示失败。新 HEAD `06ffa4e` 仅改变 CI，复用已跑通的三组检查并由 PR 自身报告。M2 在 `60eb003` 对齐该 HEAD，显示 16 文件的增量。#51 首轮 Intel 失败已从直接日志定位至指纹相关系数表达式的类型检查超时，`2d6b6e6` 采用与 #53 相同的等价拆分，直接安全 XCTest 与界面分组复跑。#47 定向回归原因为夹具时间戳 `UInt64` 被期望数组推成 `Int`，`ad04e75` 修正测试类型。#45 的 `1faf22d` 拒绝错误信封、与提交决定冲突的回执和显式错会话，现有台账保留待核对写入。真实服务审批及剩余规则归 #45。[#53 CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46910836621) · [M2 CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46911011099) · [#51 直接复跑](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46912067403) · [#47 复跑](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46912052331) · [#45 修改](https://github.com/harrylarry/multi-agent-account-manager/commit/1faf22d)

| 优先级 | 当前行动 | 完成条件 |
| --- | --- | --- |
| P0 | [#44 旧台账和房间资料迁移](https://github.com/harrylarry/multi-agent-account-manager/issues/44) | [草稿 PR #51](https://github.com/harrylarry/multi-agent-account-manager/pull/51) 已提交启动迁移与三项 Swift 回归。保留普通未决发送，房间资料按明确归属清理；损坏/写失败阻断新发送。[首轮 CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46637564953/attempts/1) 的 Windows Rust 和原 Tauri IPA 通过，两个 Apple Silicon 作业等候后取消。[原生作业重试](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46637564953/attempts/2) 同样在分配 Runner 前取消，原 PR 的 Swift 作业未执行。随后在临时集成提交 `684c4a3` 上的 Swift XCTest 与 arm64 iPhoneOS 构建均通过，使用合成资料。实际签名、#41/#43 同容器升级和真实发送待验。[临时集成 CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46674337629) · [原版管理页对照](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46700652405/job/142832908916) |
| P0 | [#45 Muse 审批风险控制](https://github.com/harrylarry/multi-agent-account-manager/issues/45) | 逐项迁移硬约束、审计及重启失败测试；开放产品问题按有效规格裁决，真机留 #43。 |
| P1 | [#46 Muse 指纹实时采集](https://github.com/harrylarry/multi-agent-account-manager/issues/46) | 真实完整流与只读补采都按发送归属验证，#43 回填。 |
| P1 | [#47 代理订阅自动刷新](https://github.com/harrylarry/multi-agent-account-manager/issues/47) | 安全刷新与失败保留，端到端 DNS/出口及订阅样本在 #41。 |
| P1 | [#48 账号时区和分组选项](https://github.com/harrylarry/multi-agent-account-manager/issues/48) | 恢复已确认交互，沿 #41/#42 验证实际设置。 |
| P1 | [#49 Hark 隔离证明候选](https://github.com/harrylarry/multi-agent-account-manager/issues/49) | 可追溯验证候选，真实完整回复后按 #43 核对。 |
| 后续 | 原生只读会话预览已在 feat/ios-native-conversation-preview | 沿原分支诊断 CI，已有代码和测试可复用，等范围裁决。 |

[剩余产品裁决](product-spec.md#已调整与已取消)在影响交付时集中确认。测试账号、原签名或设备缺失时分别记录证据缺口并保留对应验收标准。正式功能合入及正式发布需要用户明确授权。
