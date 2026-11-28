# 原版叠号迁移验收

基准是原 Tauri 日常版 0.1.26，提交 0bd4341537516826ee957cf50bf69710e03572bc。新分支从这个提交开始。保留两套构建入口，逐项核对原包与 Swift 包。

## 本轮范围

Swift 管理应用生命周期、管理页 WebView、本地资源和消息桥。界面沿用同一份原版 HTML、TypeScript、CSS 及图标，UIKit Liquid Glass 控件由原 Swift 文件同时供两个宿主编译。账号列表和会话入口复用原 Rust 的 provider 定义、账号文件解析、UUID 冲突检测、身份元数据处理和原子写入。Tauri 构建继续走原有消息通道。

本轮是宿主与管理页的预览。完整会话和原版后端服务接线仍在迁移。预览使用独立安装标识。它读取自己容器里的原格式文件，因此留待使用原签名身份的覆盖升级验证账号续用。

- 管理页使用原 Tauri 的本地来源和 WebKit 默认持久数据槽。Muse/Hark 账号仍使用原 UUID 专属数据槽。模拟器直接读写管理页的 localStorage 并重启验证，原安装的既有缓存续用留待同签名覆盖升级验证。
- 停驻页面的任务完成事件更新原格式未读记录与徽章。更新进度事件已接到原前端监听。前台恢复后会检查停驻页面，原生历史补同步仍待接入。代理池变更与指纹进度的前端监听已经存在，对应服务和事件生产端待迁移。
- 返回管理页会结束全屏控制器，重新打开时创建新的控制器。符合原版停驻条件的 WebView 仍由共用的 RecentAccountPages 复用。切换测试的登录状态来自模拟器专用 Cookie 和合成身份事件。

## 对照表

| 范围 | 对照场景 | 验收证据 |
|---|---|---|
| 管理页外观 | 账号、会话、总览、管理、全局搜索、搜索取消、返回；浅色、深色、键盘和安全区。 | 共用源码，模拟器核对启动与导航；真机视觉对照待验。 |
| 账号清单 | 两个服务，备注、分组、排序、头像、额度与同步状态；旧格式资料、异常文件与 UUID 冲突。 | 此轮用原 Rust 解析只读快照；真实账号升级待验。 |
| 登录与切换 | Muse 和 Hark，原账号资料保存、恢复与切回；弹窗、视频，离开和返回会话。 | Swift 已接入原版会话控制器、同 UUID WebKit 槽和原登录探针。模拟器使用合成 Cookie，官网登录和同签名升级仍需真机。新增时导入 Cookie 或绑定代理池仍待接入。 |
| 会话与发送 | 原会话列表和全局搜索，进入指定会话，发送、回执、超时对账、断线恢复与未读。 | 原服务接线及真机对照待验。 |
| 额度和审批 | 更新入口、降级与来源、待审批和处理，通知及后台切换。 | 原服务接线及真机对照待验。 |
| 代理、Cookie、备份 | 代理池和三协议账号出口、失效阻断、Cookie 回读、备份与迁移、钥匙串归属。 | 原服务接线及真机对照待验。 |
| 其余入口 | 模型指纹、账号排序与删除、检查更新和原有错误回执。 | 按原版逐项核对。 |
| 同容器升级 | 用同一团队签名与原 bundle 标识覆盖安装，核对账号 UUID、Cookie、WebKit DataStore、代理设置和钥匙串。保留可恢复的测试前备份。 | Swift 预览包的容器独立，覆盖升级待验。 |

## 开发验证

每个相关 PR 都运行主 crate 的库测试、原版 Tauri iOS 构建、Swift 宿主模拟器和未签名 Swift 预览 IPA 构建。下载 CI 的 `diehao-swift-preview-unsigned`，校验随附 SHA-256 后按原方式签名侧载。它使用 `com.ldjx.accountmanager.migration-preview`，适用于不同容器的并排对照。

本地用 Apple Silicon Mac、Xcode 26 和 XcodeGen。生成资源和静态库后，可以用 Xcode 打开生成的工程，模拟器与真机各自自动链接对应的库。

```sh
npm ci
npm run build:swift-manager
rustup target add aarch64-apple-ios-sim aarch64-apple-ios
cargo build --locked --release --manifest-path swift-host/core/Cargo.toml --target aarch64-apple-ios-sim
cargo build --locked --release --manifest-path swift-host/core/Cargo.toml --target aarch64-apple-ios
xcodegen generate --spec swift-host/project.yml
open swift-host/DiehaoManager.xcodeproj
```

命令行的模拟器选择、Release 构建和 IPA 打包步骤见 [Swift 宿主 CI](../../.github/workflows/swift-host.yml)。没有安装 iOS 26 模拟器时，工作流会指出缺少的运行时。

## Muse 和 Hark 真机对照

1. 只用非主力账号。分别通过原版「新增账号」选择 Muse 和 Hark，进入官方登录页。Swift 版本复走同样路径，记录服务、登录方式、账号行状态以及认证弹窗关闭后是否回到原账号。
2. 用两个 Muse 测试槽确认一个已登录槽和一个未登录槽可独立打开。切换到 Hark 后切回原 Muse 槽。确认账号归属、页面与登录状态正确。
3. 完全退出并重开 App，再打开三个测试槽。确认已有的两个非主力登录保留，未登录槽仍未登录。原版 iPhone 启动停留在管理页，上次打开的服务保留，页面由用户手动选择。
4. 已获同一签名身份的覆盖升级候选后，用原版的非主力测试资料核对同一 UUID 对应的 DataStore、登录态及代理。独立预览包只验证自身容器内的持久化。记录显示结果，省略 Cookie 和账号凭据。

真机通过之前保持分支为草稿。后续逐项迁入服务调用，每个入口用原版同一场景核对结果与失败回执。
