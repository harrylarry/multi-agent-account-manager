# Swift 0.2.1 iPhone 真机验收

公开候选为 [Swift iOS 0.2.1 (2)](https://github.com/harrylarry/multi-agent-account-manager/releases/tag/ios-v0.2.1)，提交 6fef3051b40df5934ef0653b440b4caa370f5a0e，iOS 26.0+、arm64、com.ldjx.accountmanager。IPA SHA-256 为 7dc22802d037261f9be6039e0c5eb6910b355f24cbdda8160cdf7deb8e5115e6。

用可恢复环境与非主力 Muse/Hark 账号。先记录旧 IPA、构建和脱敏数据清单，留备份。覆盖时保留原 App，使用与现有安装一致的侧载签名身份、Team、设备上实际 App ID、Keychain 访问组。首次覆盖异常时保留原安装和系统错误。测试结束可恢复备份。独立标识预览只验证自己的容器。覆盖结果按来源包独立记录，公开 Tauri 0.1.21 和 0.1.26 CI 日常候选不可代用。

### 签名预检与回退

集中集成分支的 [隔离迁移作业](https://github.com/harrylarry/multi-agent-account-manager/actions/workflows/isolated-migration-pair.yml) 使用正式发布的 `6fef305` 源码构建基线，使用作业提交构建候选。两个未签名 IPA 均为 `com.ldjx.accountmanager.migration-test`，基线构建号 2，候选构建号 3，各有 SHA-256。基线先建立合成账号并导出加密备份，验证在隔离容器可读回后，才签装候选进行一次覆盖和冷启动比对。签名时保留测试标识，不调用应用内正式更新入口。两代测试包签名隔离检查和下面的回退条件适用。

1. 保留当前安装和当初实际用于安装的签名 IPA，另在本机用原签名流程签候选。为两份 IPA 各解压出 `Payload` 中的 `.app`。macOS 对两个 `.app` 各执行 `codesign --verify --strict <App.app>`，然后执行 `codesign -d --entitlements :- <App.app> > old.plist`，候选输出到 `new.plist`。缺少原安装对应的签名包时状态为 `UNVERIFIED`。
2. 私下运行 `python3 scripts/compare-apple-app-identity.py old.plist new.plist`。只回报原版版本和候选 SHA、签名方式、两份签名校验是否通过，以及脚本的 PASS、FAIL 或 UNVERIFIED 和差异类别。私钥、密码、描述文件和完整 plist 留在本机。开发签名还要在本机检查描述文件有效期和设备适用性。[签名核对工具](https://github.com/harrylarry/multi-agent-account-manager/blob/80b963307b5632c7d958b7a62826af314a2655a9/scripts/compare-apple-app-identity.py)
3. 用可丢弃的测试账号记录基线并做加密备份。逐项记录账号 UUID 对应、分组、语言和时区、代理绑定、会话缓存、登录表现及台账是否含未决项。应用备份覆盖选定账号资料及所选代理元数据，登录 Cookie 和代理凭据须明确勾选。整个 WebKit 状态、设备绑定的 Keychain 项、发送台账和会话缓存需另行验明可恢复性。保留旧签名 IPA、校验值和恢复口令，口令与密文分开存放。先在隔离容器做恢复、冷启动和读回验证。
4. 单台 iPhone 优先用 `com.ldjx.accountmanager.migration-test`，两代测试包使用相同的测试标识和对应签名。在前述脚本追加 `--isolated-bundle com.ldjx.accountmanager.migration-test --formal-reference daily.plist`，用日用正式包的有效签名权限检查两代测试包均与其隔离。只放合成资料或专用账号。可证明测试容器内的覆盖、备份恢复及业务回归。正式 App 原容器、原 WebKit/Keychain 延续和真实未决台账仍是 `UNVERIFIED`。备用设备可以用正式标识的旧版先建立可回退的测试容器，再安装候选。系统整机加密备份可作额外防线，单 App 所需资料的恢复能力以实测为准。[Apple 加密备份](https://support.apple.com/en-us/108353)
5. 签名异动、备份不可读、无法恢复必需资料、首次启动失败、账号或台账归属变化、代理放行异常时立即停止。保留可读证据，停用网络写操作。回退只用已在测试容器演练过的恢复方式和已核验的旧签名包。沿用现有日用安装，正式覆盖另行确认。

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
