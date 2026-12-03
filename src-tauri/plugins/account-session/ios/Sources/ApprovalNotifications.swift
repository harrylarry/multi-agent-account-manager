import Foundation
import UIKit
import UserNotifications

struct TaskNotificationArgs: Decodable {
  let identifier: String
  let kind: String
  let approval: ApprovalNotice?
}

struct ApprovalNotice: Decodable {
  let uuid: String
  let approvalId: String
  let sessionScopeId: String
  let expiresAtMs: Int64
  let allow: Bool
  let deny: Bool
}

final class ApprovalNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
  enum PostOutcome: Sendable { case foregroundSuppressed, scheduled, rejected }

  static let shared = ApprovalNotificationDelegate()
  static var queueKey: String {
    #if DEBUG && targetEnvironment(simulator) && DIEHAO_SESSION_TESTS
    if let fixture = ProcessInfo.processInfo.environment["DIEHAO_SESSION_FIXTURE"], UUID(uuidString: fixture) != nil {
      return "diehao.local-approval-actions.test." + fixture
    }
    #endif
    return "diehao.local-approval-actions"
  }
  static let allow = "diehao.approval.allow-once"
  static let deny = "diehao.approval.deny"
  static func configure() {
    let center = UNUserNotificationCenter.current()
    center.delegate = shared
    let allow = UNNotificationAction(identifier: Self.allow, title: "允许一次", options: [.foreground, .authenticationRequired])
    let deny = UNNotificationAction(identifier: Self.deny, title: "拒绝", options: [.foreground, .authenticationRequired, .destructive])
    center.setNotificationCategories([
      UNNotificationCategory(identifier: "diehao.approval.both", actions: [allow, deny], intentIdentifiers: []),
      UNNotificationCategory(identifier: "diehao.approval.allow", actions: [allow], intentIdentifiers: []),
      UNNotificationCategory(identifier: "diehao.approval.deny", actions: [deny], intentIdentifiers: []),
    ])
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                              withCompletionHandler completionHandler: @escaping () -> Void) {
    let content = response.notification.request.content
    DispatchQueue.main.async {
      Self.enqueue(action: response.actionIdentifier, category: content.categoryIdentifier, info: content.userInfo)
      completionHandler()
    }
  }

  // Only the system delegate supplies production actions. The simulator fixture
  // enters here with a synthetic payload to exercise the same admission and queue.
  @MainActor
  static func enqueue(action: String, category: String, info: [AnyHashable: Any]) {
    let decision: String
    switch (action, category) {
    case (allow, "diehao.approval.allow"), (allow, "diehao.approval.both"): decision = "allow_once"
    case (deny, "diehao.approval.deny"), (deny, "diehao.approval.both"): decision = "deny"
    default: return
    }
    guard let uuid = info["uuid"] as? String, UUID(uuidString: uuid) != nil,
          let approvalId = info["approvalId"] as? String,
          let sessionScopeId = info["sessionScopeId"] as? String,
          let expiry = info["expiresAtMs"] as? NSNumber else { return }
    let store = UserDefaults.standard
    var queue = store.array(forKey: queueKey) as? [[String: Any]] ?? []
    guard !queue.contains(where: { $0["uuid"] as? String == uuid && $0["approvalId"] as? String == approvalId }) else { return }
    queue.append(["actionId": UUID().uuidString, "uuid": uuid, "approvalId": approvalId, "sessionScopeId": sessionScopeId,
                  "expiresAtMs": expiry, "decision": decision])
    store.set(Array(queue.suffix(16)), forKey: queueKey)
    onAction?()
  }

  @MainActor static var onAction: (() -> Void)?

  @MainActor
  static func pendingActions() -> [[String: Any]] {
    guard UIApplication.shared.applicationState == .active else { return [] }
    let store = UserDefaults.standard
    var actions = store.array(forKey: queueKey) as? [[String: Any]] ?? []
    let legacy = actions.indices.filter { (actions[$0]["actionId"] as? String)?.isEmpty != false }
    for index in legacy { actions[index]["actionId"] = UUID().uuidString }
    if !legacy.isEmpty { store.set(actions, forKey: queueKey) }
    return actions
  }

  @MainActor
  static func finishAction(_ id: String) {
    let store = UserDefaults.standard
    let queue = store.array(forKey: queueKey) as? [[String: Any]] ?? []
    store.set(queue.filter { $0["actionId"] as? String != id }, forKey: queueKey)
  }

  @MainActor
  static func post(_ args: TaskNotificationArgs, willSchedule: () -> Void = {},
                   completion: @escaping (PostOutcome) -> Void) {
      guard UIApplication.shared.applicationState != .active || args.approval != nil else {
        completion(.foregroundSuppressed)
        return
      }
      let content = Self.content(for: args)
      let request = UNNotificationRequest(identifier: args.identifier, content: content, trigger: nil)
      willSchedule()
      UNUserNotificationCenter.current().add(request) { error in completion(error == nil ? .scheduled : .rejected) }
  }

  static func content(for args: TaskNotificationArgs) -> UNMutableNotificationContent {
      let content = UNMutableNotificationContent()
      content.title = "叠号"
      content.body = args.kind == "approval" ? "有待处理的审批。" : "检测到任务回复。"
      content.sound = .default
      if let approval = args.approval {
        content.categoryIdentifier = approval.allow && approval.deny ? "diehao.approval.both"
          : approval.allow ? "diehao.approval.allow" : "diehao.approval.deny"
        content.userInfo = ["uuid":approval.uuid, "approvalId":approval.approvalId,
                            "sessionScopeId":approval.sessionScopeId, "expiresAtMs":approval.expiresAtMs]
      }
    return content
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                              withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
    completionHandler(notification.request.content.categoryIdentifier.hasPrefix("diehao.approval.") ? [.banner, .list, .sound] : [])
  }
}
