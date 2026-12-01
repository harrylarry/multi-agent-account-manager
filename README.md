# 叠号（Multi-Agent Account Manager）

[![LINUX DO](https://img.shields.io/badge/Community-LINUX%20DO-0064e0?style=flat-square)](https://linux.do/)

叠号用于在 iPhone 上隔离和切换 Muse、Hark 多账号。当前公开版使用原生 Swift 宿主与按账号隔离的 WKWebView。

本仓库是 [ldjx7/multi-agent-account-manager](https://github.com/ldjx7/multi-agent-account-manager) 的 iPhone 移植 fork。0.2.1 使用原应用标识，覆盖升级后的资料续用按当前验收指南逐项验证。macOS、Windows 和 Android 安装包请从[上游 Releases](https://github.com/ldjx7/multi-agent-account-manager/releases)下载，系统要求和安装步骤以上游说明为准。

## 下载与安装

| 用途 | 下载或状态 |
| --- | --- |
| 公开 iPhone 版本 | 从[本仓库 Releases](https://github.com/harrylarry/multi-agent-account-manager/releases/latest)下载。Swift 0.2.1 需 iOS 26.0；[Tauri iOS 0.1.21](https://github.com/harrylarry/multi-agent-account-manager/releases/tag/ios-v0.1.21) 需 iOS 17.0。 |
| Swift 同容器覆盖复测 | [PR #39](https://github.com/harrylarry/multi-agent-account-manager/pull/39) 已合入。正式版按 [当前真机指南](docs/acceptance/swift-iphone-current.md) 回填。 |

1. 从公开 Release 下载未签名 IPA，按侧载工具的说明签名后安装。最低系统以对应 IPA 为准。
2. 覆盖前先备份，用非主力账号验证。保留旧 App，沿用原侧载签名身份、Team、已安装的 App ID（仓库包的 Bundle ID 为 `com.ldjx.accountmanager`）及钥匙串访问组后覆盖安装。Swift 的同容器数据续用仍需按验收步骤验证。
3. CI 产物供指定提交的复测使用，下载链接可能过期。普通安装入口是[本仓库 Releases](https://github.com/harrylarry/multi-agent-account-manager/releases)，真机复测请核对[当前指南](docs/acceptance/swift-iphone-current.md)中的构建与场景。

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

- [当前开发进度](docs/development/current-progress.md)、[产品规格](docs/development/product-spec.md)、[技术架构](docs/development/architecture.md)和[功能迁移矩阵](docs/development/feature-matrix.md)记录正式路线。版本历史见 [CHANGELOG](CHANGELOG.md)。
- 真机结果分别回填 [#41 同签名覆盖](https://github.com/harrylarry/multi-agent-account-manager/issues/41)、[#42 刷新及状态](https://github.com/harrylarry/multi-agent-account-manager/issues/42)、[#43 发送及审批](https://github.com/harrylarry/multi-agent-account-manager/issues/43)。[历史档案](docs/development/archive/index.md)保留 Tauri、Spike、独立 Swift 原型和原始设计。
- [AGENTS.md](AGENTS.md)规定开发接续与发布门禁，[全仓审计](docs/development/repository-audit.md)提供取证索引。

### 构建与发版

- **Swift iOS 发布入口**。合入后在最终 `main` 提交手动运行 [Swift manager and original comparison](.github/workflows/swift-host.yml)。确认运行的 SHA 对应待打的 `ios-v*` 标签。使用 `diehao-swift-release-unsigned` 中的未签名 IPA、SHA-256 校验文件和配套 `latest.json`。公开 Release 设为 Latest 之前，核对标签、版本、构建号、包标识与三个附件。应用内更新读取 [Latest 清单](https://github.com/harrylarry/multi-agent-account-manager/releases/latest/download/latest.json)。
- **对照构建**。[Tauri iOS 工作流](.github/workflows/ios.yml)产出旧版对照包 `ios-unsigned-ipa`，[T1 工作流](.github/workflows/swift-ios.yml)产出独立原型，`v*` 标签用于[跨平台安装包工作流](.github/workflows/release.yml)。Swift 同容器包使用 Apple Silicon、Xcode 26 和 XcodeGen，步骤见 [Swift 真机验收指南](docs/acceptance/swift-iphone-current.md)。

## 社区与开源协议

本项目已加入并致谢 [LINUX DO](https://linux.do/) 开源社区。

本项目基于 [Apache-2.0](LICENSE) 协议开源。
