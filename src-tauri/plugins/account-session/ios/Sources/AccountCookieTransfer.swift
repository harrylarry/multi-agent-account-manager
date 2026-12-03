import Foundation
import UIKit
import WebKit

struct TransferProfileCookiesArgs: Decodable {
  struct Entry: Decodable {
    let name: String
    let value: String
    let domain: String
    let path: String
    let secure: Bool
    let httpOnly: Bool
    let expirationDate: Double?
    let sameSite: String?
  }

  let uuid: String
  let provider: String
  let cookies: [Entry]?
  let inspect: Bool?
  let clipboardText: String?
  let clipboardCount: Int?
  let clipboardSeconds: Int?
}

private struct SessionErrorForCookies: LocalizedError {
  let message: String
  var errorDescription: String? { message }
}

/// Open a local document in the account's persistent store before headless
/// cookie access. Merely allocating a WKWebView does not open a document.
@MainActor
final class AccountCookiePage: NSObject, WKNavigationDelegate {
  private var ready: CheckedContinuation<Void, Error>?

  func load(in view: WKWebView, timeout duration: Duration = .seconds(20)) async throws {
    let previousDelegate = view.navigationDelegate
    view.navigationDelegate = self
    let timeout = Task { @MainActor in
      do { try await Task.sleep(for: duration) } catch { return }
      finish(success: false)
    }
    defer {
      timeout.cancel()
      view.navigationDelegate = previousDelegate
    }
    try await withCheckedThrowingContinuation { continuation in
      ready = continuation
      if view.loadHTMLString("<!doctype html><title></title>", baseURL: nil) == nil {
        finish(success: false)
      }
    }
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    finish(success: true)
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    finish(success: false)
  }

  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    finish(success: false)
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    finish(success: false)
  }

  private func finish(success: Bool) {
    guard let continuation = ready else { return }
    ready = nil
    if success { continuation.resume() }
    else { continuation.resume(throwing: SessionErrorForCookies(message: "无法打开账号 Cookie 存储，请稍后重试")) }
  }
}

@MainActor
enum AccountCookieTransfer {
  enum Rejection: LocalizedError {
    case domainOutsideProvider
    case writeReadbackMismatch(restored: Bool, fixtureFaultObserved: Bool)

    var errorDescription: String? {
      switch self {
      case .domainOutsideProvider: return "系统无法保留 Cookie 属性，未写入"
      case .writeReadbackMismatch(let restored, _):
        return restored ? "Cookie 写入失败，已恢复原会话" : "Cookie 恢复未能确认，请在该账号重新登录"
      }
    }
  }

  private static func domains(for provider: String) throws -> [String] {
    switch provider {
    case "muse": return ["muse.ai", "meta.com"]
    case "hark": return ["hark.com"]
    default:
      throw SessionErrorForCookies(message: "不支持的登录态服务")
    }
  }

