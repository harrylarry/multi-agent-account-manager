# 早期 Swift 宿主的 Rust 桥接

此目录和上级 `ManagerBridge.h` 保留早期迁移阶段的源码，便于追溯原格式和行为。当前 Swift App 与 `original-manager-regression` 都直接调用 Swift 服务，Xcode 工程和现行 CI 不构建或链接此 crate。当前 Tauri 基准单独从 `src-tauri` 构建。修改 Swift App 的业务逻辑时，从 `swift-host/project.yml` 列出的 Swift 文件入手。
