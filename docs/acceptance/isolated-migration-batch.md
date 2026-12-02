# 双代隔离迁移验收

本批使用 `com.ldjx.accountmanager.migration-test`。旧代为 Build 2 / `6fef305`，候选为 Build 3 / `0db9174` / 清单 v11。日用 App 的 Bundle ID 为 `com.ldjx.accountmanager`。全程保留日用安装及资料，只在测试 App 中使用合成资料。

## 安装前完成签名预检

1. 在 `baseline`、`candidate` 目录分别核对 IPA 与旁边的 `.sha256`。使用同一签名流程签两代，保留隔离 Bundle ID。在本机检查两份描述文件的有效期和测试设备适用性。
2. 在 Mac 上解出签名后的两份 `.app`，再取得当初安装日用 App 的已签名 `.app`。在本目录运行 `bash check-isolated-migration-signatures.sh '<旧代 .app>' '<新代 .app>' '<日用 .app>'`。脚本核对两代构建、验证三个包的签名，并比较有效的 Keychain 和 App Groups。
3. Windows 签名工具若支持独立验证签名并导出**有效签名权限**，在本机核对两代包标识、构建号和 Git SHA，再运行 `python compare-apple-app-identity.py old.plist new.plist --isolated-bundle com.ldjx.accountmanager.migration-test --formal-reference daily.plist`。如果只拿到描述文件中的授权范围或缺任一签名证据，保留 `UNVERIFIED`。
4. 仅在预检 `PASS` 后继续。需要回传的内容仅是两代构建、签名方式、`PASS` / `FAIL` / `UNVERIFIED` 和脱敏差异类别。签名材料、权限 plist 和备份口令留在本机。

## 一轮验收

1. 安装隔离 Build 2。在测试 App 建立明显的合成账号、分组和时区。导出加密备份，使用恢复预览核对资料可读，无需加入真实 Cookie 或代理凭据。
2. 保留已安装的 Build 2，直接覆盖为隔离 Build 3。启动并执行可用的本地迁移和恢复场景。检查合成账号、分组和时区是否完整，再完全退出并打开一次。只有在隔离 App 中才可练习恢复；先预览，核对范围后确认。
3. 从隔离 Build 3 导出一份批次诊断 ZIP，通过私有附件交接。若签名失败、覆盖变成第二个安装、资料不符或备份无法读回，停止该步骤，保留隔离 App 和加密备份作为证据。无需删除旧资料或碰日用 App。

覆盖模拟器和备份恢复 XCTest 已通过。真机结果只归属于这两个隔离构建及测试容器，日用 App 原容器覆盖、原 Keychain、原 WebKit 状态和原发送台账继续为 `UNVERIFIED`。
