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

    // Ikaleio/lm-detector at e305b9bee938135804541c45b03e3a5cfeac44b9.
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

    static func load() throws -> FingerprintDetector {
        let directory = "FingerprintResources"
        guard let bank = Bundle.main.url(forResource: "bank", withExtension: "json", subdirectory: directory),
              let detector = Bundle.main.url(forResource: "shared_detector", withExtension: "bin", subdirectory: directory) else {
            throw SessionError(message: "安装包缺少模型指纹参考库")
        }
        let bytes = try Data(contentsOf: detector, options: .mappedIfSafe)
        guard bytes.count == size,
              SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == digest else {
            throw SessionError(message: "模型指纹参考库校验失败")
        }
        return try FingerprintDetector(bank: Data(contentsOf: bank), binary: bytes)
    }
}
