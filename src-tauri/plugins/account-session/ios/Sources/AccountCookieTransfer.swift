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

@MainActor
enum AccountCookieTransfer {
  static func run(_ args: TransferProfileCookiesArgs) async throws -> [String: Any] {
    let domains: [String]
    switch args.provider {
    case "muse": domains = ["muse.ai", "meta.com"]
    case "hark": domains = ["hark.com"]
    default:
      throw SessionErrorForCookies(message: "不支持的登录态服务")
    }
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
    func allowed(_ domain: String) -> Bool {
      let host = domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
      return domains.contains { host == $0 || host.hasSuffix("." + $0) }
    }
    func key(_ cookie: HTTPCookie) -> String {
      let host = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
      return [cookie.name, host, cookie.path].joined(separator: "\u{0}")
    }
    let dataStore = RecentAccountPages.dataStore(providerId: args.provider, uuid: args.uuid)
      ?? DataStoreRegistry.store(for: identifier)
    defer { withExtendedLifetime(dataStore) {} }
    let store = dataStore.httpCookieStore
    func allCookies() async -> [HTTPCookie] {
      await withCheckedContinuation { continuation in
        store.getAllCookies { cookies in continuation.resume(returning: cookies) }
      }
    }
    func write(_ cookie: HTTPCookie) async {
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        store.setCookie(cookie) { continuation.resume() }
      }
    }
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
        expiryMatches
    }
    if let entries = args.cookies {
      var imported: [HTTPCookie] = []
      var keys = Set<String>()
      for entry in entries {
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
        if let sameSite = entry.sameSite { properties[HTTPCookiePropertyKey("SameSite")] = sameSite }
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
        guard allowed(entry.domain), let cookie = candidate, expiryPreserved,
              cookie.name == entry.name, cookie.value == entry.value,
              cookie.isSecure == entry.secure, cookie.isHTTPOnly == entry.httpOnly,
              cookie.isSessionOnly == (entry.expirationDate == nil),
              cookie.path == entry.path, keys.insert(key(cookie)).inserted else {
          throw SessionErrorForCookies(message: "系统无法保留 Cookie 属性，未写入")
        }
        imported.append(cookie)
      }
      RecentAccountPages.discardProfile(args.uuid)
      TaskWatcher.shared.forget(uuid: args.uuid)
      // Associate the persistent store with a page while WebKit commits the
      // session's cookies. The temporary page never navigates.
      let configuration = WKWebViewConfiguration()
      configuration.websiteDataStore = dataStore
      let cookiePage = WKWebView(frame: .zero, configuration: configuration)
      defer { withExtendedLifetime(cookiePage) {} }
      let previous = await allCookies().filter { keys.contains(key($0)) }
      for cookie in imported { await write(cookie) }
      let actual = await allCookies().filter { keys.contains(key($0)) }
      if imported.allSatisfy({ expected in
        actual.contains { matches($0, expected) }
      }) {
        DataStoreRegistry.markCreated(args.uuid)
        return ["count": imported.count]
      } else {
        for cookie in actual { await remove(cookie) }
        for cookie in previous { await write(cookie) }
        let restored = await allCookies().filter { keys.contains(key($0)) }
        let rollbackOK = restored.count == previous.count && previous.allSatisfy { expected in
          restored.contains { matches($0, expected) }
        }
        throw SessionErrorForCookies(message: rollbackOK ? "Cookie 写入失败，已恢复原会话" : "Cookie 恢复未能确认，请在该账号重新登录")
      }
    }

    let cookies = await allCookies().filter {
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
      if let sameSite = cookie.properties?[HTTPCookiePropertyKey("SameSite")] as? String {
        item["sameSite"] = sameSite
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
}