  static func run(_ args: TransferProfileCookiesArgs) async throws -> [String: Any] {
    let domains = try domains(for: args.provider)
    guard let identifier = UUID(uuidString: args.uuid),
          !AccountSessionCoordinator.shared.isUuidActive(args.uuid) else {
      throw SessionErrorForCookies(message: "请关闭该账号会话后重试")
    }
    if let text = args.clipboardText, let count = args.clipboardCount {
      let seconds = args.clipboardSeconds ?? 60
      guard [30, 60, 300].contains(seconds) else {
        throw SessionErrorForCookies(message: "不支持的剪贴板保留时间")
      }
      UIPasteboard.general.setItems(
        [["public.utf8-plain-text": text]],
        options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(TimeInterval(seconds))]
      )
      return ["count": count]
    }
    let parked = RecentAccountPages.dataStore(providerId: args.provider, uuid: args.uuid)
    let dataStore = parked ?? DataStoreRegistry.store(for: identifier)
    guard dataStore.isPersistent, dataStore.identifier == identifier else {
      throw SessionErrorForCookies(message: "无法确认账号 Cookie 存储归属")
    }
    return try await transfer(args, domains: domains, in: dataStore, hasOpenPage: parked != nil)
  }

  static func runInEphemeralStore(_ args: TransferProfileCookiesArgs, store: WKWebsiteDataStore,
                                  dropFirstCookieAfterWrite: Bool = false) async throws -> [String: Any] {
    guard !store.isPersistent, args.clipboardText == nil, args.clipboardCount == nil else {
      throw SessionErrorForCookies(message: "隔离验证要求使用临时 Cookie 存储")
    }
    return try await transfer(args, domains: domains(for: args.provider), in: store, hasOpenPage: false,
                              dropFirstCookieAfterWrite: dropFirstCookieAfterWrite)
  }

  private static func transfer(_ args: TransferProfileCookiesArgs, domains: [String], in dataStore: WKWebsiteDataStore,
                               hasOpenPage: Bool, dropFirstCookieAfterWrite: Bool = false) async throws -> [String: Any] {
    func allowed(_ domain: String) -> Bool {
      let host = domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
      return domains.contains { host == $0 || host.hasSuffix("." + $0) }
    }
    func key(_ cookie: HTTPCookie) -> String {
      let host = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
      return [cookie.name, host, cookie.path].joined(separator: "\u{0}")
    }
    func sameSite(_ cookie: HTTPCookie) -> String? {
      cookie.sameSitePolicy?.rawValue ?? cookie.properties?[.sameSitePolicy] as? String
    }
    let store = dataStore.httpCookieStore
    func remove(_ cookie: HTTPCookie) async {
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        store.delete(cookie) { continuation.resume() }
      }
    }
    func matches(_ actual: HTTPCookie, _ expected: HTTPCookie) -> Bool {
      let expiryMatches: Bool
      switch (actual.expiresDate, expected.expiresDate) {
      case (nil, nil): expiryMatches = true
      case (let a?, let b?): expiryMatches = abs(a.timeIntervalSince(b)) <= 1
      default: expiryMatches = false
      }
      return key(actual) == key(expected) && actual.value == expected.value &&
        actual.isSecure == expected.isSecure && actual.isHTTPOnly == expected.isHTTPOnly &&
        actual.isSessionOnly == expected.isSessionOnly &&
        sameSite(actual)?.lowercased() == sameSite(expected)?.lowercased() &&
        expiryMatches
    }
    func matchesAll(_ actual: [HTTPCookie], _ expected: [HTTPCookie]) -> Bool {
      actual.count == expected.count && expected.allSatisfy { item in actual.contains { matches($0, item) } }
    }
    if let entries = args.cookies {
      var imported: [HTTPCookie] = []
      var keys = Set<String>()
      for entry in entries {
        guard allowed(entry.domain) else { throw Rejection.domainOutsideProvider }
        var properties: [HTTPCookiePropertyKey: Any] = [
          .name: entry.name, .value: entry.value, .domain: entry.domain, .path: entry.path,
        ]
        if entry.secure { properties[.secure] = "TRUE" }
        if entry.httpOnly { properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
        if let expiry = entry.expirationDate {
          properties[.version] = "0"
          properties[.expires] = Date(timeIntervalSince1970: expiry)
        } else {
          properties[.discard] = "TRUE"
        }
        if let policy = entry.sameSite { properties[.sameSitePolicy] = policy }
        var candidate = HTTPCookie(properties: properties)
        if let expiry = entry.expirationDate, candidate?.isSessionOnly != false {
          // CFNetwork supports Expires on version 0 and Max-Age on version 1.
          // Use the relative lifetime if the system discarded the absolute one.
          properties[.version] = "1"
          properties[.maximumAge] = String(Int(ceil(expiry - Date().timeIntervalSince1970)))
          candidate = HTTPCookie(properties: properties)
        }
        let expiryPreserved = entry.expirationDate.map { expiry in
          candidate?.expiresDate.map { abs($0.timeIntervalSince1970 - expiry) <= 2 } ?? false
        } ?? true
        guard let cookie = candidate, expiryPreserved,
              cookie.name == entry.name, cookie.value == entry.value,
              cookie.isSecure == entry.secure, cookie.isHTTPOnly == entry.httpOnly,
              entry.sameSite.map({ sameSite(cookie)?.lowercased() == $0.lowercased() }) ?? true,
              cookie.isSessionOnly == (entry.expirationDate == nil),
              cookie.path == entry.path, keys.insert(key(cookie)).inserted else {
          throw SessionErrorForCookies(message: "系统无法保留 Cookie 属性，未写入")
        }
        imported.append(cookie)
      }
      if dataStore.isPersistent {
        RecentAccountPages.discardProfile(args.uuid)
        TaskWatcher.shared.forget(uuid: args.uuid)
      }
      let page = try await openLocalPage(in: dataStore)
      defer { withExtendedLifetime(page) {} }
      let previous = await allCookies(in: store).filter { keys.contains(key($0)) }
      await write(imported, in: store)
      var actual = await allCookies(in: store).filter { keys.contains(key($0)) }
      var fixtureFaultObserved = false
      if dropFirstCookieAfterWrite, !dataStore.isPersistent, matchesAll(actual, imported), let first = imported.first,
         let written = actual.first(where: { matches($0, first) }) {
        await remove(written)
        actual = await allCookies(in: store).filter { keys.contains(key($0)) }
        fixtureFaultObserved = !actual.contains { key($0) == key(first) }
      }
      if matchesAll(actual, imported) {
        if dataStore.isPersistent { DataStoreRegistry.markCreated(args.uuid) }
        return ["count": imported.count]
      } else {
        for cookie in actual { await remove(cookie) }
        if !previous.isEmpty { await write(previous, in: store) }
        let restored = await allCookies(in: store).filter { keys.contains(key($0)) }
        let rollbackOK = matchesAll(restored, previous)
        throw Rejection.writeReadbackMismatch(restored: rollbackOK, fixtureFaultObserved: fixtureFaultObserved)
      }
    }

    let page = if !hasOpenPage { try await openLocalPage(in: dataStore) } else { nil as WKWebView? }
    defer { withExtendedLifetime(page) {} }
    let cookies = await allCookies(in: store).filter {
      allowed($0.domain) && ($0.expiresDate.map { $0 > Date() } ?? true)
    }
    if args.inspect == true {
      let expiry = cookies.compactMap { $0.expiresDate?.timeIntervalSince1970 }.min()
      var summary: [String: Any] = ["count": cookies.count]
      if let expiry { summary["nextExpiry"] = expiry }
      return summary
    }
    guard !cookies.isEmpty else {
      throw SessionErrorForCookies(message: "该账号没有可导出的 Cookie")
    }
    let export: [[String: Any]] = cookies.map { cookie in
      var item: [String: Any] = [
        "name": cookie.name, "value": cookie.value, "domain": cookie.domain, "path": cookie.path,
        "secure": cookie.isSecure, "httpOnly": cookie.isHTTPOnly,
      ]
      if let expires = cookie.expiresDate { item["expirationDate"] = expires.timeIntervalSince1970 }
      if let policy = sameSite(cookie) {
        item["sameSite"] = policy
      }
      return item
    }
    guard let data = try? JSONSerialization.data(withJSONObject: export, options: [.sortedKeys]),
          let text = String(data: data, encoding: .utf8) else {
      throw SessionErrorForCookies(message: "Cookie 导出失败")
    }
    // The trusted Rust bridge validates the document against the import parser.
    return ["count": cookies.count, "cookieExportJson": text]
  }

  static func allCookies(in store: WKHTTPCookieStore) async -> [HTTPCookie] {
    await withCheckedContinuation { continuation in
      store.getAllCookies { continuation.resume(returning: $0) }
    }
  }

  static func write(_ cookies: [HTTPCookie], in store: WKHTTPCookieStore) async {
    if #available(iOS 26.0, *) {
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        store.setCookies(cookies, completionHandler: { continuation.resume() })
      }
    } else {
      for cookie in cookies {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
          store.setCookie(cookie, completionHandler: { continuation.resume() })
        }
      }
    }
  }

  private static func openLocalPage(in store: WKWebsiteDataStore) async throws -> WKWebView {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = store
    configuration.defaultWebpagePreferences.allowsContentJavaScript = false
    let page = WKWebView(frame: .zero, configuration: configuration)
    let navigation = AccountCookiePage()
    try await navigation.load(in: page)
    return page
  }
}
