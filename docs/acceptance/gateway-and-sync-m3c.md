# HTTPS 网关定向复验与 Hark 只读同步

候选代码 `8de674653a4172b4a6df95707fdc1c93334aa7fa`，验收清单 v5。首轮 Intel 与 Apple Silicon 均在分配 Runner 前取消。后续 Intel 复跑检出相同候选提交，iOS 26.2 核心 XCTest、四项 XCUITest、Swift 生成的日常、单次与批次 ZIP 解析均通过。独立未签名 arm64 IPA 已构建，包内 SHA 已校验，下载包随附 IPA SHA-256 文件。[后续 Intel 复跑](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46764305951) · [测试 IPA 和校验文件](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46764305951/artifacts/15549146488)

## 独立预览真机回执

仓库解析器用 `--require-sha` 核对两份私交 ZIP。两次运行共 60 条事件、7 个用例结果，导出、运行和事件均匹配 `8de674653a4172b4a6df95707fdc1c93334aa7fa`（清单 v5）。

| 验收 | 本轮真机证据 |
| --- | --- |
| HTTPS Noise 与 Ping | 3 项 PASS，共 28 条事件。HTTPS 绑定、Muse 账号前置、VM 租约和令牌通过。首次发送 2,198 ms、服务端帧接收与验证 503 ms、最后一帧和密钥派生 1 ms，完整 Noise 握手 2,703 ms。Ping 用时 657 ms，满足 2xx 断言。 |
| Hark 只读同步 | 4 项 PASS，共 32 条事件。登录前置、会话列表结构和 ID 唯一性、未读计数有效性通过。REST 主会话、SSE 2xx HTTP 响应及 poll 的会话快照断言通过。 |

上述观察标记 `DEVICE_VERIFIED`，范围限本独立预览版和本轮样本。之前的 Noise 10 秒超时未在本轮复现，原超时根因仍未知。SSE 实时业务事件、去重、重连、账号卡片更新、正式同容器和侧载签名仍需各自证据。DNS 泄漏和代理故障后的 fail-closed 缺独立观测，继续 `UNVERIFIED`。

## HTTPS 网关

`79dbccf` 的 HTTPS 复验记录了 VM 租约约 9.601 秒、令牌约 0.601 秒、Noise 阶段约 10.002 秒及网关用例总计约 20.228 秒。Noise 失败码为 `requestTimedOut`，未观测到 Ping。约 10 秒与 WebSocket 请求配置相符。该记录只能定位到握手阶段。首次帧发送等待可能包含代理连接、TLS、WebSocket 升级等工作，旧记录无法分别核验。

在独立预览中打开「管理 → 开发者验收 → 代理与批次验收」，在 HTTPS 栏选同一已授权的非主力 Muse 测试账号，点「定向复验 HTTPS Noise 网关」。再次授权后仅运行绑定、登录前置和网关。最多一次 VM 租约请求，握手成功后发一次 Ping。运行后导出该批次 ZIP。已经取得的出口与引擎证据可直接沿用对应构建回执。

报告新增 `noiseClientHello`（首次发送完成前也可能等待 WebSocket 建连）、`noiseServerHello`（接收和验证服务端帧）、`noiseClientFinish`（最后一帧和密钥派生）。失败阶段可用于缩小调查范围。实际代理、TLS、DNS 和 fail-closed 仍须各自的独立观测。报告字段只包含阶段、时间及允许列表中的状态和原因码。

## Hark 只读同步

在开发者验收页选择已授权的非主力 Hark 测试账号，点「运行 Hark 只读同步验收」并确认。完成后导出验收 ZIP。未选账号时只记录本机前置阻断。用例复用正式 Hark 读路径，验证会话列表结构与 ID 唯一性、未读计数有效性、REST 主会话响应、SSE HTTP 回执及 poll 中可解析且归属匹配的快照。报告只保留阶段和断言结果。Hark 的读失败相互隔离，同一账号上的检查互斥。

已打开的 SSE HTTP 响应只覆盖连接入口。实时结束事件、重复帧跨传输去重、断线重连、前台补查后的账号卡片与未读更新、Muse 订阅与历史补采仍需相应样本和真机回执。

使用 `python scripts/parse-diagnostics.py REPORT.zip --require-sha COMMIT_SHA` 核对上述报告。两个入口的新增真机证据均按实际构建和场景记录。

## Hark 与 Muse 实时同步验收

集中候选 `5d8e85a414732eba9dbe1d55ebd4099f4447785f` 使用清单 v6。其 iOS 模拟器、Linux Swift 同步状态回归和 Swift ZIP 解析通过。独立 arm64 未签名 IPA 已校验包内 SHA，并随附 IPA SHA-256 文件。[候选 CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46777990904) · [IPA 和校验文件](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46777990904/artifacts/15553864504)

