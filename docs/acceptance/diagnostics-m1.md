# M1 日常诊断验收（#52）

## 真机回执

独立预览版 Swift 0.2.1 (2)、`ea301907de0fd56d67d01717adad43d580a5b35d`。iPhone 导出的 ZIP 实际传入开发环境，从 ZIP 校验、构建 SHA、调用链、失败阶段和跨进程保留五项核对均通过。24 条事件中有两条完整预览 trace，各 7 条。正常预览完成 `validateInput`，外域样本的最后成功阶段为 `decodeInput`，随后以 `domainOutsideProvider` 在 `validateInput` 被拒绝。两条 trace 来自重启前的进程，ZIP 包含新进程启动与进入前台记录。原件保留在私有交接路径。

设备诊断闭环 `DEVICE_VERIFIED`，覆盖 `DH-COOKIE-PREVIEW-01` 与 `DH-PLATFORM-DIAGNOSTICS-01`。未签名 IPA SHA-256 为 `2e5cee7c954f76ca84015fa6a5cd7d5b6ea66a44b61aab2f787241019e61eda9`，已与随包校验文件复核。实际侧载签名仍待核验，同容器升级、启动迁移、真实发送和其他网络、协议及业务模块的设备验收各自按对应任务验证。[原生 CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46653072231/job/142662350857) · [预览 IPA](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46653072231/artifacts/15492223053) · [真机验收 #54](https://github.com/harrylarry/multi-agent-account-manager/issues/54)

PR #53 的回执提交 `237a571` 只改三份 Markdown。该提交的原生 Swift 模拟器作业返回 Xcode 退出码 65，公开注解未给出用例名。合并准备须复核回归，设备结论仍绑定实际安装的 `ea301907`。[失败作业](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46666531071/job/142709885206)

## iPhone 操作

1. CI 通过后下载 `diehao-swift-preview-unsigned`，核对随附 SHA-256。签名后安装独立预览 App `com.ldjx.accountmanager.migration-preview`。如果侧载工具会覆盖已有 App，先停止。记录实际安装及签名方式，省略签名账号和标识。
2. 打开「管理 → 日常故障诊断」。输入 `sample=synthetic`，点「预览 Cookie」。随后替换为 `[{"name":"sample","value":"synthetic","domain":"example.invalid","path":"/"}]`，再点一次「预览 Cookie」。该入口复用「登录恢复」的正式校验，无需登录、导入凭据或发起业务网络请求。
3. 退出 App 进程并重开。再次打开「日常故障诊断」，用默认范围导出 ZIP，在共享面板选「存储到文件」，把 ZIP 附到当前 Codex 对话。备用路径是在同一可信局域网内，从 iOS「文件 → 连接服务器」复制到已授权的私有 Windows SMB 专用目录，再提供本地文件路径。以实际收到并解析成功来验证文件交接。

覆盖升级、启动迁移和真实发送继续走 #41/#43/#44 和 PR #51 的门禁。设备 ZIP 留在私有会话或本机受控目录。GitHub 仅记录脱敏结论、构建 SHA、CI 链接及状态。

## 开发验收

```sh
python scripts/parse-diagnostics.py /private/path/diehao-diagnostic-report.zip \
  --require-sha COMMIT_SHA --expect-cookie-preview
```

- 两条完整 trace 均应从点击进入。成功路径完成读入、解码、校验。外域样本在 `validateInput` 失败，最后成功阶段为 `decodeInput`，代码为 `domainOutsideProvider`。
- 应观察到重开后的新进程及重开前的两条记录。设备、系统、构建 SHA、IPA 哈希和实际安装方式分别核对。
- 检查 ZIP 无输入、日志自由文本或真实账号标识。完成真实交接及解析后才标为 `DEVICE_VERIFIED`。Swift XCTest、模拟器和解析器合成数据只作为 E2 证据。
- 自动归档历史验收使用 `--triage-json` 中的 `runBuild` 和 `runCatalog` 标识实际运行。导出应用的构建和清单记录在 `exportBuild` 和 `exportCatalog`，日常报告的运行字段为空。需要同构建证据时，`--require-sha` 和 `--require-catalog` 一并检查导出应用、运行和事件。
- 每个验收结果的 `eventEvidenceGaps` 列出在报告中缺少的开始或终态事件。台账判定保留原值。进程中断恢复是从台账推导状态，因此无需终态事件。
- 真机 Runner 可组合 `--require-sha`、`--require-catalog`、`--require-device-bundle` 和可重复的 `--require-pass`。每个要求的用例至少要有一次 PASS 附带同一运行的开始和通过事件。签名及实际安装方式分别核对。

## ZIP 格式

日常报告的格式版本为 7，验收报告为 8。解析器也支持原格式 1 至 6。

| 文件 | 字段和解释 |
| --- | --- |
| `manifest.json` | 架构版本、随机报告 ID、导出时间、构建（版本、Build Number、Bundle ID、Git SHA、测试清单版本）、设备型号、iOS、模拟器/设备、时间和功能范围、条数、日记警告、缺失证据。 |
| `events.jsonl` | 每行一条。Unix 秒、进程 ID、trace ID、事件生产者构建、功能 ID、阶段和类型。可选字段为账号别名、耗时毫秒、错误类别及系统聚合数量。runID、testID 留给自动验收。 |
| `protocol-events.jsonl` | 格式 3 起另列 Noise、SSE、poll、订阅及回执等允许列表事件。每行必须与总事件里的对应行一致。没有符合记录时文件为空，清单记录 `protocolEvents` 证据缺口。 |
| `network-metrics.jsonl` | 格式 5 起另列原生代理探测收到的 URLSession DNS、连接、TLS、请求和响应阶段耗时。每行必须与总事件里的对应行一致。无可用系统记录时文件为空，清单记录 `networkMetrics` 证据缺口。 |
| `state-snapshot.json` | 格式 7 起记录导出时采集的账号、登录状态、代理配置、待清理及普通未决发送数量。未决数量来自只读台账，读取过程不会触发迁移。按单一功能导出的日常报告省略聚合状态。采集失败时保留相应证据缺口。 |
| `test-results.json` | 验收运行的构建、用例判定、前置阻断和批次授权范围。 |
| `summary.md` | 构建、条数、失败阶段及缺失证据。App 内可单独复制。解析器依据结构化字段产生结论。 |

日记保留最近七天且最多 512 条。最近失败模式先按范围找到失败，再取其仍留存的关联 trace。时间裁切、写盘失败和进程回收都可能造成证据缺口，未结束 trace 标为 UNVERIFIED。MetricKit 仅记录系统实际交付的崩溃和挂起聚合数量，归属为接收进程。账号别名由当前进程随机分配。

系统可能省略复用连接或代理路径的阶段时间。代理 DNS 的实际解析位置和故障后的出站仍依赖独立观测。签名实证通过 `missingEvidence` 明示。 [Apple URLSession 指标文档](https://developer.apple.com/documentation/foundation/urlsessiontasktransactionmetrics)
