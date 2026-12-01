# M3-A Muse 基础验收

当前独立 arm64 预览版来自 `e4f706b006c7dbe7269f906a0f73db053a508fa4`，CI 已验证内嵌 Git SHA 并随包生成 IPA SHA-256 文件。在产物区下载 `diehao-swift-preview-unsigned`。[原生 CI 和 IPA](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46676437136#artifacts)

在独立预览 App 中使用已授权的非主力 Muse 测试账号。登录需要浏览器或 WebView 的正常交互时，由用户操作。从「管理 → 开发者验收」选择测试账号，点「运行核心验收」。也可以保留未选择账号，验证依赖阻断后两条独立 Cookie 用例仍能运行。

| 用例 | 正式路径和断言 |
| --- | --- |
| DH-MUSE-ACCOUNT-STATE-01 | 正式账号库核对 UUID、服务和本机认证路由。未选择账号为 BLOCKED。已选择但未登录为 NEEDS_MANUAL，可在原账号入口完成登录。通过只证明本机配置与登录状态门禁。 |
| DH-QUOTA-NATIVE-01 | 使用现有 Muse 额度查询及实际账号代理路由。必须观测到使用比例或额度状态才通过，只有套餐信息时标为 UNVERIFIED。独立预览用例不会回写额度缓存。 |
| DH-NOISE-01 | 复用正式网关检测、认证令牌、Noise 和 Ping。明确授权后，最多提交一次 standard VM 分配请求，跳过额外唤醒和类型回退。断言握手完成且 Ping 返回 2xx。 |
| DH-COOKIE-PREVIEW-01、DH-COOKIE-PREVIEW-REJECTION-01 | 两条本机用例独立于 Muse 账号和网络，以正常解析及确切服务域拒绝为断言。 |

额度读取与网关检测各自依赖本机账号门禁。两项使用同一账号资源时串行执行。额度读取失败仍可独立执行已经授权的网关检测。失败后可定向重跑读取用例及受其阻断的读取用例。网关操作需要重新选择测试和授权，不进入失败项批量重跑。

导出验收 ZIP 后使用 `python scripts/parse-diagnostics.py REPORT.zip --require-sha COMMIT_SHA`。从结果的 run ID、test ID 和 trace ID 核对账号路由、Cookie 读取、VM 分配、认证令牌、Noise 握手、Ping 和额度响应阶段。阶段日志不保存 Cookie、令牌、账号 UUID、原始响应、URI 或额度数值。实际账号资料修改、发送、指纹、同容器迁移不属于本候选的实机操作范围。

CI 验证引擎、独立分支内的阻断和无账号路径。真实 Muse 服务结果、跨进程设备报告传递及签名身份经实际回执确认。M3-B/C/D 及 Hark 认证、额度网页回退独立保留。
