# PR #51 临时集成验证

验证提交 `684c4a34fd2accef3f3dc7cb6ddf8df4e079b48e` 包含 #51 的 `50b79f4`、M1 实现及 M2 的 `0f77660`。临时树新增的是五个 Swift 修复文件与验证工作流，正式 PR 分支和 main 均保持独立。

启动先读取账号快照并完成诊断 trace，再执行旧房间和台账迁移。快照 trace 的成功只确认账号快照读取结果。迁移异常独立走现有提示及发送台账门禁，台账损坏或不可写时维持阻断。

Xcode 26.3 的 iOS 26.2 Intel 模拟器通过 Swift 核心、旧台账及清理安全用例、启动和旧存储回归、发送回执与只读核对，以及 M2 验收历史回归。arm64 iPhoneOS 编译和嵌入 SHA 检查同样通过。工作流用合成资料，隔离 Bundle ID 为 `com.ldjx.accountmanager.migration-preview`。IPA SHA-256 校验文件随产物提供。

同一集成提交的原版管理页 iOS 26.2 模拟器对照于二次复跑通过。原 PR 的检查状态与该临时提交分别记录。正式同容器签名、真实资料迁移、真实发送和原签名覆盖分别待验证。结合实际 main 提交重新检查增量，再按 #41/#43 的授权和安全前置条件安排设备验收。

[临时集成 CI](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46674337629) · [隔离编译产物](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46674337629/artifacts/15502708250) · [同一集成提交的原版管理页复跑](https://github.com/harrylarry/multi-agent-account-manager/actions/runs/46700652405/job/142832908916)
