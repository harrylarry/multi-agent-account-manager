import CryptoKit
import CoreFoundation
import Foundation
import Network

struct MuseAccountReader {
    private struct Lease {
        let id: String
        let name: String
        let endpoint: String
    }

    private struct ControlError: Error {
        var status: Int?
        var invalidVmType = false
        var signedOut: Bool { status == 401 || status == 403 }
    }

    private static let origin = "https://muse.ai"
    private static let browser = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/"
    private let session: URLSession
    private let cookie: String
    private let timeout: TimeInterval

    init(cookies: [[String]], proxy: AccountProxyConfig?, uuid: String, timeout: TimeInterval) throws {
        let header = cookies.filter { $0.count == 2 }.map { $0[0] + "=" + $0[1] }.joined(separator: "; ")
        guard !header.isEmpty, header.utf8.allSatisfy({ (32...126).contains($0) }) else {
            throw SessionError(message: "该账号没有可用的 Muse 登录态。")
        }
        self.cookie = header
        self.timeout = timeout
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = min(15, timeout)
        config.timeoutIntervalForResource = timeout
        if let proxy {
            guard let route = AccountProxyApplier.buildConfiguration(cfg: proxy, uuid: uuid).0 else {
                throw SessionError(message: "账号代理配置或凭据不可用，已停止 Muse 查询。")
            }
            config.proxyConfigurations = [route]
        } else { config.connectionProxyDictionary = [:] }
        session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }

