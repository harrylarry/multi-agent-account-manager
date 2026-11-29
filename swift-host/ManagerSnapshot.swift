import Foundation

struct ManagerSnapshot {
    // Matches Tauri's original iOS app_data_dir. Side-by-side installs have separate sandboxes.
    private static let originalIdentifier = "com.ldjx.accountmanager"
    static let accountFile = URL.applicationSupportDirectory
        .appending(path: originalIdentifier, directoryHint: .isDirectory)
        .appending(path: "accounts.json", directoryHint: .notDirectory)

    private(set) var payload: [String: Any]

    var providers: Set<String> {
        Set((payload["providers"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String })
    }

    mutating func selectProvider(_ id: String) { payload["selectedProviderId"] = id }
    mutating func setNotice(_ notice: String?) { payload["notice"] = notice as Any? ?? NSNull() }
    mutating func setModalActive(_ active: Bool) { payload["modalActive"] = active }

    mutating func restoreTransientState(from previous: Self) {
        for key in ["selectedProviderId", "modalActive", "activeAccount", "switchingAccount", "notice"] {
            payload[key] = previous.payload[key]
        }
    }

    mutating func setSession(_ spec: IosAccountSessionSpec?, committed: Bool = false, notice: String? = nil) {
        let key: [String: String]? = spec.map { ["providerId": $0.providerId, "uuid": $0.uuid] }
        payload["activeAccount"] = committed ? key as Any? ?? NSNull() : NSNull()
        payload["switchingAccount"] = committed ? NSNull() : key as Any? ?? NSNull()
        payload["notice"] = notice as Any? ?? NSNull()
    }

    init(payload: [String: Any]) { self.payload = payload }

    static func load(from file: URL) throws -> Self {
        try Self(payload: ManagerAccountFile.load(file).snapshot())
    }

    @discardableResult
    static func editFile<T>(_ url: URL, _ mutation: (inout ManagerAccountFile) throws -> T) throws -> T {
        try withoutActuallyEscaping(mutation) { mutation in
            var value: T?
            let transaction = FileTransaction {
                var file = try ManagerAccountFile.load(url)
                let previousDocument = NSDictionary(dictionary: file.document)
                let previousAccounts = NSArray(array: file.accounts)
                value = try mutation(&file)
                if !previousDocument.isEqual(to: file.document) || !previousAccounts.isEqual(to: file.accounts) {
                    try file.save(url)
                }
            }
            let context = Unmanaged.passUnretained(transaction).toOpaque()
            guard diehao_with_account_write_lock(context, { context in
                guard let context else { return }
                let transaction = Unmanaged<FileTransaction>.fromOpaque(context).takeUnretainedValue()
                transaction.result = Result { try transaction.update() }
            }) else { throw SessionError(message: "账号资料写入不可用。") }
            try transaction.result?.get()
            guard let value else { throw SessionError(message: "账号资料写入没有返回结果。") }
            return value
        }
    }

    private final class FileTransaction {
        let update: () throws -> Void
        var result: Result<Void, Error>?

        init(update: @escaping () throws -> Void) { self.update = update }
    }

    static func session(_ request: [String: Any], file: URL) throws -> [String: Any] {
        try call(request, file: file) { diehao_manager_session($0, $1) }
    }

    static func query(
        _ request: [String: Any], cookies: [[String]], file: URL, cancellation: QueryCancellation
    ) throws -> [String: Any] {
        var bytes = try JSONEncoder().encode(cookies)
        bytes.append(0)
        defer { bytes.resetBytes(in: bytes.startIndex..<bytes.endIndex) }
        return try bytes.withUnsafeBytes { buffer in
            guard let pointer = buffer.bindMemory(to: CChar.self).baseAddress else {
                throw SessionError(message: "账号登录态不可用。")
            }
            let context = Unmanaged.passUnretained(cancellation).toOpaque()
            return try call(request, file: file) { path, input in
                diehao_manager_query(path, input, pointer, context) { context in
                    guard let context else { return true }
                    return Unmanaged<QueryCancellation>.fromOpaque(context).takeUnretainedValue().isCancelled
                }
            }
        }
    }

    private static func call(
        _ request: [String: Any], file: URL,
        invoke: (UnsafePointer<CChar>, UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?
    ) throws -> [String: Any] {
        let input = try JSONSerialization.data(withJSONObject: request)
        let json = String(decoding: input, as: UTF8.self)
        guard let bytes = file.path.withCString({ path in
            json.withCString { invoke(path, $0) }
        }) else { throw SessionError(message: "原版会话服务暂不可用。") }
        defer { diehao_manager_snapshot_free(bytes) }
        let response = try JSONSerialization.jsonObject(with: Data(String(cString: bytes).utf8)) as? [String: Any]
        if let error = response?["error"] as? String { throw SessionError(message: error) }
        guard let value = response?["value"] as? [String: Any] else {
            throw SessionError(message: "无法读取原版会话响应。")
        }
        return value
    }
}

struct SessionError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}


final class QueryCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}
