# M3-B 首批代理与批次验收

本阶段复用现行 Swift 账号代理配置、Keychain、网络探测和原生 Muse 服务。v4 的 fail-closed 及按账号隔离要求继续生效。旧 Tauri 的连接与远端解析证据仅作为对照，当前 Swift 应独立核验。参见 [v4 代理设计](<../叠号 iOS 借鉴 BotArk 优化设计规划 v4.md#24-代理每账号代理完全可行v2-错误纠正>)、[有效产品规格](../development/product-spec.md)及 [功能矩阵](../development/feature-matrix.md)。

未签名独立 arm64 候选为 `4c23d287a8769ffa79b83c2808a18f564a43ecf8`，清单 v3。设备作业核对包体 Git SHA 和独立 Bundle ID，并生成 IPA 的 SHA-256 文件。该 SHA 的模拟器通过核心 XCTest、批次界面回归及 Swift 生成的三种 ZIP 解析。设备侧载签名保持 UNVERIFIED。[下载 IPA 和校验文件](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46710140233/artifacts/15521666043) · [Swift CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46710140233)

## 独立预览真机回执（2026-12-02）

仓库解析器使用 `--require-sha` 校验了一份私有交接的批次 ZIP。导出、7 个独立运行和 73 条事件均匹配上述 SHA。共 36 条用例结果，7 个计划场景均已记录。

| 场景 | 真机记录 |
| --- | --- |
| 运行中取消 | 本机哨兵实际启动并记录一次事件，随后返回 `CANCELLED/cancellation`。下游未启动，同样取消。 |
| 强退恢复 | 按操作者报告强退并重启后，导出保留原批次中的中断运行。已启动哨兵为 `UNVERIFIED/interruption`，未启动下游为 `CANCELLED/interruption`。仅有一次哨兵启动和一次哨兵记录，批次未显示重放。中断运行缺终态事件，也未包含新进程启动事件。 |
| 清理失败与隔离 | 受控清理失败为 `FAIL/cleanup`，同资源用例未启动并被该清理项明确阻断，两个独立 Cookie 用例均通过。 |
| 定向重测 | `retestOf` 指向实际隔离运行。只纳入必要前置、失败的清理项和同资源受影响项，得到预期的 PASS、FAIL、BLOCKED，独立 Cookie 用例未重跑。 |
| HTTP、HTTPS、SOCKS5 | 三组均在 `proxyBinding/operationFailed` 返回 `BLOCKED/prerequisite`。三组的原生出口、WebKit 出口、DNS 和 Muse 账号门禁均未启动，额度和网关亦未启动。仅独立的本机非法配置拒绝在三组通过。 |

M2 的上述本机演练及批次交接记为 `DEVICE_VERIFIED`，范围限该独立预览和本机哨兵。M3-B 的本机绑定门禁、依赖阻断与非法配置拒绝有真机证据，三种代理的真实出口仍为 `UNVERIFIED`。当前通用错误码无法区分缺少或禁用绑定、协议不匹配、配置读解失败、凭据不可用等原因。DNS、请求后的 fail-closed、正式同容器及真实远端副作用操作仍各自待验。

## 代理绑定修订候选

`79dbccfabe21f50144af7fdea72c232a568b9077`（清单 v4）验证正式保存的代理池条目、三种协议的保存与本机读回、绑定原因分类及 Swift ZIP 解析。设备作业核对了包内 Git SHA 并生成 IPA SHA-256 文件。该独立预览版等待三种代理的原生和 WebKit 真实出口回执。[下载未签名 IPA 和校验文件](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46723401015/artifacts/15528621120) · [Swift CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46723401015)

### 绑定修订版真机回执（2026-12-02）

私交批次 ZIP 的导出、5 个独立运行和 75 条结构化事件均通过精确 SHA 校验。20 条用例结果齐全。5 个计划场景均有记录，代理场景只有 SOCKS5。

| 协议 | 绑定与连通性 | 原生与 WebKit 实际出口 |
| --- | --- | --- |
| SOCKS5 | 账号代理绑定 `PASS`。经绑定配置的原生 HTTPS 可达阶段成功。Muse 账号前置、原生额度，以及已授权的 VM 租约、网关令牌、Noise 和 Ping 均通过。 | 原生和 WebKit 均为 `UNVERIFIED/evidenceMissing`。未填独立预期出口 IP，原生仅探测可达性，WebKit 的出口请求未发起。 |
| HTTP / HTTPS | 本批未纳入。 | 无本轮记录，实际出口继续 `UNVERIFIED`。 |

`DEVICE_VERIFIED` 适用于该独立预览构建这一次 SOCKS5 绑定及已记录的业务和可达性阶段。DNS 和网络故障后的 fail-closed 缺独立观测，保持 `UNVERIFIED`。侧载签名及同容器版本仍按各自门禁验收。

### HTTP、HTTPS、SOCKS5 分批复验

三份私交 ZIP 分别包含一个代理协议和四个引擎场景。仓库解析器通过精确 SHA 校验，共 3 个独立批次、15 个运行、231 条事件和 60 条用例结果，均匹配独立预览构建 `79dbccfabe21f50144af7fdea72c232a568b9077`（清单 v4）。

| 协议 | 绑定 | 原生出口 | WebKit 出口 |
| --- | --- | --- | --- |
| HTTP | PASS | PASS，匹配本轮填写的预期出口 | PASS，匹配本轮填写的预期出口 |
| HTTPS | PASS | FAIL，`proxyExit/observationRejected` | FAIL，`proxyWebExit/observationRejected` |
| SOCKS5 | PASS | PASS，匹配本轮填写的预期出口 | PASS，匹配本轮填写的预期出口 |

三组原生服务 HTTPS 可达阶段、Muse 原生额度和授权网关检查均通过。HTTPS 两条探测分别观察到了与输入预期不一致的结果。脱敏记录无法判断两个实际出口是否相同、是否为直连、预期值是否有误或节点出口是否变化。HTTPS 待查，DNS 泄漏及代理故障后的 fail-closed 继续 `UNVERIFIED`。本轮 WebKit 出口结果对应无账号登录态的临时 WebKit 数据槽。

### HTTPS 单独复验

同一独立预览构建 `79dbccfabe21f50144af7fdea72c232a568b9077` 的新批次通过仓库解析器 SHA 校验，包含 5 个运行、75 条事件和 20 条用例结果。HTTPS 绑定及原生 HTTPS 可达均通过。原生 `proxyExit` 与临时无登录态 WebKit `proxyWebExit` 两次比对均为 PASS，各自匹配本轮填写的预期出口。上一次不匹配保留在分批复验历史中，原因仍未确定。

本批 Muse 原生额度通过。授权网关检查的 VM 租约和网关令牌阶段成功，随后在 `noiseHandshake/requestTimedOut` 失败，批次中无 Ping 事件。网关超时根因、DNS 及网络故障后的 fail-closed 仍为 `UNVERIFIED`。

## 一次配置和授权

代理池保存可选条目，账号绑定保存实际出站路由。先为每个已获授权的非主力账号打开「账号详情 → 账号代理」，选择池条目并点「应用」，或保存手工配置。返回「代理与批次验收」，在「查看账号代理绑定状态」检查每个账号的绑定。协议选择栏只列出匹配该协议并且可在本机构建代理配置的账号。构建配置时可以核对 Keychain 口令能否读取，认证结果仍由实际连接决定。

在独立预览 App 中打开「管理 → 开发者验收 → 代理与批次验收」。为可用的 HTTP、HTTPS、SOCKS5 各选择一个已经配置好、获准使用的非主力测试账号。缺少的协议留为「跳过」。只有在知道对应代理的独立预期出口且它与直连出口可区别时，才填写出口 IP。该值只用于设备内存比对。批次确认会说明向服务发 HTTPS 请求、向既有出口探测服务发请求，以及 Muse 额度查询。若选择一个 Muse 网关场景，另授权最多一次 VM 分配请求与一次 Ping。

「运行批次验收」连续执行适用场景。结果应按独立 run ID 记录。清理失败演练会隔离同一虚拟资源，独立正式 Cookie 用例继续。定向重测只带入失败路径、受影响用例及其必要依赖。两项演练故意保留预期的 FAIL/BLOCKED，不能按全绿判定。

在同一历史批次中点「演练运行中取消」。等屏幕提示本机演练已启动，再点「取消当前运行」。随后点「演练强退与恢复」，等提示后强退并重开 App，回到同一批次。哨兵只写本机诊断事件，不触碰账号、网络或发送台账。强退后已启动的项预期 UNVERIFIED/interruption，未启动的依赖项预期 CANCELLED/interruption，原 run ID 不变，哨兵事件应只有一条。不要重新授权或重跑该演练来代替恢复证据。

回到批次点「导出整个批次 ZIP」，通过私有路径交付一个文件。解析使用：

```sh
python scripts/parse-diagnostics.py REPORT.zip --require-sha COMMIT_SHA
```

## 绑定阻断原因码

| 原因码 | 本机证据 |
| --- | --- |
| `proxyAccountStoreUnreadable` / `proxyAccountUnavailable` | 无法读取账号库，或该服务的账号找不到、不可用、正在清理。 |
| `proxyBindingMissing` / `proxyBindingDisabled` | 缺少绑定，或保存的有效代理配置已停用。 |
| `proxyBindingInvalid` / `proxyProtocolMismatch` | 配置不符合正式会话路由格式，或账号所绑定的协议与所选验收场景不一致。 |
| `proxyCredentialUnavailable` / `proxyConfigurationUnsupported` | 认证凭据无法读取，或系统代理配置无法构建。 |

原因码将新报告的绑定失败定位到本机阶段。原 `4c23d28` 回执只有 `operationFailed`，仍按当时的证据范围解释。真实出口结论仍依据原生与 WebKit 对独立预期出口的比对。DNS 和失败后无直连回退继续要求独立观测。

## 结论范围

| 检查 | 首批证据 |
| --- | --- |
| 绑定和凭据 | 正式账号文件与 Keychain 能构建选定协议的代理路由，错误协议或不可用凭据阻断下游。独立账号组配置和重启后持久化匹配仍需单独设备证据。 |
| 原生 HTTPS、额度及 WSS | 正式 HTTPS 探测和可选独立出口呼应。Muse 的额度和经额外授权的网关用正式客户端，创建客户端前复查选定绑定。内部成功与出口证据分别记录，第三方出口回执只覆盖相应探测请求。 |
| WebKit 出口 | 实际 WebKit 非持久数据槽使用正式代理应用器，不带账号登录内容，独立比对 HTTPS 观察到的出口。正式账号 WebView、登录弹窗和网页额度回退还需各自取证。 |
| DNS 与断网 fail-closed | DNS 保持 UNVERIFIED。错误密码和节点失效必须有可控代理、独立目标或解析日志，且需要区分观察窗口内的直连、代理及替代代理。单次失败或本地拒绝非法配置不能证明无泄漏。 |
| 切换与账号隔离 | 此批按选定账号和协议独立运行，原生和 WebKit 检查结束前复查绑定。切换前已建立连接的退出和多账号实际独立出口仍需专门证据。 |

批次 ZIP 包含允许列表式索引和各场景的原有 v2 验收 ZIP。记录计划、场景、授权用例 ID 与结果，未执行场景明确列出。账号、代理 URI、用户名、密码和原始出口 IP 均不写入报告。批次取消或 App 回收后保留已经保存的运行，后续请求不会自动开始。
