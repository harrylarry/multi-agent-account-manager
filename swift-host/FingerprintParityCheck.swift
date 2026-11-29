import Foundation

// macOS command-line check against the original lmfpd 0.2.0 scorer.
@main
struct FingerprintParityCheck {
    static func main() throws {
        let paths = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0) }
        guard paths.count == 2 else { throw SessionError(message: "Expected bank JSON and verified detector paths") }
        let detector = try FingerprintDetector(bank: Data(contentsOf: paths[0]), binary: Data(contentsOf: paths[1]))
        var replies: [(text: String, expected: Int)] = []
        for sample in 0..<3 {
            let count = 300 + sample
            let values = (0..<count).map { index -> String in
                if index.isMultiple(of: 2) { return String(20 + (index * 17 + sample * 7) % 83) }
                return String(220 + (index * 29 + sample * 11) % 135)
            }
            replies.append((values.joined(separator: ", "), count))
        }
        let result = try detector.score(replies)
        guard result.status == "scored", result.samples == 3, result.model == "seed-2.1-turbo",
              result.family == "seed", let ppm = result.probabilityPPM, abs(ppm - 271_785) <= 3 else {
            throw SessionError(message: "Scorer differs from lmfpd 0.2.0: \(result)")
        }
        print("lmfpd 0.2.0 reference vector passed: \(ppm) probability PPM, \(result.samples) samples")
    }
}

struct SessionError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
