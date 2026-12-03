import CoreFoundation
import CryptoKit
import Foundation

/// Original accounts.json format. Preserve fields owned by components that still
/// write to this file, including credential references and reconciliation records.
struct ManagerAccountFile {
    var document: [String: Any]
    var accounts: [[String: Any]]

    static func load(_ url: URL) throws -> Self {
        let bytes: Data
        do { bytes = try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return Self(document: ["version": 2], accounts: [])
        }
        guard let document = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
            throw SessionError(message: "accounts.json 根节点不是对象")
        }
        let version = document["version"] as? Int ?? 1
        guard version <= 2 else { throw SessionError(message: "账号资料需要较新版本的叠号。") }
        let accounts = try (document["accounts"] as? [Any] ?? []).map { item in
            guard var row = item as? [String: Any],
                  let uuid = uuid(row["uuid"] ?? row["id"]) else {
                throw SessionError(message: "账号 UUID 非法")
            }
            let rawProvider = row["providerId"] ?? row["provider_id"] ?? (version < 2 ? "muse" as Any : NSNull())
            guard let provider = provider(rawProvider) else {
                throw SessionError(message: "账号所属服务无效")
            }
            row["uuid"] = uuid
            row["providerId"] = provider
            if var proxy = row["proxy"] as? [String: Any], let entryID = Self.uuid(proxy["poolEntryId"]) {
                proxy["poolEntryId"] = entryID
                row["proxy"] = proxy
            }
            let alias = text(row["alias"] ?? row["name"])
            row["alias"] = alias.isEmpty ? "账号 \(uuid.prefix(8))" : alias
            row["autoAlias"] = (row["autoAlias"] ?? row["auto_alias"]) as? Bool ?? false
            row["group"] = (try? cleanGroup(text(row["group"]))) ?? nil
            row["timezone"] = (try? cleanTimezone(text(row["timezone"]))) ?? nil
            row["language"] = (try? cleanLanguage(text(row["language"]))) ?? nil
            if row["createdAtMs"] == nil {
                row["createdAtMs"] = row["created_at_ms"] ?? Int64(Date.now.timeIntervalSince1970 * 1000)
            }
            return row
        }
        if let groups = document["accountGroups"], !(groups is [String: [String]]) {
            throw SessionError(message: "账号分组目录损坏")
        }
        if let attempts = document["approvalAttempts"], !(attempts is [String: Bool]) {
            throw SessionError(message: "审批台账损坏")
        }
        return Self(document: document, accounts: accounts)
    }

    var groups: [String: [String]] {
        var result = document["accountGroups"] as? [String: [String]] ?? [:]
        for row in accounts {
            guard let service = row["providerId"] as? String, let group = row["group"] as? String else { continue }
            if !result[service, default: []].contains(group) { result[service, default: []].append(group) }
        }
        return result.mapValues { $0.sorted() }
    }

    func snapshot() -> [String: Any] {
        let grouped = Dictionary(grouping: accounts, by: { $0["uuid"] as? String ?? "" })
        let conflicts: [[String: Any]] = grouped.keys.sorted().compactMap { id in
            guard let rows = grouped[id], rows.count > 1 else { return nil }
            var seen = Set<String>()
            let providers = rows.compactMap { $0["providerId"] as? String }.filter { seen.insert($0).inserted }
            return ["uuid": id, "providers": providers]
        }
        let last = conflicts.isEmpty ? lastCommitted : nil
        let rows = accounts.map { entry -> [String: Any] in
            var row = entry
            let auth = Self.text(row["authState"] ?? row["auth_state"])
            row["authState"] = ["authenticated", "logged_out"].contains(auth) ? auth : "unknown"
            row["avatarUrl"] = row["avatarUrl"] ?? row["avatar_url"] ?? NSNull()
            row["quotaText"] = row["quotaText"] ?? row["quota_text"] ?? NSNull()
            row["quotaPercent"] = row["quotaPercent"] ?? row["quota_percent"] ?? NSNull()
            row["quotaDetail"] = row["quotaDetail"] ?? row["quota_detail"] ?? NSNull()
            if auth == "logged_out" || (row["quotaDetail"] is NSNull && row["quotaText"] as? String == "剩余额度 100%") {
                row["quotaText"] = NSNull()
                row["quotaPercent"] = NSNull()
                row["quotaDetail"] = NSNull()
                row["quotaObservation"] = nil
            }
            row["hasUnreadReply"] = auth == "authenticated" && row["hasUnreadReply"] as? Bool == true
            if auth != "authenticated" { row["pendingApprovalCount"] = NSNull() }
            row["taskNotifications"] = row["taskNotifications"] as? Bool ?? false
            if let proxy = row["proxy"], !(proxy is NSNull) {
                let route = proxy as? [String: Any]
                row["proxy"] = ["enabled": route?["enabled"] as? Bool ?? true, "poolEntryId": route?["poolEntryId"] ?? NSNull()]
            } else { row["proxy"] = NSNull() }
            // The presentation model receives only the fields returned by the original manager.
            let visible = Set(["providerId", "uuid", "alias", "group", "timezone", "language", "lastMuseThread", "createdAtMs",
                "fingerprintHistory", "fingerprintSettings", "autoAlias", "avatarUrl", "quotaText", "quotaPercent", "quotaDetail",
                "quotaObservation", "authState", "hasUnreadReply", "lastTaskReplyAtMs", "museUnreadCounts", "museUnreadStatus",
                "taskNotifications", "taskNoticeKeys", "pendingApprovalCount", "proxy"])
            return row.filter { visible.contains($0.key) }
        }
        return ["platform": "ios", "providers": Self.providers, "accounts": rows, "accountGroups": groups,
                "selectedProviderId": last?["providerId"] ?? "muse", "activeAccount": NSNull(), "switchingAccount": NSNull(),
                "warmAccounts": [String](), "lastCommitted": last as Any? ?? NSNull(), "pendingCleanup": pendingCleanup,
                "conflicts": conflicts, "notice": NSNull(), "modalActive": false]
    }

    private var lastCommitted: [String: String]? {
        let key = document["lastCommitted"] ?? document["last_committed"] ?? document["lastOpened"] ?? document["last_opened"]
        if let key = key as? [String: Any],
           let uuid = Self.uuid(key["uuid"] ?? key["accountUuid"] ?? key["id"]),
           let provider = Self.provider(key["providerId"] ?? key["provider_id"] ?? "muse") {
            return ["uuid": uuid, "providerId": provider]
        }
        return Self.uuid(key).map { ["uuid": $0, "providerId": "muse"] }
    }

    private static let providers: [[String: Any]] = [
        ["id": "muse", "name": "Muse · Meta", "shortName": "Muse", "enabled": true, "statusText": "已启用",
         "entryUrl": "https://muse.ai/", "homepageUrl": "https://muse.ai/",
         "callbackOrigins": ["https://muse.ai", "https://www.muse.ai"], "verifiedMethods": ["email", "phone"]],
        ["id": "hark", "name": "Hark", "shortName": "Hark", "enabled": true, "statusText": "已启用",
         "entryUrl": "https://app.hark.com/", "homepageUrl": "https://hark.com/",
         "callbackOrigins": ["https://app.hark.com", "https://hark.com"], "verifiedMethods": ["email", "phone", "apple"]],
    ]

    private static let sessionHosts = [
        "muse": ["muse.ai", "meta.com", "meta.ai", "facebook.com", "instagram.com", "fb.com", "appleid.apple.com", "idmsa.apple.com"],
        "hark": ["app.hark.com", "hark.com", "appleid.apple.com", "idmsa.apple.com"]
    ]

    func openSession(provider: String, id: String) throws -> [String: Any] {
        try requireConsistentAccounts()
        guard let platform = Self.providers.first(where: { $0["id"] as? String == provider }),
              let hosts = Self.sessionHosts[provider],
              let name = platform["shortName"] as? String, let url = platform["entryUrl"] as? String else {
            throw SessionError(message: "服务标识无效。")
        }
        guard let uuid = Self.uuid(id) else { throw SessionError(message: "账号 UUID 无效。") }
        guard !pendingCleanup.contains(where: { $0["uuid"] == uuid }) else {
            throw SessionError(message: "此账号资料正在清理。")
        }
        guard let record = accounts.first(where: {
            $0["uuid"] as? String == uuid && $0["providerId"] as? String == provider
        }) else { throw SessionError(message: "未找到该服务下的账号。") }
        let output: [String: Any] = [
            "providerId": provider, "providerName": name, "uuid": uuid, "entryUrl": url, "allowedHosts": hosts,
            "alias": record["alias"] ?? "", "autoAlias": record["autoAlias"] ?? false,
            "timezone": record["timezone"] ?? NSNull(), "language": record["language"] ?? NSNull(),
            "proxy": try Self.sessionRoute(record["proxy"]) as Any? ?? NSNull()
        ]
        return output
    }

    private static func sessionRoute(_ configured: Any?) throws -> [String: Any]? {
        guard let configured, !(configured is NSNull) else { return nil }
        let invalid = SessionError(message: "账号代理配置无效，已阻止打开会话。")
        guard let route = configured as? [String: Any], let enabled = route["enabled"] as? NSNumber,
              CFGetTypeID(enabled) == CFBooleanGetTypeID(), let uri = route["uri"] as? String,
              ["username", "credentialRef", "credential_ref"].allSatisfy({
                  route[$0] == nil || route[$0] is NSNull || route[$0] is String
              }),
              route["poolEntryId"] == nil || route["poolEntryId"] is NSNull || Self.uuid(route["poolEntryId"]) != nil else {
            throw invalid
        }
        if !enabled.boolValue { return nil }
        guard let endpoint = try? ManagerProxyEndpoint(uri, requirePassword: false),
              endpoint.password == nil, let normalized = URLComponents(string: endpoint.address),
              let scheme = normalized.scheme, let host = normalized.host, let port = normalized.port else {
            throw invalid
        }
        let name = endpoint.username ?? ((route["username"] as? String).flatMap { $0.isEmpty ? nil : $0 })
        let reference = ((route["credentialRef"] ?? route["credential_ref"]) as? String)
            .flatMap { $0.isEmpty ? nil : $0 }
        guard (name != nil) == (reference != nil) else { throw invalid }
        var result: [String: Any] = ["scheme": scheme, "port": port, "enabled": true,
                                     "host": host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host]
        result["username"] = name
        result["credentialRef"] = reference
        return result
    }

    mutating func commitSession(provider: String, id: String, address: String?) throws {
        try requireConsistentAccounts()
        guard let address, let url = URL(string: address), let host = url.host?.lowercased(),
              let allowed = Self.sessionHosts[provider] else { throw SessionError(message: "会话地址无效。") }
        let widgets = ["challenges.cloudflare.com", "turnstile.cloudflare.com", "hcaptcha.com", "recaptcha.net",
                       "gstatic.com", "arkoselabs.com", "funcaptcha.com", "friendlycaptcha.com", "geetest.com",
                       "captcha-delivery.com", "firebaseapp.com", "stripe.com", "stripecdn.com"]
        let recaptcha = ["www.google.com", "google.com"].contains(host) && url.path.hasPrefix("/recaptcha")
        guard !AccountSessionCoordinator.isGoogleOAuthHost(url),
              AccountSessionCoordinator.hostMatchesAllowed(url, allowedHosts: allowed + widgets) ||
                  (url.scheme?.lowercased() == "https" && recaptcha) else {
            throw SessionError(message: "顶层页面来源核验未通过。")
        }
        let index = try index(provider: provider, id: id)
        if provider == "muse", ["muse.ai", "www.muse.ai"].contains(host), url.path.hasPrefix("/thread/") {
            let threadPath = String(url.path.dropFirst("/thread/".count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if let thread = Self.uuid(threadPath) { accounts[index]["lastMuseThread"] = thread }
        }
        accounts[index]["hasUnreadReply"] = false
        document["lastCommitted"] = ["uuid": accounts[index]["uuid"] as? String ?? id, "providerId": provider]
    }

    mutating func recordLogout(provider: String, id: String) throws {
        try requireConsistentAccounts()
        let index = try index(provider: provider, id: id)
        accounts[index]["authState"] = "logged_out"
        accounts[index]["hasUnreadReply"] = false
        for key in ["quotaDetail", "quotaText", "quotaPercent", "quotaObservation",
                    "quota_detail", "quota_text", "quota_percent", "quota_observation"] {
            accounts[index][key] = nil
        }
    }

    mutating func recordIdentity(provider: String, id: String, event: [String: Any]) throws {
        try requireConsistentAccounts()
        let index = try index(provider: provider, id: id)
        var row = accounts[index]
        row["authState"] = "authenticated"
        let identity = Self.text(event["identity"])
        if row["autoAlias"] as? Bool == true, !identity.isEmpty, identity.utf8.count <= 80 {
            row["alias"] = identity
            row["autoAlias"] = false
        }
        if let avatar = event["avatarUrl"] as? String, avatar.hasPrefix("data:image/"), avatar.utf8.count < 80_000 {
            row["avatarUrl"] = avatar
        }
        let quota = (row["quotaObservation"] ?? row["quota_observation"]) as? [String: Any]
        if quota?["source"] as? String != "native" {
            if let raw = event["quotaDetailJson"] as? String, raw.utf8.count <= 32 * 1024,
               let detail = Self.quotaDetail(raw) {
                row["quotaDetail"] = detail
            }
            let quotaText = Self.text(event["quotaText"])
            let placeholder = ["额度充足", "正在同步额度…"]
            let current = (row["quotaText"] ?? row["quota_text"]) as? String
            if !quotaText.isEmpty, quotaText.utf8.count <= 60,
               !placeholder.contains(quotaText) || current == nil || placeholder.contains(current ?? "") {
                let quotaPercent = Self.quotaInteger(event["quotaPercent"]).flatMap { $0 <= 100 ? $0 : nil }
                row["quotaText"] = quotaText
                row["quotaPercent"] = quotaPercent as Any? ?? NSNull()
            }
        }
        accounts[index] = row
    }

    private static func quotaInteger(_ input: Any?) -> UInt8? {
        guard let number = input as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return UInt8(number.stringValue)
    }

    private static func quotaDetail(_ input: String) -> [String: Any]? {
        guard let raw = (try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? [String: Any] else { return nil }
        var detail: [String: Any] = ["planLabel": "", "planValue": ""]
        for key in ["planLabel", "planValue", "planSubtext", "extraLabel", "extraValue", "extraSubtext"] {
            guard let value = raw[key] else { continue }
            if let text = value as? String { detail[key] = text }
            else if key == "planLabel" || key == "planValue" || !(value is NSNull) { return nil }
        }
        for key in ["planUsedPercent", "extraUsedPercent"] {
            guard let value = raw[key], !(value is NSNull) else { continue }
            guard let percent = quotaInteger(value) else { return nil }
            detail[key] = percent
        }
        return detail
    }

    mutating func recordTaskReply(provider: String, id: String) throws {
        try requireConsistentAccounts()
        let index = try index(provider: provider, id: id)
        accounts[index]["hasUnreadReply"] = true
        accounts[index]["lastTaskReplyAtMs"] = Int64(Date.now.timeIntervalSince1970 * 1_000)
    }

    mutating func applyUnread(provider: String, id: String, context: Data, count: UInt64) throws {
        guard try authenticatedRouting(provider: provider, id: id) == context else {
            throw SessionError(message: "账号设置有变化，未读状态未更新。")
        }
        let index = try index(provider: provider, id: id)
        accounts[index]["hasUnreadReply"] = count > 0
        if provider == "muse" { accounts[index]["museUnreadStatus"] = count > 0 ? "unread" : "zero" }
    }

    mutating func applyMuseHistory(id: String, observation: [String: Any], hasTarget: Bool) throws {
        try requireConsistentAccounts()
        let index = try index(provider: "muse", id: id)
        var row = accounts[index]
        guard Self.text(row["authState"] ?? row["auth_state"]) == "authenticated" else {
            throw SessionError(message: "请先登录此账号。")
        }
        guard var status = observation["state"] as? String,
              ["history_completed", "history_no_completion", "history_unavailable", "no_thread",
               "timeout", "network_or_protocol"].contains(status) else {
            throw SessionError(message: "前台历史状态无效。")
        }
        if let completed = observation["completed"] as? String, !completed.isEmpty, completed.utf8.count <= 128 {
            if Self.addTaskKey(Self.taskKey(id, kind: "complete", source: completed), row: &row) {
                row["hasUnreadReply"] = true
                row["lastTaskReplyAtMs"] = Int64(Date.now.timeIntervalSince1970 * 1_000)
            }
        } else if let counts = observation["counts"] as? [String: UInt64] {
            var previous = row["museUnreadCounts"] as? [String: UInt64] ?? [:]
            for (thread, value) in counts {
                guard Self.uuid(thread) == thread else { throw SessionError(message: "未读计数格式无效。") }
                let old = previous[thread, default: 0]
                previous[thread] = value == 0 ? nil : value
                if value > old { row["hasUnreadReply"] = true }
            }
            if previous.count > 2_048 { previous = previous.filter { counts[$0.key] != nil } }
            row["museUnreadCounts"] = previous
            if counts.values.contains(where: { $0 > 0 }) { status = "unread" }
            else if !hasTarget { status = "zero" }
        }
        row["museUnreadStatus"] = status
        accounts[index] = row
    }

    func routingIdentity(provider: String, id: String) throws -> Data {
        try requireConsistentAccounts()
        let row = accounts[try index(provider: provider, id: id)]
        return try JSONSerialization.data(
            withJSONObject: [provider, row["uuid"] ?? id, row["proxy"] ?? NSNull(), row["timezone"] ?? NSNull()],
            options: [.sortedKeys])
    }

    func authenticatedRouting(provider: String, id: String) throws -> Data {
        let routing = try routingIdentity(provider: provider, id: id)
        let row = accounts[try index(provider: provider, id: id)]
        guard Self.text(row["authState"] ?? row["auth_state"]) == "authenticated" else {
            throw SessionError(message: "请先登录此账号。")
        }
        return routing
    }

    mutating func applyPageQuota(provider: String, id: String, context: Data, result: [String: Any]) throws -> String {
        guard try routingIdentity(provider: provider, id: id) == context else {
            throw SessionError(message: "账号设置有变化，额度同步已停止。")
        }
        let index = try index(provider: provider, id: id)
        if result["loggedOut"] as? Bool == true {
            try recordLogout(provider: provider, id: id)
            return "signed_out"
        }
        guard result["authenticated"] as? Bool == true else { return "not_updated" }
        let old = accounts[index]
        var event = result
        let text = Self.text(result["quotaText"])
        if text.isEmpty || text.utf8.count > 60 || ["额度充足", "正在同步额度…"].contains(text) {
            event["quotaText"] = nil
        }
        let detail = (result["quotaDetailJson"] as? String).flatMap(Self.quotaDetail)
        if (detail?["planLabel"] as? String ?? "").isEmpty {
            event["quotaDetailJson"] = nil
        }
        let hasQuota = event["quotaText"] != nil || event["quotaDetailJson"] != nil
        let native = old["quotaObservation"] as? [String: Any]
        let remaining = Self.quotaInteger(event["quotaPercent"]).flatMap { $0 <= 100 ? $0 : nil }
        let used = remaining.map { 100 - Int($0) }
        let loaded = result["observation"] as? String == "loaded"
        if provider == "muse", !loaded || used == nil {
            for key in ["quotaText", "quotaPercent", "quotaDetailJson"] { event[key] = nil }
            try recordIdentity(provider: provider, id: id, event: event)
            return "not_updated"
        }
        if provider == "muse", let used { event["quotaText"] = "已用 \(used)%" }
        if native?["source"] as? String == "native" {
            guard native?["stale"] as? Bool == true, loaded, let used else {
                try recordIdentity(provider: provider, id: id, event: event)
                return "native_retained"
            }
            event["quotaText"] = "已用 \(used)%"
            // The previously measured native result is stale. Let the verified page update replace it.
            accounts[index]["quotaObservation"] = ["source": "page"]
            if event["quotaDetailJson"] == nil {
                accounts[index]["quotaDetail"] = nil
                accounts[index]["quota_detail"] = nil
            }
        }
        try recordIdentity(provider: provider, id: id, event: event)
        guard hasQuota || event["quotaText"] != nil else { return "not_updated" }
        if loaded {
            var observation: [String: Any] = ["source": "page", "stale": false,
                "checkedAtMs": Int64(Date.now.timeIntervalSince1970 * 1_000)]
            observation["percentUsed"] = used
            accounts[index]["quotaObservation"] = observation
        }
        let compared = ["quotaText", "quotaPercent", "quotaDetail"]
        let previous = NSArray(array: compared.map { old[$0] ?? NSNull() })
        return previous.isEqual(to: compared.map { accounts[index][$0] ?? NSNull() }) ? "unchanged" : "updated"
    }

    mutating func applyNativeQuota(id: String, context: Data, quota: Any?) throws {
        guard try routingIdentity(provider: "muse", id: id) == context else {
            throw SessionError(message: "账号设置有变化，额度同步已停止。")
        }
        let index = try index(provider: "muse", id: id)
        guard Self.text(accounts[index]["authState"] ?? accounts[index]["auth_state"]) == "authenticated" else {
            throw SessionError(message: "请先登录此账号。")
        }
        guard let payload = quota as? [String: Any] else {
            if var observation = accounts[index]["quotaObservation"] as? [String: Any] {
                observation["stale"] = true
                observation["usageNotObserved"] = nil
                accounts[index]["quotaObservation"] = observation
            }
            return
        }
        guard let percent = Self.quotaInteger(payload["percentUsed"]), percent <= 100,
              let flag = payload["usageObserved"] as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else {
            throw SessionError(message: "额度响应无法核对。")
        }
        if !flag.boolValue {
            var observation = accounts[index]["quotaObservation"] as? [String: Any] ?? ["source": "native"]
            observation["stale"] = true
            observation["usageNotObserved"] = true
            accounts[index]["quotaObservation"] = observation
            return
        }
        var observation: [String: Any] = ["source": "native", "stale": false,
            "checkedAtMs": Int64(Date.now.timeIntervalSince1970 * 1_000)]
        observation["window"] = payload["window"] as? String
        if let value = payload["resetsAtMs"] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
           let resets = UInt64(value.stringValue), resets > 0 { observation["resetsAtMs"] = resets }
        let text = "已用 \(percent)%"
        observation["percentUsed"] = percent
        accounts[index]["quotaText"] = text
        accounts[index]["quotaPercent"] = 100 - Int(percent)
        if var detail = accounts[index]["quotaDetail"] as? [String: Any] {
            if let label = payload["tier"] as? String, !label.isEmpty { detail["planLabel"] = label }
            detail["planValue"] = text
            detail["planUsedPercent"] = percent
            accounts[index]["quotaDetail"] = detail
        }
        accounts[index]["quotaObservation"] = observation
    }

    mutating func applyApprovalCount(id: String, context: Data, count: UInt64) throws {
        guard try routingIdentity(provider: "muse", id: id) == context else {
            throw SessionError(message: "账号设置有变化，审批读取已停止。")
        }
        let index = try index(provider: "muse", id: id)
        guard Self.text(accounts[index]["authState"] ?? accounts[index]["auth_state"]) == "authenticated" else {
            throw SessionError(message: "请先登录此账号。")
        }
        accounts[index]["pendingApprovalCount"] = count
    }

    mutating func recordApproval(id: String, context: Data, decision: MuseApprovals.Decision,
                                 confirm: Bool, auditKey: SymmetricKey, budget: MuseApprovals.BudgetScope? = nil) throws {
        guard let account = UUID(uuidString: id) else { throw SessionError(message: "账号标识无效。") }
        if !confirm {
            guard try routingIdentity(provider: "muse", id: id) == context else {
                throw SessionError(message: "账号设置有变化，审批已停止，尚未提交")
            }
            let index = try index(provider: "muse", id: id)
            guard Self.text(accounts[index]["authState"] ?? accounts[index]["auth_state"]) == "authenticated" else {
                throw SessionError(message: "请先登录此账号。")
            }
        }
        let key = Self.approvalAttemptKey(account: id, approval: decision.approvalId)
        var attempts = document["approvalAttempts"] as? [String: Bool] ?? [:]
        guard confirm ? attempts[key] == false : attempts[key] == nil else {
            throw SessionError(message: "本地已有该审批的提交记录，请打开会话核对")
        }
        guard confirm || attempts.count < 8_192 else {
            throw SessionError(message: "审批台账已达容量，请在服务页面处理")
        }
        try ManagerApprovalAudit.record(document: &document, key: auditKey, account: account, attempt: key,
                                        decision: decision, confirm: confirm, budget: budget)
        attempts[key] = confirm
        document["approvalAttempts"] = attempts
    }

    func pendingApprovalReviews(id: String, auditKey: SymmetricKey? = nil) throws -> [ManagerApprovalAudit.PendingReview] {
        guard let account = UUID(uuidString: id) else { throw SessionError(message: "账号标识无效。") }
        _ = try index(provider: "muse", id: id)
        return try ManagerApprovalAudit.pendingReviews(document: document, account: account, key: auditKey)
    }

    func approvalListForDisplay(_ result: [String: Any], account: String, context: Data,
                                auditKey: SymmetricKey? = nil) throws -> [String: Any] {
        guard try routingIdentity(provider: "muse", id: account) == context else {
            throw SessionError(message: "账号设置有变化，审批读取已停止。")
        }
        guard result["ok"] as? Bool == true, let items = result["items"] as? [[String: Any]] else { return result }
        try ManagerApprovalAudit.verifyDisplay(document: document, key: auditKey)
        let attempts = document["approvalAttempts"] as? [String: Bool] ?? [:]
        var output = result
        output["items"] = items.map { item in
            guard let approval = item["id"] as? String,
                  let confirmed = attempts[Self.approvalAttemptKey(account: account, approval: approval)] else { return item }
            var display = item
            display["localSubmissionState"] = confirmed ? "confirmed" : "unresolved"
            display["choices"] = [[String: Any]]()
            return display
        }
        return output
    }

    private static func approvalAttemptKey(account: String, approval: String) -> String {
        SHA256.hash(data: Data("\(account)|\(approval)".utf8)).map { String(format: "%02x", $0) }.joined()
    }

    mutating func applyTaskObservation(provider: String, id: String, context: Data, automatic: Bool, active: Bool,
                                       observed: [String: Any]) throws -> [[String: Any]] {
        guard try routingIdentity(provider: provider, id: id) == context else {
            throw SessionError(message: "账号设置有变化，任务检测已停止。")
        }
        let index = try index(provider: provider, id: id)
        var row = accounts[index]
        guard Self.text(row["authState"] ?? row["auth_state"]) == "authenticated" else {
            throw SessionError(message: "请先登录此账号。")
        }
        let enabled = row["taskNotifications"] as? Bool == true
        guard !automatic || enabled else { throw SessionError(message: "自动任务检测暂缓") }
        guard let completed = observed["completed"] as? [String] else {
            throw SessionError(message: "任务完成状态无法核对。")
        }
        let now = Int64(Date.now.timeIntervalSince1970 * 1_000)
        let pending = (observed["pending"] as? [[String: Any]])?.filter { approval in
            let expiry = approval["expiresAtMs"] as? Int64 ?? -1
            return approval["status"] as? String == "pending" && (expiry == 0 || expiry > now)
        }
        var notices: [[String: Any]] = []

        func record(_ kind: String, source: String, shortcut: [String: Any]?) {
            guard !source.isEmpty, source.utf8.count <= 256 else { return }
            let key = Self.taskKey(id, kind: kind, source: source)
            if !Self.addTaskKey(key, row: &row) { return }
            if kind == "complete" && !active {
                row["hasUnreadReply"] = true
                row["lastTaskReplyAtMs"] = now
            }
            if enabled {
                notices.append(["kind": kind, "identifier": key, "approval": shortcut as Any? ?? NSNull()])
            }
        }
        for reply in completed { record("complete", source: reply, shortcut: nil) }
        if let pending {
            row["pendingApprovalCount"] = pending.count
            for approval in pending {
                guard let item = approval["id"] as? String else { continue }
                var shortcut: [String: Any]?
                if provider == "muse", let expiry = approval["expiresAtMs"] as? Int64, expiry > now,
                   let scope = approval["sessionScopeId"] as? String, !scope.isEmpty,
                   let choices = approval["choices"] as? [[String: Any]] {
                    let decisions = Set(choices.compactMap { choice -> String? in
                        guard choice["scope"] == nil || choice["scope"] is NSNull else { return nil }
                        return choice["decision"] as? String
                    })
                    let allow = decisions.contains("allow_once")
                    let deny = decisions.contains("deny")
                    if allow || deny {
                        shortcut = ["uuid": id, "approvalId": item, "sessionScopeId": scope,
                                    "expiresAtMs": expiry, "allow": allow, "deny": deny]
                    }
                }
                record("approval", source: item, shortcut: shortcut)
            }
        }
        accounts[index] = row
        return notices
    }

    private static func taskKey(_ id: String, kind: String, source: String) -> String {
        SHA256.hash(data: Data("\(id)|\(kind)|\(source)".utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func addTaskKey(_ key: String, row: inout [String: Any]) -> Bool {
        var keys = row["taskNoticeKeys"] as? [String] ?? []
        guard !keys.contains(key) else { return false }
        keys = Array(keys.suffix(255))
        keys.append(key)
        row["taskNoticeKeys"] = keys
        return true
    }

    mutating func reserveAccount(provider: String) throws -> String {
        try requireConsistentAccounts()
        guard Self.provider(provider) == provider else { throw SessionError(message: "服务标识无效。") }
        let reserved = pendingCleanup
        let taken = Set(accounts.compactMap { $0["uuid"] as? String } + reserved.compactMap { $0["uuid"] })
        var id = UUID().uuidString.lowercased()
        while taken.contains(id) { id = UUID().uuidString.lowercased() }
        document["pendingCleanup"] = reserved + [["providerId": provider, "uuid": id]]
        return id
    }

    mutating func addProfile(provider: String, id: String, options: [String: Any], route: [String: Any]?) throws {
        try requireConsistentAccounts()
        guard Self.provider(provider) == provider, canClean(id),
              pendingCleanup.contains(where: { $0["uuid"] == id && $0["providerId"] == provider }) else {
            throw SessionError(message: "账号资料预留已失效。")
        }
        let alias = Self.text(options["alias"])
        var row: [String: Any] = [
            "uuid": id, "providerId": provider, "alias": alias.isEmpty ? "待登录账号" : alias,
            "autoAlias": alias.isEmpty, "createdAtMs": Int64(Date.now.timeIntervalSince1970 * 1_000),
            "authState": "logged_out", "hasUnreadReply": false, "taskNotifications": false,
            "fingerprintHistory": [Any](), "taskNoticeKeys": [String]()
        ]
        row["language"] = try Self.cleanLanguage(Self.text(options["language"]))
        row["timezone"] = try Self.cleanTimezone(Self.text(options["timezone"]))
        let group = try Self.cleanGroup(Self.text(options["group"]))
        row["group"] = group
        row["proxy"] = route
        accounts.append(row)
        if group != nil { document["accountGroups"] = groups }
        finishRemoval(id: id)
    }

    mutating func edit(provider: String, id: String, alias: String, group: String?, timezone: String?, language: String?) throws {
        let alias = Self.text(alias)
        guard !alias.isEmpty else { throw SessionError(message: "账号别名不能为空") }
        try requireConsistentAccounts()
        let index = try index(provider: provider, id: id)
        if accounts[index]["alias"] as? String != alias {
            accounts[index]["alias"] = alias
            accounts[index]["autoAlias"] = false
        }
        if let group { accounts[index]["group"] = try Self.cleanGroup(group) }
        if let timezone { accounts[index]["timezone"] = try Self.cleanTimezone(timezone) }
        if let language { accounts[index]["language"] = try Self.cleanLanguage(language) }
        document["accountGroups"] = groups
    }

    mutating func deleteGroup(provider: String, name: String) throws {
        guard Self.provider(provider) != nil, let name = try Self.cleanGroup(name) else {
            throw SessionError(message: "无分组不可删除")
        }
        try requireConsistentAccounts()
        let count = accounts.filter { $0["providerId"] as? String == provider && $0["group"] as? String == name }.count
        guard count == 0 else { throw SessionError(message: "分组还有 \(count) 个账号，请先移出后再删除。") }
        var updated = groups
        updated[provider]?.removeAll { $0 == name }
        document["accountGroups"] = updated
    }

    mutating func reorder(provider: String, ids: [String]) throws {
        guard Self.provider(provider) != nil else { throw SessionError(message: "未知服务") }
        try requireConsistentAccounts()
        let current = accounts.filter { $0["providerId"] as? String == provider }
        let rows = Dictionary(uniqueKeysWithValues: current.compactMap { row in
            (row["uuid"] as? String).map { ($0, row) }
        })
        guard ids.count == current.count, Set(ids) == Set(rows.keys) else {
            throw SessionError(message: "排序列表与账号列表不一致")
        }
        let first = accounts.firstIndex { $0["providerId"] as? String == provider } ?? accounts.count
        accounts.removeAll { $0["providerId"] as? String == provider }
        accounts.insert(contentsOf: ids.compactMap { rows[$0] }, at: first)
    }

    var pendingCleanup: [[String: String]] {
        let pending = (document["pendingCleanup"] ?? document["pending_cleanup"]) as? [Any] ?? []
        return pending.compactMap { item in
            if let row = item as? [String: Any],
               let uuid = Self.uuid(row["uuid"] ?? row["accountUuid"] ?? row["id"]),
               let provider = Self.provider(row["providerId"] ?? row["provider_id"] ?? "muse") {
                return ["uuid": uuid, "providerId": provider]
            }
            return Self.uuid(item).map { ["uuid": $0, "providerId": "muse"] }
        }
    }

    mutating func stageRemoval(provider: String, id: String) throws {
        try requireConsistentAccounts()
        let index = try index(provider: provider, id: id)
        guard let uuid = accounts[index]["uuid"] as? String else { throw SessionError(message: "账号 UUID 无效。") }
        document["accountGroups"] = groups
        document["pendingCleanup"] = pendingCleanup + [["providerId": provider, "uuid": uuid]]
        document.removeValue(forKey: "pending_cleanup")
        accounts.remove(at: index)
        let last = document["lastCommitted"] ?? document["last_committed"] ?? document["lastOpened"] ?? document["last_opened"]
        let lastUUID = (last as? [String: Any]).flatMap { Self.uuid($0["uuid"] ?? $0["accountUuid"] ?? $0["id"]) }
            ?? Self.uuid(last)
        if lastUUID == uuid {
            for key in ["lastCommitted", "last_committed", "lastOpened", "last_opened"] { document.removeValue(forKey: key) }
        }
    }

    func canClean(_ id: String) -> Bool {
        !accounts.contains { $0["uuid"] as? String == id }
    }

    mutating func finishRemoval(id: String) {
        document["pendingCleanup"] = pendingCleanup.filter { $0["uuid"] != id }
        document.removeValue(forKey: "pending_cleanup")
    }

    mutating func resolveConflict(provider: String, id: String) throws {
        guard let uuid = Self.uuid(id), Self.provider(provider) != nil,
              !pendingCleanup.contains(where: { $0["uuid"] == uuid }) else {
            throw SessionError(message: "账号归属或清理状态无效")
        }
        let matching = accounts.indices.filter { accounts[$0]["uuid"] as? String == uuid }
        guard matching.count > 1, let keep = matching.first(where: { accounts[$0]["providerId"] as? String == provider }) else {
            throw SessionError(message: "未找到需要保留的账号")
        }
        var used = Set(accounts.compactMap { $0["uuid"] as? String } + pendingCleanup.compactMap { $0["uuid"] })
        for index in matching where index != keep {
            var id = UUID().uuidString.lowercased()
            while !used.insert(id).inserted { id = UUID().uuidString.lowercased() }
            accounts[index]["uuid"] = id
            accounts[index]["authState"] = "logged_out"
            accounts[index].removeValue(forKey: "auth_state")
            for key in ["hasUnreadReply", "lastMuseThread", "museUnreadCounts", "museUnreadStatus", "pendingApprovalCount",
                        "quotaDetail", "quotaText", "quotaPercent", "quotaObservation", "taskNoticeKeys", "lastTaskReplyAtMs"] {
                accounts[index].removeValue(forKey: key)
            }
            if var proxy = accounts[index]["proxy"] as? [String: Any], proxy["credentialRef"] is String {
                proxy["credentialRef"] = "proxy-restore-\(id)"
                accounts[index]["proxy"] = proxy
            }
        }
        for key in ["lastCommitted", "last_committed", "lastOpened", "last_opened"] {
            let last = document[key]
            let lastUUID = (last as? [String: Any]).flatMap { Self.uuid($0["uuid"] ?? $0["accountUuid"] ?? $0["id"]) } ?? Self.uuid(last)
            if lastUUID == uuid { document[key] = ["providerId": provider, "uuid": uuid] }
        }
    }

    func save(_ url: URL) throws {
        var root = document
        root["version"] = 2
        root["accounts"] = accounts
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let bytes = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        #if os(iOS)
        try bytes.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try bytes.write(to: url, options: .atomic)
        #endif
    }

    func index(provider: String, id: String) throws -> Int {
        let pending = (document["pendingCleanup"] ?? document["pending_cleanup"]) as? [Any] ?? []
        guard let uuid = Self.uuid(id),
              !pending.contains(where: { item in
                  if let row = item as? [String: Any] { return Self.uuid(row["uuid"] ?? row["accountUuid"] ?? row["id"]) == uuid }
                  return Self.uuid(item) == uuid
              }),
              let index = accounts.firstIndex(where: { $0["uuid"] as? String == uuid && $0["providerId"] as? String == provider }) else {
            throw SessionError(message: "未找到可修改的账号记录")
        }
        return index
    }

    func requireConsistentAccounts() throws {
        guard Set(accounts.compactMap { $0["uuid"] as? String }).count == accounts.count else {
            throw SessionError(message: "请先处理账号 UUID 归属冲突。")
        }
    }

    private static func uuid(_ input: Any?) -> String? {
        UUID(uuidString: text(input))?.uuidString.lowercased()
    }

    private static func provider(_ input: Any?) -> String? {
        let value = text(input).lowercased()
        return ["muse", "hark"].contains(value) ? value : nil
    }

    private static func text(_ input: Any?) -> String {
        (input as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func cleanGroup(_ value: String) throws -> String? {
        let value = text(value)
        guard value.unicodeScalars.count <= 32,
              !value.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
            throw SessionError(message: "分组名称不能超过 32 个字符或包含控制字符")
        }
        return value.isEmpty ? nil : value
    }

    static func cleanTimezone(_ value: String) throws -> String? {
        let value = text(value)
        if value.isEmpty { return nil }
        guard value.utf8.count <= 96, value.range(of: #"^[A-Za-z0-9/_+\-]+$"#, options: .regularExpression) != nil,
              value == "UTC" || value == "GMT" || (value.contains("/") && value.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty }) else {
            throw SessionError(message: "请输入有效的 IANA 时区，例如 Asia/Shanghai")
        }
        return value
    }

    static func cleanLanguage(_ value: String) throws -> String? {
        if value.isEmpty { return nil }
        guard ["zh-CN", "zh-TW", "en-US", "ja-JP", "ko-KR"].contains(value) else {
            throw SessionError(message: "不支持此账号语言")
        }
        return value
    }
}
