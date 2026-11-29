# 叠号（Multi-Agent Account Manager）

[![LINUX DO](https://img.shields.io/badge/Community-LINUX%20DO-0064e0?style=flat-square)](https://linux.do/)

叠号用于在 iPhone 上隔离和切换 Muse、Hark 多账号。正在迁移到原生 Swift 宿主，目标是保留原 App 的账号与会话数据。

本仓库是 [ldjx7/multi-agent-account-manager](https://github.com/ldjx7/multi-agent-account-manager) 的 iPhone 移植 fork。已发布的 iOS App 使用 Tauri 和 WKWebView，为各账号使用独立的 WebKit 数据存储。macOS、Windows 和 Android 安装包请从[上游 Releases](https://github.com/ldjx7/multi-agent-account-manager/releases)下载，系统要求和安装步骤以上游说明为准。

## 下载与安装

| 用途 | 下载或状态 |
| --- | --- |
| 公开 iPhone 版本 | [Tauri iOS 0.1.21](https://github.com/harrylarry/multi-agent-account-manager/releases/tag/ios-v0.1.21)，[未签名 IPA](https://github.com/harrylarry/multi-agent-account-manager/releases/download/ios-v0.1.21/account-manager-ios-unsigned.ipa)，最低 iOS 17.0。 |
| Tauri 主线开发记录 | 0.1.26 已通过 [PR #16](https://github.com/harrylarry/multi-agent-account-manager/pull/16) 合入，已产生 [iOS 26.0+ 的 CI 构建](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46003223632)，未发布对应的 GitHub Release。默认分支后续的 0.2.0 配置来自 T1 并行原型；对应的 [Tauri 主线构建](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46131515918) 也属于 CI。 |
| Swift 同容器覆盖复测 | [PR #39](https://github.com/harrylarry/multi-agent-account-manager/pull/39) 仍为草稿。[Issue #38](https://github.com/harrylarry/multi-agent-account-manager/issues/38) 汇总候选 SHA、CI、IPA 校验值及真机项目。同签名覆盖仍待复测。 |

1. 从公开 Release 下载未签名 IPA，按侧载工具的说明签名后安装。最低系统以对应 IPA 为准。
2. 更新既有安装需沿用原签名身份与 Bundle ID。覆盖前先备份测试资料。Swift 的同容器数据续用仍需按验收步骤验证。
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
- [Issue #38](https://github.com/harrylarry/multi-agent-account-manager/issues/38) 是当前验收入口，[PR #39](https://github.com/harrylarry/multi-agent-account-manager/pull/39) 承载迁移实现。设备步骤见 [Swift 覆盖验收指南](https://github.com/harrylarry/multi-agent-account-manager/blob/1e2e7fb0de7aa260432c10beb212fe9212c3600f/docs/acceptance/swift-host-parity.md)。[旧 Tauri／Spike 验收](docs/acceptance/iphone-acceptance.md)与[独立 Swift 原型台账](docs/acceptance/swift-parity-ledger.md)保留历史证据。
- [AGENTS.md](AGENTS.md)记录开发协作、测试入口和安全门禁。[开发决策](docs/开发决策记录.md)记录现行裁决。[产品设计 v4](<docs/叠号 iOS 借鉴 BotArk 优化设计规划 v4.md>)、[开发计划 v2.1](docs/叠号开发计划-严谨执行版-v2.1-2026-11-23.md)与[执行计划 v2.2](docs/development/development-plan-v2.2.md)保留原设计及历史评估。

### 构建与发版

- **默认分支 Tauri iOS 构建**。使用 Node.js 22、Rust 和 macOS Xcode 26.3。运行 `npm ci`、`npm test` 和 `npm run build` 做前端与脚本校验。iOS SDK 构建使用 [Tauri iOS 工作流](.github/workflows/ios.yml)，可在 `main` 手动运行，产物为 `ios-unsigned-ipa`。
- **Swift 迁移候选**。使用 [PR #39](https://github.com/harrylarry/multi-agent-account-manager/pull/39) 的 `swift-host`、Apple Silicon、Xcode 26 和 XcodeGen，命令和覆盖包要求见 [Swift 覆盖验收指南](https://github.com/harrylarry/multi-agent-account-manager/blob/1e2e7fb0de7aa260432c10beb212fe9212c3600f/docs/acceptance/swift-host-parity.md)。默认分支的 [T1 工作流](.github/workflows/swift-ios.yml)面向旧独立原型。
- **公开 iOS 发布**。既有发布使用 `ios-v*` 标签及 GitHub Release，包含未签名 IPA 和 `latest.json`。CI 产物不会自动成为 Release。维护者在发布获授权后再核对源码版本、签名与更新清单。`v*` 标签用于[安装包工作流](.github/workflows/release.yml)，iOS 单独发布沿用 `ios-v*`。

## 社区与开源协议

本项目已加入并致谢 [LINUX DO](https://linux.do/) 开源社区。

本项目基于 [Apache-2.0](LICENSE) 协议开源。