在「管理 → 开发者验收」选择已授权的非主力 Hark 和 Muse 账号，使用各自已有的测试会话。点「运行实时同步验收」并确认。可运行一个或两个服务，结束后选该次记录的「导出验收 ZIP」，私下交付一次。验收工具本身不发送消息、不审批。要验证实时完成，需要在观察窗口内出现已获授权的测试任务完成。

| 检查 | 通过需要的证据 |
| --- | --- |
| Hark 实时与去重 | 先用正式 SSE 观察约 18 秒。至少一条实时完成在随后正式 poll 中再次出现，合并结果中该完成只计一次。报告只记布尔意义对应的阶段状态。没有适用样本时为 `UNVERIFIED`。 |
| Hark 恢复 | 首轮流结束并完成 poll 后走一次独立 SSE 订阅，窗口约 6 秒，要求 2xx 与可核验快照。这个场景验证重开订阅。网络故障、系统后台和重连期间无丢失仍需要对应实测。 |
| Muse 历史和订阅 | 最多一次 VM 租约。在正式网关读取最近会话或主会话历史，读取原生未读，并观察约 18 秒的订阅。只有合法历史应答和订阅成功才通过各阶段。未观察到实时完成时，整项保留 `UNVERIFIED`。 |
| Muse 未读写回 | 使用正式未读保存路径更新所选测试账号，发送本机界面更新，重读账号文件核对字段。同步中账号路由或未读状态变化会阻断覆盖。 |

报告仅记录阶段、允许列表内的错误码和验收状态。DNS 和代理故障后的 fail-closed 继续为 `UNVERIFIED`。

### 实时同步真机回执

一份私交 ZIP 通过 `--require-sha` 校验，导出、运行和 49 条事件均匹配 `5d8e85a414732eba9dbe1d55ebd4099f4447785f`，验收清单 v6。两个账号前置为 `PASS`，两项实时同步用例为 `UNVERIFIED/evidenceMissing`。

| 服务 | 本轮真机通过阶段 | 本轮缺失证据 |
| --- | --- | --- |
| Hark | REST 主会话、首轮 SSE、poll 快照及一次重开 SSE 后的恢复快照 | 观察窗口内无可核验实时完成，SSE 与 poll 无同一完成的重叠样本。真实网络断线、断线期间无丢失仍待验。 |
| Muse | VM 租约、令牌及 Noise 成功。订阅获 2xx，历史响应通过断言，原生未读读取及本机持久化回写读回均通过。 | 订阅窗口内无可核验实时完成。历史阶段仅证明响应有效，报告未区分补查结果有无新完成。 |

通过阶段的 `DEVICE_VERIFIED` 范围限此独立预览构建与本轮样本。DNS 泄漏和代理故障后的 fail-closed 缺独立观测，保持 `UNVERIFIED`。

### 有实时完成的定向复验

候选 `d4fab2d9734bfb15737039f3751d44e1e74c3ff2` 使用清单 v7。iOS 模拟器、Linux Swift 同步回归、诊断解析和 arm64 IPA 构建均通过，包内 SHA 已核对。两个服务可在同一轮验收中顺序运行，Hark 先执行，Muse 等 Hark 结束后开始。各服务结果独立记录。[候选 CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46783323411) · [测试 IPA 和校验文件](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46783323411/artifacts/15556844938)

1. 在「管理 → 开发者验收」选择已授权的非主力 Hark、Muse 测试账号，点「运行实时同步验收」并确认。准备好 Hark 主会话和 Muse 最近打开的测试会话，或使用 Muse 主会话。
2. 在「Hark 已监听」出现后，让已有或经另行授权的测试任务在 Hark 主会话中完成。iPhone 显示观察到完成后，打开飞行模式并关闭仍启用的 Wi-Fi，保持断网至少 5 秒，再恢复原网络。回到验收页等候 Muse 提示。Hark 必须观察到设备网络断开和恢复、原 SSE 的网络错误以及恢复后的 SSE 快照，才可确认本场景的实际断线恢复。SSE 与 poll 重叠时核对同一完成仅记录一次。
3. 在「Muse 已监听」出现后，在指定 Muse 测试会话等待已有或经另行授权的测试任务完成。验收用一次 VM 租约观察实时完成，再用同一网关复查历史是否出现新完成并核对同一事件。完成后导出这次验收的一份 ZIP，经私有方式交付。

两个监听窗口各最多约 60 秒。若需要另一个客户端准备测试任务，保持 iPhone 验收页可运行。诊断 ZIP 只记录阶段和结果，消息内容和用于比对的标识不进入报告。没有样本或缺实际断线证据的用例维持 `UNVERIFIED`。DNS 和代理故障后的 fail-closed 仍须独立观测。

#### 清单 v7 真机结果

仓库解析器验证 `d4fab2d9734bfb15737039f3751d44e1e74c3ff2`（清单 v7），1 次运行、53 条事件及 4 项结果。Hark 和 Muse 账号前置通过，两项实时用例均为 `UNVERIFIED/evidenceMissing`。

