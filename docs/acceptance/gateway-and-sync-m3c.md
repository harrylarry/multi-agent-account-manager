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
