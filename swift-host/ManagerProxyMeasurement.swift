import CoreFoundation
import Foundation
import Network

enum ManagerProxyMeasurement {
    static func run(route: ProxyConfiguration, provider: String, inspect: Bool,
                    cancellation: QueryCancellation, probe: DiagnosticProbe? = nil) async throws -> [String: Any] {
        let roots = ["muse": "https://muse.ai/", "hark": "https://app.hark.com/"]
        guard let source = roots[provider], let root = URL(string: source) else {
            throw SessionError(message: "服务标识无效")
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 15
        configuration.waitsForConnectivity = false
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.proxyConfigurations = [route]
        let session = URLSession(configuration: configuration, delegate: NoRedirect(probe: probe), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        return try await withThrowingTaskGroup(of: [String: Any].self) { group in
            group.addTask {
                if !inspect { return try await measure(root, session: session).get() }
                async let latency = measure(root, session: session)
                async let exit = inspectExit(session: session)
                let (connection, lookup) = await (latency, exit)
                var result: [String: Any] = ["milliseconds": NSNull(), "status": NSNull(), "reachabilityError": NSNull(),
                                            "exit": NSNull(), "exitError": NSNull()]
                switch connection {
                case .success(let values): result.merge(values) { _, new in new }
                case .failure(let error): result["reachabilityError"] = error.localizedDescription
                }
                switch lookup {
                case .success(let exit): result["exit"] = exit
                case .failure(let error): result["exitError"] = error.localizedDescription
                }
                return result
            }
            group.addTask {
                while !cancellation.isCancelled { try await Task.sleep(for: .milliseconds(100)) }
                throw SessionError(message: "代理操作已停止")
            }
            defer { group.cancelAll() }
            guard let result = try await group.next(), !cancellation.isCancelled else {
                throw SessionError(message: "代理操作已停止")
            }
            try Task.checkCancellation()
            return result
        }
    }

    private static func measure(_ root: URL, session: URLSession) async -> Result<[String: Any], SessionError> {
        var request = URLRequest(url: root)
        request.httpMethod = "HEAD"
        let start = ProcessInfo.processInfo.systemUptime
        do {
            let (_, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw SessionError(message: "代理 HTTPS 回执无效") }
            return .success(["milliseconds": Int((ProcessInfo.processInfo.systemUptime - start) * 1_000),
                             "status": http.statusCode])
        } catch {
            return .failure(SessionError(message: "代理 HTTPS \((error as? URLError)?.code == .timedOut ? "超时" : "连接失败")"))
        }
    }

    private static func inspectExit(session: URLSession) async -> Result<[String: Any], SessionError> {
        do {
            guard let url = URL(string: "https://api.ipquery.io/?format=json") else {
                throw SessionError(message: "出口检测地址无效")
            }
            let (bytes, response) = try await session.bytes(from: url)
            guard let http = response as? HTTPURLResponse else { throw SessionError(message: "出口检测回执无效") }
            guard (200..<300).contains(http.statusCode) else { throw SessionError(message: "出口检测 HTTP \(http.statusCode)") }
            var data = Data()
            for try await byte in bytes {
                guard data.count < 32 * 1024 else { throw SessionError(message: "出口检测响应过大") }
                data.append(byte)
            }
            guard let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                throw SessionError(message: "出口检测响应格式无效")
            }
            guard let exit = exitReport(payload) else { throw SessionError(message: "未取得可核验的出口地址") }
            return .success(exit)
        } catch let error as SessionError { return .failure(error) }
        catch { return .failure(SessionError(message: "出口检测连接失败")) }
    }

    static func exitReport(_ payload: [String: Any]) -> [String: Any]? {
        guard let ip = payload["ip"] as? String else { return nil }
        let address: String
        if let v4 = IPv4Address(ip) { address = v4.debugDescription }
        else if let v6 = IPv6Address(ip), !ip.contains("%") { address = v6.debugDescription }
        else { return nil }
        let location = payload["location"] as? [String: Any] ?? [:]
        let risk = payload["risk"] as? [String: Any] ?? [:]
        var result: [String: Any] = ["ip": address]
        for (key, field) in [("country", "country"), ("region", "state"), ("city", "city")] {
            let text = (location[field] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let text, !text.isEmpty, !text.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
                result[key] = String(String.UnicodeScalarView(text.unicodeScalars.prefix(96)))
            } else { result[key] = NSNull() }
        }
        for key in ["proxy", "datacenter", "vpn", "tor"] {
            if let value = risk["is_" + key] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() {
                result[key] = value.boolValue
            } else { result[key] = NSNull() }
        }
        return result
    }

    static func timingMilliseconds(start: Date?, end: Date?) -> Int? {
        guard let start, let end else { return nil }
        let seconds = end.timeIntervalSince(start)
        guard (0...3_600).contains(seconds) else { return nil }
        return Int((seconds * 1_000).rounded())
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        let probe: DiagnosticProbe?

        init(probe: DiagnosticProbe?) {
            self.probe = probe
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            guard let probe else { return }
            for transaction in metrics.transactionMetrics.prefix(4) {
                let timings: [(DiagnosticStage, Date?, Date?)] = [
                    (.networkDNS, transaction.domainLookupStartDate, transaction.domainLookupEndDate),
                    (.networkConnect, transaction.connectStartDate, transaction.connectEndDate),
                    (.networkTLS, transaction.secureConnectionStartDate, transaction.secureConnectionEndDate),
                    (.networkRequest, transaction.requestStartDate, transaction.requestEndDate),
                    (.networkResponse, transaction.responseStartDate, transaction.responseEndDate),
                ]
                for (stage, start, end) in timings {
                    if let elapsed = ManagerProxyMeasurement.timingMilliseconds(start: start, end: end) {
                        probe.record(stage, .observed, elapsed: elapsed)
                    }
                }
            }
        }
    }
}
