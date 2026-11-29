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

    private static let writeLock = NSLock()

    @discardableResult
    static func editFile<T>(_ url: URL, _ mutation: (inout ManagerAccountFile) throws -> T) throws -> T {
        try writeLock.withLock {
            var file = try ManagerAccountFile.load(url)
            let previousDocument = NSDictionary(dictionary: file.document)
            let previousAccounts = NSArray(array: file.accounts)
            let value = try mutation(&file)
            if !previousDocument.isEqual(to: file.document) || !previousAccounts.isEqual(to: file.accounts) {
                try file.save(url)
            }
            return value
        }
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