- Hark 的监听、poll、重开 SSE 恢复快照通过。SSE 约 60.084 秒结束，未记录实时完成、重叠事件、设备网络断开/恢复或原 SSE 的网络错误。断网提示由实时完成触发，本轮未达到该门槛。
- Muse 的租约、令牌、Noise、订阅、有效历史响应及本机未读读回均通过。未发现新完成，未触发按订阅完成关联的二次补查。

本轮证据定位到缺少触发样本，DNS 和 fail-closed 继续 `UNVERIFIED`。后续将安全触发和证据关联纳入集中验收，实际外部样本前置单独保留。

清单 v8 起，批次可同时选 Hark、Muse 及代理场景，一次授权并导出一份 ZIP。Hark 实时完成与跨传输重叠用例独立记录。勾选实际断网恢复时，等独立用例显示已连接即可断网，可在没有实时完成样本时验证。真实完成仍需准备已获授权的测试任务。批次不会自行发起消息或审批。

### 清单 v10 集中验收

Swift 独立预览候选 SHA 为 `7d4b5d0248ba48801812b453bce5c7bff76355ef`。安装前核对 IPA 与产物内的校验文件。同 Bundle ID 构建留作正式路径验证，正式覆盖仍需单独核对侧载签名与可恢复测试容器。[独立预览 IPA](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46859818565/artifacts/15593513452) · [候选 CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46859818565) · [定向复跑](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46866776867)

1. 在「管理 → 开发者验收 → 代理与批次验收」选择本轮已获准且需要取证的账号和代理。要验证 Hark 实际断网恢复，勾选对应开关。只在已有单独授权的任务或受控完成样本就绪时安排实时完成验收。
2. 点「运行批次验收」，一次确认所选操作。账号路由、台账、只读对账匹配及备份编解码在隔离资料上运行。Hark 断网是可选的单次人工步骤，等待连接提示后短暂断网并恢复即可。已通过的取消、强退和代理出口场景可跳过。
3. 在批次历史点「导出整个批次 ZIP」并私下交接。解析使用 `python3 scripts/parse-diagnostics.py <ZIP> --require-sha 7d4b5d0248ba48801812b453bce5c7bff76355ef --require-catalog 10`。真实发送、指纹、正式容器写入及真实凭据恢复留待相应授权与前置条件。DNS 和 fail-closed 继续 `UNVERIFIED`。

#### 清单 v10 集中真机回执

仓库解析器核对了预览 Bundle ID、构建 `7d4b5d0248ba48801812b453bce5c7bff76355ef`、清单 v10、6/6 个场景、21 项结果和 108 条关联事件。导出、各运行和全部事件的构建一致。批次未选择代理场景。原始 ZIP 走私有交接，归档保留脱敏结果。

| 场景 | 实际证据 |
| --- | --- |
| M2 隔离及定向重测 | 两次清理 `FAIL/cleanup` 均由夹具注入，受影响用例两次 `BLOCKED/cleanup`。同批的独立 Cookie 正反用例通过。重测只运行失败、受影响用例及其前置。 |
| M2 取消与中断 | 主动取消使哨兵与依赖终止。强退恢复保留已启动的哨兵并记录 `UNVERIFIED/interruption`，依赖标记 `CANCELLED/interruption`。导出只含中断前一次哨兵事件，保留 `incompleteRunEvents`。 |
| M3-D 本机夹具 | 发送台账状态、进程重开去重以及只读对账匹配通过。真实发送、ACK、完整回复、指纹仍未验。 |
| M4 本机夹具 | 加密备份正反例与账号持久化路由通过。实际资料恢复、同容器签名与账号、WebView、Keychain 归属仍未验。 |
| Hark 实时 | 账号前置、SSE 和 poll 快照通过，缺实时完成与同一事件重叠，整体 `UNVERIFIED/evidenceMissing`。 |
| Hark 实际断网 | 已观察设备网络断开、原连接中断、网络恢复。恢复后约 37 ms 开始 poll，约 35 ms 后报 `harkPoll/operationFailed`。旧流程因 poll 出错跳过重新订阅，整体 `FAIL/assertion`。底层 HTTP 或传输原因未采集。 |
| Muse 实时 | 账号前置、租约、令牌、Noise、历史响应、订阅、未读读写通过。缺订阅后新完成及同一事件补查样本，整体 `UNVERIFIED/evidenceMissing`。 |

已修复恢复后立即用原连接池补查的路径。候选用同账号网络配置启动新连接，限次重试临时传输错误，并在补查失败时继续独立采集重新订阅结果。真实服务复验只需覆盖修复后的断网与可准备的完成样本。DNS 和 fail-closed 缺独立网络观测，保持 `UNVERIFIED`。
