import CryptoKit
import Foundation

enum FingerprintReference {
    struct Challenge {
        let expected: Int
        let prompt: String
    }

    private struct Templates: Decodable {
        let languages: [Language]
    }

    private struct Language: Decodable {
        let space: String
        let openings: [String]
        let actions: [String]
        let request: String
        let rules: String
        let endings: [String]
        let separators: [String]
        let start: String
    }

    private static let revision = "e305b9bee938135804541c45b03e3a5cfeac44b9"
    private static let digest = "56186cb57b994d1a7d3a5f6413c8934498b5c98fe701d9f46a4ff4e92668f16c"
    private static let size = 5_655_280

    static func challenges() throws -> [Challenge] {
        guard let file = Bundle.main.url(forResource: "templates", withExtension: "json", subdirectory: "FingerprintResources") else {
            throw SessionError(message: "找不到模型指纹检测题库")
        }
        let templates = try JSONDecoder().decode(Templates.self, from: Data(contentsOf: file))
        var result: [Challenge] = []
        for count in Array(292...332).shuffled().prefix(3) {
            guard let language = templates.languages.randomElement(), let greeting = language.openings.randomElement(),
                  let action = language.actions.randomElement(), let ending = language.endings.randomElement(),
                  let separator = language.separators.randomElement() else {
                throw SessionError(message: "模型指纹检测题库无效")
            }
            let request = language.request.replacingOccurrences(of: "{action}", with: action)
                .replacingOccurrences(of: "{count}", with: String(count))
            let prompt = [greeting, request, language.rules, ending, separator, language.start].joined(separator: language.space)
            result.append(Challenge(expected: count, prompt: prompt))
        }
        return result
    }

    static func load() async throws -> FingerprintDetector {
        guard let bank = Bundle.main.url(forResource: "bank", withExtension: "json", subdirectory: "FingerprintResources") else {
            throw SessionError(message: "找不到模型指纹参考库清单")
        }
        let directory = URL.cachesDirectory.appending(path: "DiehaoFingerprint", directoryHint: .isDirectory)
        let cached = directory.appending(path: "shared-detector-" + revision + ".bin")
        let bytes: Data
        if let local = try? Data(contentsOf: cached), verified(local) {
            bytes = local
        } else {
            bytes = try await download()
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? bytes.write(to: cached, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        try Task.checkCancellation()
        return try FingerprintDetector(bank: Data(contentsOf: bank), binary: bytes)
    }

    private static func download() async throws -> Data {
        guard let url = URL(string: "https://raw.githubusercontent.com/Ikaleio/lm-detector/" + revision + "/data/shared_detector.bin") else {
            throw SessionError(message: "模型指纹参考库地址无效")
        }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 40
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (stream, response) = try await session.bytes(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw SessionError(message: "模型指纹参考库下载失败")
        }
        var data = Data(capacity: size)
        for try await byte in stream {
            guard data.count < size else { throw SessionError(message: "模型指纹参考库大小不符") }
            data.append(byte)
        }
        guard verified(data) else { throw SessionError(message: "模型指纹参考库校验失败") }
        return data
    }

    private static func verified(_ input: Data) -> Bool {
        input.count == size && SHA256.hash(data: input).map { String(format: "%02x", $0) }.joined() == digest
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
