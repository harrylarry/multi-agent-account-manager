# M1 日常诊断验收（#52）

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

## ZIP 格式 v1

| 文件 | 字段和解释 |
| --- | --- |
| `manifest.json` | 架构版本、随机报告 ID、导出时间、构建（版本、Build Number、Bundle ID、Git SHA、测试清单版本）、设备型号、iOS、模拟器/设备、时间和功能范围、条数、日记警告、缺失证据。 |
| `events.jsonl` | 每行一条。Unix 秒、进程 ID、trace ID、事件生产者构建、功能 ID、阶段和类型。可选字段为账号别名、耗时毫秒、错误类别及系统聚合数量。runID、testID 留给自动验收。 |
| `summary.md` | 构建、条数、失败阶段及缺失证据。App 内可单独复制。解析器依据结构化字段产生结论。 |

日记保留最近七天且最多 512 条。最近失败模式先按范围找到失败，再取其仍留存的关联 trace。时间裁切、写盘失败和进程回收都可能造成证据缺口，未结束 trace 标为 UNVERIFIED。MetricKit 仅记录系统实际交付的崩溃和挂起聚合数量，归属为接收进程。账号别名由当前进程随机分配。

网络指标、协议事件、自动验收、状态快照与签名实证在本阶段通过 `missingEvidence` 明示。采集随 M2–M4 逐项接入。
