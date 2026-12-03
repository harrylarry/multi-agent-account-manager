# 双代隔离迁移验收

本批使用 `com.ldjx.accountmanager.migration-test`。旧代为 Build 2 / `6fef305`，候选为 Build 3 / `0db9174` / 清单 v11。日用 App 的 Bundle ID 为 `com.ldjx.accountmanager`。全程保留日用安装及资料，只在测试 App 中使用合成资料。

已重新下载原交接工件并核对 GitHub ZIP 的 SHA‑256、两份 IPA 各自的 SHA‑256、包标识、源提交、构建号以及未签名 arm64 iPhoneOS Mach‑O。两份 IPA 均来自已交付的工件。Build 2 未嵌入验收清单版本，Build 3 为清单 v11。[原交接工件](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46976187168/artifacts/15656477840)

## 安装前完成签名预检

1. 在 `baseline`、`candidate` 目录分别核对 IPA 与旁边的 `.sha256`。使用同一签名流程签两代，保留隔离 Bundle ID。在本机检查两份描述文件的有效期和测试设备适用性。
2. 在 Mac 上解出签名后的两份 `.app`，再取得当初安装日用 App 的已签名 `.app`。在本目录运行 `bash check-isolated-migration-signatures.sh '<旧代 .app>' '<新代 .app>' '<日用 .app>'`。脚本核对两代构建、验证三个包的签名，并比较有效的 Keychain 和 App Groups。
3. Windows 签名工具若支持独立验证签名并导出**有效签名权限**，在本机核对两代包标识、构建号和 Git SHA，再运行 `python compare-apple-app-identity.py old.plist new.plist --isolated-bundle com.ldjx.accountmanager.migration-test --formal-reference daily.plist`。如果只拿到描述文件中的授权范围或缺任一签名证据，保留 `UNVERIFIED`。
4. 仅在预检 `PASS` 后继续。需要回传的内容仅是两代构建、签名方式、`PASS` / `FAIL` / `UNVERIFIED` 和脱敏差异类别。签名材料、权限 plist 和备份口令留在本机。

预检依赖三个 App 实际签入的具体标识和访问组。含通配符的团队、应用标识或访问组无法证明这些 App 的实际隔离，结果保持 `UNVERIFIED`。沿用已下载的双代 IPA 时，可以只更新本目录中的权限比较脚本。

## 一轮验收

1. 安装隔离 Build 2。在测试 App 建立明显的合成账号、分组和时区。导出加密备份，使用恢复预览核对资料可读，无需加入真实 Cookie 或代理凭据。
2. 保留已安装的 Build 2，直接覆盖为隔离 Build 3。先确认合成账号、分组和时区完整，再完全退出并打开一次。可在隔离 App 中用刚才的合成备份演练恢复，先预览并核对范围，再确认恢复并读回。遇资料缺失时先停止并保留现状及备份。
3. 在 Build 3 打开「设置 → 开发者验收 → 代理与批次验收」。代理、网关、Hark 和 Muse 全部跳过，点「运行批次验收」。本批会执行内置的本地台账、只读匹配、备份编解码、账号归属和隔离重测。隔离演练含预期的故障和阻断，由解析器判定。完成后点「导出整个批次 ZIP」，通过私有附件交接一次，并告知覆盖保留和备份读回结果。

若签名失败、覆盖变成第二个安装或备份无法读回，停止该步骤，保留隔离 App 和加密备份作为证据。日用 App 仍保留原样。

双代模拟器覆盖在 `44c5d25` 通过。该验证树相对交付候选 `0db9174` 只有测试和 CI 变更。备份恢复另有 XCTest 证据。签名及真机结果需按实际安装的两代构建和测试容器记录，日用 App 原容器覆盖、原 Keychain、原 WebKit 状态和原发送台账继续为 `UNVERIFIED`。[模拟器覆盖](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46933302911/job/143647952388) · [候选 Swift 回归](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46923437229/job/143611319122)
