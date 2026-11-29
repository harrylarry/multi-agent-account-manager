# 叠号（Multi-Agent Account Manager）

[![LINUX DO](https://img.shields.io/badge/Community-LINUX%20DO-0064e0?style=flat-square)](https://linux.do/)

叠号用于在 iPhone 上隔离和切换 Muse、Hark 多账号。正在迁移到原生 Swift 宿主，目标是保留原 App 的账号与会话数据。

本仓库是 [ldjx7/multi-agent-account-manager](https://github.com/ldjx7/multi-agent-account-manager) 的 iPhone 移植 fork。已发布的 iOS App 使用 Tauri 和 WKWebView，为各账号使用独立的 WebKit 数据存储。macOS、Windows 和 Android 安装包请从[上游 Releases](https://github.com/ldjx7/multi-agent-account-manager/releases)下载，系统要求和安装步骤以上游说明为准。

## 下载与安装

| 用途 | 下载或状态 |
| --- | --- |
| 公开 iPhone 版本 | 从[本仓库 Releases](https://github.com/harrylarry/multi-agent-account-manager/releases/latest)下载。Swift 0.2.1 需 iOS 26.0；[Tauri iOS 0.1.21](https://github.com/harrylarry/multi-agent-account-manager/releases/tag/ios-v0.1.21) 需 iOS 17.0。 |
| Tauri 主线开发记录 | 0.1.26 已通过 [PR #16](https://github.com/harrylarry/multi-agent-account-manager/pull/16) 合入，已产生 [iOS 26.0+ 的 CI 构建](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46003223632)，未发布对应的 GitHub Release。默认分支后续的 0.2.0 配置来自 T1 并行原型；对应的 [Tauri 主线构建](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46131515918) 也属于 CI。 |
| Swift 同容器覆盖复测 | [PR #39](https://github.com/harrylarry/multi-agent-account-manager/pull/39) 集成 Swift 迁移与刷新修复。[Issue #38](https://github.com/harrylarry/multi-agent-account-manager/issues/38) 汇总候选、CI 和剩余真机项目。 |

1. 从公开 Release 下载未签名 IPA，按侧载工具的说明签名后安装。最低系统以对应 IPA 为准。
2. 覆盖前先备份，用非主力账号验证。保留旧 App，沿用原侧载签名身份、Team、已安装的 App ID（仓库包的 Bundle ID 为 `com.ldjx.accountmanager`）及钥匙串访问组后覆盖安装。Swift 的同容器数据续用仍需按验收步骤验证。
3. CI 产物供指定提交的复测使用，下载链接可能过期。普通安装入口是[本仓库 Releases](https://github.com/harrylarry/multi-agent-account-manager/releases)，真机复测请以 [Issue #38](https://github.com/harrylarry/multi-agent-account-manager/issues/38) 的候选为准。

<details>
<summary>上游桌面与 Android 的历史界面截图</summary>

### macOS

<p align="center">
  <img src="docs/screenshots/macos-muse.png" alt="macOS Muse 多账号管理与额度同步" width="49%" />
  <img src="docs/screenshots/macos-hark.png" alt="macOS Hark 账号与双上限额度" width="49%" />
</p>

### Windows

<p align="center">
  <img src="docs/screenshots/windows-muse.png" alt="Windows Muse 多账号管理与额度同步" width="49%" />
  <img src="docs/screenshots/windows-hark.png" alt="Windows Hark 账号与双上限额度" width="49%" />
</p>

### Android

<p align="center">
  <img src="docs/screenshots/android-muse-accounts.png" alt="Android Muse 多账号与额度" width="210" />
  <img src="docs/screenshots/android-hark-accounts.png" alt="Android Hark 账号与双上限额度" width="210" />
  <img src="docs/screenshots/android-muse-chat.png" alt="Android 独立会话隔离界面" width="210" />
  <img src="docs/screenshots/android-update-modal.png" alt="Android 应用内检查更新" width="210" />
</p>

</details>

## 开发与验收

- [当前开发进度](docs/development/current-progress.md)汇总公开发布、主线和验证候选。版本历史见 [CHANGELOG](CHANGELOG.md)。
- [Issue #38](https://github.com/harrylarry/multi-agent-account-manager/issues/38) 汇总迁移验收，[PR #39](https://github.com/harrylarry/multi-agent-account-manager/pull/39) 承载迁移实现。设备步骤见 [Swift 覆盖验收指南](docs/acceptance/swift-host-parity.md)。[旧 Tauri／Spike 验收](docs/acceptance/iphone-acceptance.md)与[独立 Swift 原型台账](docs/acceptance/swift-parity-ledger.md)保留历史证据。
- [AGENTS.md](AGENTS.md)记录开发协作、测试入口和安全门禁。[开发决策](docs/开发决策记录.md)记录现行裁决。[产品设计 v4](<docs/叠号 iOS 借鉴 BotArk 优化设计规划 v4.md>)、[开发计划 v2.1](docs/叠号开发计划-严谨执行版-v2.1-2026-11-23.md)与[执行计划 v2.2](docs/development/development-plan-v2.2.md)保留原设计及历史评估。

### 构建与发版

- **Swift iOS 首发入口**。合入后在最终 `main` 提交手动运行 [Swift manager and original comparison](.github/workflows/swift-host.yml)。确认运行的 SHA 对应待打的 `ios-v*` 标签。使用 `diehao-swift-release-unsigned` 中的未签名 IPA、SHA-256 校验文件和配套 `latest.json`。公开 Release 设为 Latest 之前，核对标签、版本、构建号、包标识与三个附件。应用内更新读取 [Latest 清单](https://github.com/harrylarry/multi-agent-account-manager/releases/latest/download/latest.json)。
- **对照构建**。[Tauri iOS 工作流](.github/workflows/ios.yml)产出旧版对照包 `ios-unsigned-ipa`，[T1 工作流](.github/workflows/swift-ios.yml)产出独立原型，`v*` 标签用于[跨平台安装包工作流](.github/workflows/release.yml)。Swift 同容器包使用 Apple Silicon、Xcode 26 和 XcodeGen，步骤见 [Swift 覆盖验收指南](docs/acceptance/swift-host-parity.md)。

## 社区与开源协议

本项目已加入并致谢 [LINUX DO](https://linux.do/) 开源社区。

本项目基于 [Apache-2.0](LICENSE) 协议开源。
