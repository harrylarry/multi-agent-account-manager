import Foundation
import WebKit

@MainActor
final class ManagerSessionCache {
    private struct Entry {
        let items: [[String: Any]]
        let fetchedAt: UInt64
    }

    private static let limit = 4 * 1024 * 1024
    private let url: URL
    private var records: [String: Entry] = [:]
    private var hasNativeFile = false

    init(nextTo accountFile: URL) {
        url = accountFile.deletingLastPathComponent().appending(path: "sessions-cache-v2.json")
        if let data = try? Data(contentsOf: url), data.count <= Self.limit, let entries = Self.decode(data) {
            records = entries
            hasNativeFile = true
        }
    }

    func entries(key: String) -> [[String: Any]] { records[key]?.items ?? [] }

    func removeUnavailable(eligible: Set<String>) {
        let previous = records.count
        records = records.filter { eligible.contains($0.key) }
        if previous != records.count { write() }
    }

    func replace(key: String, items: [[String: Any]]) {
        let items = Self.checkedItems(items, key: key)
        records[key] = Entry(items: items, fetchedAt: UInt64(Date.now.timeIntervalSince1970 * 1_000))
        write()
    }

    func migrateLegacy(eligible: () -> Set<String>) async {
        guard !hasNativeFile else { return }
        let reader = LegacyReader()
        guard let text = await reader.read(), text.utf8.count <= Self.limit,
              let legacy = Self.decode(Data(text.utf8)) else { return }
        let available = eligible()
        for (key, entry) in legacy where records[key] == nil && available.contains(key) {
            records[key] = entry
        }
        write()
    }

    private func write() {
        let rows: [[Any]] = records.keys.sorted().compactMap { key in
            records[key].map { [key, ["items": $0.items, "fetchedAt": $0.fetchedAt]] }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: rows), data.count <= Self.limit else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            hasNativeFile = true
        } catch { /* In-memory rows remain available. */ }
    }

    private static func decode(_ data: Data) -> [String: Entry]? {
        guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[Any]] else { return nil }
        var entries: [String: Entry] = [:]
        for row in rows {
            guard row.count == 2, let key = row[0] as? String,
                  let payload = row[1] as? [String: Any], let items = payload["items"] as? [[String: Any]],
                  let fetchedAt = payload["fetchedAt"] as? UInt64,
                  ["muse:", "hark:"].contains(where: { key.hasPrefix($0) }),
                  UUID(uuidString: String(key.dropFirst(5))) != nil else { continue }
            entries[key.lowercased()] = Entry(items: checkedItems(items, key: key), fetchedAt: fetchedAt)
        }
        return entries
    }

    private static func checkedItems(_ items: [[String: Any]], key: String) -> [[String: Any]] {
        var ids = Set<String>()
        return items.compactMap { row in
            guard let id = row["id"] as? String, let title = row["title"] as? String,
                  (key.hasPrefix("muse:") ? UUID(uuidString: id) != nil : HarkAccountReader.validID(id)),
                  ids.insert(id).inserted else { return nil }
            let updated = row["updatedAtMs"] as? NSNumber
            return ["id": id, "title": title, "pinned": row["pinned"] as? Bool == true,
                    "archived": row["archived"] as? Bool == true, "updatedAtMs": updated as Any? ?? NSNull()]
        }
    }

    @MainActor
    private final class LegacyReader: NSObject, WKURLSchemeHandler, WKNavigationDelegate {
        private let origin = URL(string: "tauri://localhost/.diehao-cache-migration")
        private var response: CheckedContinuation<String?, Never>?

        func read() async -> String? {
            guard let origin else { return nil }
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .default()
            config.setURLSchemeHandler(self, forURLScheme: "tauri")
            let view = WKWebView(frame: .zero, configuration: config)
            view.navigationDelegate = self
            let timer = Task {
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
                finish(nil)
            }
            defer {
                timer.cancel()
                view.stopLoading()
            }
            return await withCheckedContinuation { callback in
                response = callback
                if view.load(URLRequest(url: origin)) == nil { finish(nil) }
            }
        }

        func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
            guard task.request.url == origin, let origin else {
                task.didFailWithError(URLError(.resourceUnavailable))
                return
            }
            let body = Data("<!doctype html><title></title>".utf8)
            task.didReceive(URLResponse(url: origin, mimeType: "text/html", expectedContentLength: body.count, textEncodingName: "utf-8"))
            task.didReceive(body)
            task.didFinish()
        }

        func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.evaluateJavaScript("localStorage.getItem('maam.iphone.sessions.v2') || '[]'") { result, _ in
                self.finish(result as? String)
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish(nil) }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(nil) }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(nil) }

        private func finish(_ text: String?) {
            let callback = response
            response = nil
            callback?.resume(returning: text)
        }
    }
}
