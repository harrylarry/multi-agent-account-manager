# Swift 0.2.1 iPhone 真机验收

公开候选为 [Swift iOS 0.2.1 (2)](https://github.com/harrylarry/multi-agent-account-manager/releases/tag/ios-v0.2.1)，提交 6fef3051b40df5934ef0653b440b4caa370f5a0e，iOS 26.0+、arm64、com.ldjx.accountmanager。IPA SHA-256 为 7dc22802d037261f9be6039e0c5eb6910b355f24cbdda8160cdf7deb8e5115e6。

用可恢复环境与非主力 Muse/Hark 账号。先记录旧 IPA、构建和脱敏数据清单，留备份。覆盖时保留原 App，使用与现有安装一致的侧载签名身份、Team、设备上实际 App ID、Keychain 访问组。首次覆盖异常时保留原安装和系统错误。测试结束可恢复备份。独立标识预览只验证自己的容器。覆盖结果按来源包独立记录，公开 Tauri 0.1.21 和 0.1.26 CI 日常候选不可代用。

正式覆盖前，从实际已安装身份对应的签名包和已签名候选分别提取有效签名权限，运行 `python3 scripts/compare-apple-app-identity.py <baseline.plist> <candidate.plist>`。核对器报告应用标识、Team 和显式 Keychain 访问组是否一致。只在本机处理两份权限数据，归档脱敏的 PASS、FAIL 或 UNVERIFIED。核对通过后仍须在有备份的可恢复测试容器内验证覆盖、离线冷启动、数据和 Keychain 访问。候选签名证据或测试容器缺失时保留覆盖阻断。[签名核对工具](https://github.com/harrylarry/multi-agent-account-manager/blob/a1a2b2319e12fe2bbfb96b3775b1ab1843c2f8b6/scripts/compare-apple-app-identity.py)

| 回填入口 | 设备场景 | 通过条件 |
| --- | --- | --- |
| [Issue #41](https://github.com/harrylarry/multi-agent-account-manager/issues/41) | 同签名覆盖、首次启动、离线、冷重启和切号 | 账号 UUID、分组、排序、头像、登录状态及原 WebKit 槽一致。已保存原生缓存优先，旧会话缓存可复用，普通未决发送仍可核对。两个同服务测试槽和跨服务均独立。 |
| [Issue #41](https://github.com/harrylarry/multi-agent-account-manager/issues/41) | 三种代理，正确／错误／修复后的凭据，池引用和重启 | 原生 HTTPS/WSS/REST、官网和登录弹窗分别走对应代理。使用受控出口及 DNS 观察证明失败阻断；目标域名不泄漏到直连路径。错误订阅保留原池。 |
| [Issue #41](https://github.com/harrylarry/multi-agent-account-manager/issues/41) | Muse/Meta Cookie、两个 WebKit 槽、备份往返 | 预览、有效期和双域计数准确，外域与错归属拒绝，写中断后可恢复旧 Cookie。错口令、坏密文、过期、合并/覆盖按范围预览。恢复失败保持原文件、Keychain、Cookie 与池引用。当前发布版的旧房间清理缺口见 #44。用记录了 SHA 的修复候选和合成资料另验清理及普通记录保存。 |
| [Issue #42](https://github.com/harrylarry/multi-agent-account-manager/issues/42) | 下拉、额度、未读、回前台及重启；Hark REST/SSE/poll | 正常/离线/部分失败均有明确进度和结束状态。0% 与未观测可区分，失败保留旧时间与读数。重复与乱序事件不重亮，读后清除，另一个账号不受影响；Hark 鉴权异常与官网状态一致。 |
| [Issue #42](https://github.com/harrylarry/multi-agent-account-manager/issues/42) | 原生导航、会话、搜索、头像与视频、浅深色、辅助功能和更新 | 结果归属、返回状态与已确认交互一致；显示对应版本及下载入口。报告各服务的已知页面限制。 |
| [Issue #43](https://github.com/harrylarry/multi-agent-account-manager/issues/43) | Muse 和 Hark 单发、双击、写前失败及写后丢 ACK | 每账号同一目标只提交一次，写前台账已存在；丢 ACK 或过程退出后保留 UNKNOWN，按原绑定做只读核对，错会话无效。 |
| [Issue #43](https://github.com/harrylarry/multi-agent-account-manager/issues/43) | Muse 真实低风险审批、通知、重复点击、过期及错账号 | 先只读观察。使用获准的隔离样本提交允许一次／拒绝并核对，错账号／会话／期限拒绝。同一审批不重复写；Hark 走官方网页处理。记录通知权限和系统投递差异。 |
| [Issue #43](https://github.com/harrylarry/multi-agent-account-manager/issues/43) | 手动模型指纹、取消、切前后台和账号、Hark 隔离门禁 | Muse 三条真实完整样本与各自发送关联并标注采集来源。缺样本给不可判定，正常会话无探针。Hark 按合法的同账号隔离发送证明验，缺条件时保留门禁。 |

每个结果独立记录机型、iOS、实际 SHA 或 IPA 摘要、源安装版本与签名条件、功能 ID、场景、预期、观察和 PASS/FAIL/BLOCKED。可用 UUID 尾号或测试别名。Cookie、邮件地址、token、账号和代理密码及正常对话内容留在设备。缺 CVM、passkey 或真实审批样本时列为 BLOCKED，注明缺少的条件。历史 [Tauri/Spike 回执](iphone-acceptance.md)和 [Swift 原型档案](swift-parity-ledger.md)供对照。