    func query(path: String, cancellation: QueryCancellation) async throws -> Data {
        defer { session.invalidateAndCancel() }
        return try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask { try await query(path: path) }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout))
                session.invalidateAndCancel()
                throw SessionError(message: "Muse 查询超时。")
            }
            group.addTask {
                while !cancellation.isCancelled { try await Task.sleep(for: .milliseconds(100)) }
                session.invalidateAndCancel()
                throw SessionError(message: "账号设置已变化，Muse 查询已停止。")
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw CancellationError() }
            try Task.checkCancellation()
            return result
        }
    }

    static func sessions(_ data: Data) throws -> [[String: Any]] {
        let payload = try JSONSerialization.jsonObject(with: data)
        let envelope = payload as? [String: Any] ?? [:]
        guard envelope["ok"] as? Bool != false, envelope["success"] as? Bool != false,
              envelope["error"] == nil || envelope["error"] is NSNull else {
            throw SessionError(message: "服务未返回会话列表")
        }
        let root = envelope["result"] ?? payload
        guard let rows = root as? [[String: Any]] ?? ["sessions", "items", "results"].compactMap({
            (root as? [String: Any])?[$0] as? [[String: Any]]
        }).first else { throw SessionError(message: "无法识别会话列表格式") }
        var seen = Set<UUID>()
        var result: [(row: [String: Any], archived: Bool, pinned: Bool, timestamp: UInt64, index: Int)] = []
        for (index, row) in rows.enumerated() {
            guard let uuid = field(row, ["id", "session_id", "sessionId"]).flatMap(UUID.init(uuidString:)) else {
                throw SessionError(message: "列表含有无法核对的会话标识")
            }
            guard seen.insert(uuid).inserted else { continue }
            let title = safeText(field(row, ["title", "name", "display_title", "displayTitle"]) ?? "无标题会话")
            let raw = ["updated_at_ms", "updatedAtMs", "updated_at", "updatedAt"].compactMap { key -> UInt64? in
                guard let number = row[key] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
                return UInt64(number.stringValue)
            }.first ?? 0
            let millis = raw < 1_000_000_000_000 ? raw * 1_000 : raw
            let timestamp = millis < 253_402_300_800_000 ? millis : 0
            let pinned = ["pinned", "is_pinned", "isPinned"].contains { isTrue(row[$0]) } ||
                field(row, ["pin_state", "pinState"])?.lowercased() == "pinned"
            let archived = ["archived", "is_archived", "isArchived"].contains { isTrue(row[$0]) } ||
                field(row, ["status", "state"])?.lowercased() == "archived"
            result.append((["id": uuid.uuidString.lowercased(), "title": title, "pinned": pinned, "archived": archived,
                            "updatedAtMs": timestamp == 0 ? NSNull() as Any : timestamp], archived, pinned, timestamp, index))
        }
        return result.sorted {
            if $0.archived != $1.archived { return !$0.archived }
            if $0.pinned != $1.pinned { return $0.pinned }
            return $0.timestamp == $1.timestamp ? $0.index < $1.index : $0.timestamp > $1.timestamp
        }.map { $0.row }
    }

    static func artifacts(_ data: Data, thread: UUID) throws -> [String: Any] {
        let payload = try JSONSerialization.jsonObject(with: data)
        let envelope = payload as? [String: Any] ?? [:]
        guard envelope["ok"] as? Bool != false, envelope["error"] == nil || envelope["error"] is NSNull else {
            throw SessionError(message: "服务未返回产物列表")
        }
        let root = envelope["result"] ?? payload
        guard let rows = root as? [[String: Any]] ?? ["artifacts", "items", "files", "results"].compactMap({
            (root as? [String: Any])?[$0] as? [[String: Any]]
        }).first else { throw SessionError(message: "无法核验产物列表结构") }
        var output: [String] = []
        var seen = Set<String>()
        var unscoped = 0
        for row in rows {
            let rawScopes = ["session_id", "thread_id"].compactMap { row[$0] as? String }
            let scopes = rawScopes.compactMap(UUID.init(uuidString:))
            guard !scopes.isEmpty, scopes.count == rawScopes.count else { unscoped += 1; continue }
            guard scopes.allSatisfy({ $0 == thread }) else { continue }
            guard let id = field(row, ["artifact_id", "id", "file_id"]) else { unscoped += 1; continue }
            guard seen.insert(id).inserted else { continue }
            guard let label = field(row, ["name", "title", "filename", "display_name"]),
                  !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { unscoped += 1; continue }
            let location = label.split(maxSplits: 1, omittingEmptySubsequences: false) { $0 == "?" || $0 == "#" }.first ?? ""
            let base = location.split(separator: "/", omittingEmptySubsequences: false).last ?? ""
            let name = safeText(base.trimmingCharacters(in: .whitespacesAndNewlines))
            if !name.isEmpty { output.append(name) }
            if output.count == 100 { break }
        }
        return ["names": output, "unscoped": unscoped]
    }

    private static func field(_ row: [String: Any], _ keys: [String]) -> String? {
        keys.lazy.compactMap { row[$0] as? String }.first { !$0.isEmpty }
    }

    private static func safeText(_ input: String) -> String {
        let scalars = input.unicodeScalars.filter { $0.properties.generalCategory != .control }
        return String(String.UnicodeScalarView(scalars.prefix(160)))
    }

    private static func isTrue(_ raw: Any?) -> Bool {
        guard let value = raw as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return false }
        return value.boolValue
    }

    private func query(path: String) async throws -> Data {
        let socket: URLSessionWebSocketTask
        do {
            let lease = try await assignVM()
            let token = try await control("/api/hatch/token", body: ["vmAddress": lease.endpoint, "vmName": lease.name])
            guard let auth = token["token"] as? String, !auth.isEmpty else { throw ControlError() }
            var notary = token["notary_token"] as? String
            if notary?.isEmpty != false, let result = try? await control("/api/hatch/noise-notary-token", body: ["vmName": lease.name]) {
                notary = (result["notaryToken"] as? String ?? result["notary_token"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            var components = URLComponents()
            components.scheme = "wss"
            components.host = "hatch.metaaivm.com"
            components.path = "/v1/noise"
            var params = [("vm_id", lease.id), ("auth_token", auth)]
            if let notary, !notary.isEmpty, !notary.hasPrefix("delegation.") { params.append(("notary_token", notary)) }
            params += [("app_id", "hatch-web"), ("request_id", UUID().uuidString.lowercased())]
            components.percentEncodedQuery = try params.map { name, value in
                let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
                guard let escaped = value.addingPercentEncoding(withAllowedCharacters: allowed) else { throw ControlError() }
                return name + "=" + escaped
            }.joined(separator: "&")
            guard let url = components.url else { throw ControlError() }
            var request = URLRequest(url: url, timeoutInterval: 10)
            request.setValue(Self.origin, forHTTPHeaderField: "Origin")
            request.setValue(Self.browser + "156.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
            socket = session.webSocketTask(with: request)
            socket.maximumMessageSize = 65_535
            socket.resume()
        } catch let error as ControlError where error.signedOut {
            throw SessionError(message: "Muse 登录已失效。")
        } catch {
            try Task.checkCancellation()
            throw SessionError(message: "无法连接 Muse 会话网关。")
        }
        defer { socket.cancel(with: .goingAway, reason: nil) }
        do {
            var transport = try await establishNoise(socket)
            let (stream, packets) = try transport.request(path: path)
            for packet in packets { try await socket.send(.data(packet)) }
            var status = 0
            var body = Data()
            while !Task.isCancelled {
                guard case .data(let message) = try await socket.receive(),
                      let reply = try transport.response(message), reply.stream == stream else { continue }
                if let value = reply.status { status = value }
                guard body.count + reply.body.count <= 2 * 1024 * 1024 else {
                    throw SessionError(message: "Muse 响应过大。")
                }
                body.append(reply.body)
                if reply.end {
                    guard (200..<300).contains(status) else {
                        throw SessionError(message: "Muse 请求失败（HTTP \(status)）")
                    }
                    return body
                }
            }
            throw CancellationError()
        } catch let error as SessionError { throw error }
        catch {
            try Task.checkCancellation()
            throw SessionError(message: "Muse 查询未完成。")
        }
    }

    private func establishNoise(_ socket: URLSessionWebSocketTask) async throws -> MuseTransport {
        var noise = MuseNoiseInitiator()
        let nonce = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let first = try MuseWire.encode([.init(number: 1, value: .bytes(nonce))])
        try await socket.send(.data(noise.message1(first)))
        guard case .data(let frame) = try await socket.receive() else { throw MuseNoiseError.truncated }
        let attestation = try noise.readMessage2(frame)
        if let fields = try? MuseWire.decode(attestation), fields.bytes(1) != nil,
           let mode = fields.integer(2), [1, 2].contains(mode), fields.bytes(3)?.count == 32 {
            throw SessionError(message: "Muse 账号需要 CVM 网关凭据。")
        }
        try await socket.send(.data(noise.message3(Data())))
        let keys = try noise.split()
        return MuseTransport(send: keys.send, receive: keys.receive)
    }

    private func assignVM() async throws -> Lease {
        _ = try? await control("/api/hatch/vm/wake", body: ["vm_id": NSNull(), "retry_count": 0])
        var last = ControlError()
        for type in ["standard", "hatch_vm"] {
            do {
                let value = try await control("/api/hatch/lease-vm", body: ["vmType": type])
                guard value["status"] as? String == "assigned", let endpoint = value["gatewayUrl"] as? String,
                      !endpoint.isEmpty else { last = ControlError(); continue }
                let name = value["vmName"] as? String ?? ""
                let address = URLComponents(string: endpoint)
                let derived = address?.scheme == "wss" ? Self.vmName(address?.host) : nil
                let id = [value["vmId"] as? String, derived, name].compactMap { $0 }.first { !$0.isEmpty } ?? ""
                guard !id.isEmpty else { last = ControlError(); continue }
                return Lease(id: id, name: name.isEmpty ? id : name, endpoint: endpoint)
            } catch let error as ControlError {
                if error.signedOut { throw error }
                last = error
            }
        }
        guard last.invalidVmType else { throw last }
        let current = try await control("/api/session?vm_state=live", body: nil)
        guard let id = current["vm_id"] as? String, !id.isEmpty, id.utf8.count <= 128,
              let endpoint = current["endpoint_url"] as? String, let address = URLComponents(string: endpoint),
              ["wss", "https"].contains(address.scheme ?? ""), address.user == nil, address.password == nil,
              address.query == nil, address.fragment == nil, address.port == nil || address.port == 443,
              Self.vmName(address.host, min: 1, max: 128) != nil,
              id.utf8.allSatisfy({ Self.isLabel($0) || $0 == 95 }) else { throw ControlError() }
        if (current["vm_state"] as? String)?.lowercased() != "running" {
            _ = try? await control("/api/hatch/vm/wake", body: ["vm_id": id, "retry_count": 1])
        }
        return Lease(id: id, name: id, endpoint: endpoint)
    }

    private static func vmName(_ host: String?, min: Int = 8, max: Int = 64) -> String? {
        let suffix = ".metaaivm.com"
        guard let host = host?.lowercased(), host.hasSuffix(suffix) else { return nil }
        let name = host.dropLast(suffix.count)
        guard (min...max).contains(name.utf8.count), name.utf8.allSatisfy(isLabel) else { return nil }
        return String(name)
    }

    private static func isLabel(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 45
    }

    private func control(_ path: String, body: [String: Any]?) async throws -> [String: Any] {
        guard let url = URL(string: Self.origin + path) else { throw ControlError() }
        var request = URLRequest(url: url)
        if let body {
            request.httpMethod = "POST"
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let fields = ["Content-Type": "application/json", "Accept": "application/json",
                      "Accept-Language": "en-US,en;q=0.9,zh-CN;q=0.8", "Cookie": cookie,
                      "Origin": Self.origin, "Referer": Self.origin + "/",
                      "User-Agent": Self.browser + "136.0.0.0 Safari/537.36",
                      "Sec-Ch-Ua": "\"Chromium\";v=\"136\", \"Google Chrome\";v=\"136\", \"Not.A/Brand\";v=\"99\"",
                      "Sec-Ch-Ua-Mobile": "?0", "Sec-Ch-Ua-Platform": "\"macOS\"",
                      "Sec-Fetch-Site": "same-origin", "Sec-Fetch-Mode": "cors", "Sec-Fetch-Dest": "empty"]
        for (name, value) in fields { request.setValue(value, forHTTPHeaderField: name) }
        let attempts = body == nil ? 1 : 3
        for attempt in 0..<attempts {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(300 * attempt)) }
            do {
                let (bytes, response) = try await session.bytes(for: request)
                guard let status = (response as? HTTPURLResponse)?.statusCode else { throw ControlError() }
                if status == 401 || status == 403 { throw ControlError(status: status) }
                if [429, 502, 503, 504].contains(status), attempt + 1 < attempts { continue }
                var buffer = Data()
                for try await byte in bytes {
                    guard buffer.count < 2 * 1024 * 1024 else { throw ControlError(status: status) }
                    buffer.append(byte)
                }
                let values = (try? JSONSerialization.jsonObject(with: buffer)) as? [String: Any] ?? [:]
                guard (200..<300).contains(status) else {
                    throw ControlError(status: status, invalidVmType: status == 400 && (values["error"] as? String) == "Invalid vmType")
                }
                return values
            } catch let error as ControlError { throw error }
            catch {
                try Task.checkCancellation()
                if attempt + 1 == attempts { throw ControlError() }
            }
        }
        throw ControlError()
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
