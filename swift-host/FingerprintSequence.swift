import Foundation

// Feature order and smoothing constants follow lmfpd 0.2.0 (Ikaleio/lm-detector, MIT).
enum FingerprintSequence {
    private static let digits = try? NSRegularExpression(pattern: "[0-9]+")
    private static let dimension = 355

    static func numbers(_ text: String) -> [Int] {
        guard let digits else { return [] }
        var longest: [Int] = []
        var current: [Int] = []
        var end = text.startIndex
        for match in digits.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            if !current.isEmpty && text[end..<range.lowerBound].unicodeScalars.contains(where: isLetter) {
                if current.count > longest.count { longest = current }
                current.removeAll(keepingCapacity: true)
            }
            let cleaned = text[range].drop(while: { $0 == "0" })
            if cleaned.count <= 3, let value = Int(cleaned), (1...dimension).contains(value) { current.append(value) }
            end = range.upperBound
        }
        return current.count > longest.count ? current : longest
    }

    private static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: return true
        default: return false
        }
    }

    static func accepted(_ text: String, expected: Int) -> [Int]? {
        guard (292...332).contains(expected) else { return nil }
        let parsed = numbers(text)
        guard parsed.count >= max(80, Int(ceil(Double(expected) * 0.55))) else { return nil }
        return parsed
    }

    static func frequency(_ numbers: [Int]) -> [[Double]] {
        var marginal = [Double](repeating: 0.5, count: dimension)
        var trailing = [Double](repeating: 0.5, count: 10)
        for number in numbers {
            marginal[number - 1] += 1
            trailing[number % 10] += 1
        }
        var ordered: [Double] = []
        var start = 0
        for index in 0..<4 {
            let length = numbers.count / 4 + (index < numbers.count % 4 ? 1 : 0)
            var bins = [Double](repeating: 0.5, count: 16)
            for value in numbers[start..<(start + length)] { bins[(value - 1) * 16 / dimension] += 1 }
            ordered += hellinger(bins)
            start += length
        }
        ordered += hellinger(trailing)
        return [hellinger(marginal), ordered]
    }

    static func positional(_ numbers: [Int]) -> [[Double]] {
        frequency(numbers) + [positionKernel(numbers), transitions(numbers)]
    }

    static func isModelLike(_ samples: [[Int]]) -> Bool {
        let measurements = samples.map { sample -> (Double, Double) in
            let values = sample.map(Double.init)
            let centered = values.map { $0 - mean(values) }
            let variance = mean(centered.map { $0 * $0 })
            let steps = values.count - 1
            let correlation = variance == 0 ? 1 : dot(Array(centered.dropFirst()), Array(centered.dropLast())) / Double(steps) / variance
            let small = fraction(steps) { abs(values[$0 + 1] - values[$0]) <= 20 }
            return (correlation, small)
        }
        return median(measurements.map { $0.0 }) <= -0.23 || median(measurements.map { $0.1 }) <= 0.05
    }

    private static func hellinger(_ counts: [Double]) -> [Double] {
        let total = counts.reduce(0, +)
        return counts.map { sqrt($0 / total) }
    }

    private static func positionKernel(_ values: [Int]) -> [Double] {
        var result = [Double](repeating: 0, count: 102)
        let length = Double(values.count)
        for (index, number) in values.enumerated() {
            let t = (Double(index) + 0.5) * 2 / length - 1
            let basis = [t, 0.5 * (3 * t * t - 1), 0.5 * (5 * t * t * t - 3 * t)]
            for bin in 0..<24 {
                let point = 1 + Double(bin) * 354 / 23
                let difference = (Double(number) - point) / 20
                let weight = exp(-0.5 * difference * difference)
                for (order, value) in basis.enumerated() { result[bin * 3 + order] += weight * value / length }
            }
            for (order, value) in basis.enumerated() {
                result[(24 + number % 10) * 3 + order] += value / length
            }
        }
        return result
    }

    private static func centered(_ symbols: [Int], bins: Int) -> [Double] {
        var counts = [Double](repeating: 0.5, count: bins * bins)
        for (left, right) in zip(symbols, symbols.dropFirst()) { counts[left * bins + right] += 1 }
        let total = Double(symbols.count - 1) + 0.5 * Double(counts.count)
        let joint = counts.map { $0 / total }
        let rows = (0..<bins).map { row in
            let start = row * bins
            return joint[start..<(start + bins)].reduce(0, +)
        }
        let columns = (0..<bins).map { column in (0..<bins).reduce(0.0) { $0 + joint[$1 * bins + column] } }
        return joint.indices.map { joint[$0] - rows[$0 / bins] * columns[$0 % bins] }
    }

    private static func transitions(_ numbers: [Int]) -> [Double] {
        let values = numbers.map(Double.init)
        let center = mean(values)
        let deviations = values.map { $0 - center }
        let scale = max(1, sqrt(mean(deviations.map { $0 * $0 })))
        let normalized = deviations.map { $0 / scale }
        var output: [Double] = []
        for lag in [1, 2, 3, 5, 8, 13, 21, 34] {
            let count = values.count - lag
            let change = (0..<count).map { values[$0 + lag] - values[$0] }
            let correlationSum = (0..<count).reduce(0.0) { (sum: Double, index: Int) in
                let product = normalized[index + lag] * normalized[index]
                return sum + product
            }
            let correlation = correlationSum / Double(count)
            output += [correlation, mean(change.map(abs)) / 355,
                fraction(count) { change[$0] > 0 }, fraction(count) { change[$0] == 0 },
                fraction(count) { abs(change[$0]) <= 5 }, fraction(count) { abs(change[$0]) <= 20 }]
        }
        output += centered(numbers.map { ($0 - 1) * 8 / dimension }, bins: 8)
        output += centered(numbers.map { $0 % 10 }, bins: 10)
        let changes = zip(values.dropFirst(), values).map { $0.0 - $0.1 }
        let normalizedSteps = zip(normalized.dropFirst(), normalized).map { abs($0.0 - $0.1) }
        func sign(_ x: Double) -> Int { x > 0 ? 1 : x < 0 ? -1 : 0 }
        output += [fraction(changes.count - 1) { sign(changes[$0 + 1]) == sign(changes[$0]) },
            fraction(changes.count - 1) { changes[$0 + 1] == changes[$0] },
            fraction(changes.count) { numbers[$0] % 10 == numbers[$0 + 1] % 10 },
            fraction(changes.count) { normalizedSteps[$0] > 1 }, fraction(changes.count) { normalizedSteps[$0] > 2 }]
        let buckets = numbers.map { ($0 - 1) * 16 / dimension }
        for width in [4, 8, 16] {
            let windows = buckets.count - width + 1
            let distinct = (0..<windows).reduce(0) { $0 + Set(buckets[$1..<($1 + width)]).count }
            output.append(Double(distinct) / Double(windows * width))
        }
        return output
    }

    private static func fraction(_ count: Int, _ matches: (Int) -> Bool) -> Double {
        Double((0..<count).reduce(0) { $0 + (matches($1) ? 1 : 0) }) / Double(count)
    }

    static func mean(_ values: [Double]) -> Double { values.reduce(0, +) / Double(values.count) }

    static func dot(_ left: [Double], _ right: [Double]) -> Double {
        zip(left, right).reduce(0) { $0 + $1.0 * $1.1 }
    }

    static func median(_ values: [Double]) -> Double {
        let ordered = values.sorted()
        let middle = ordered.count / 2
        return ordered.count % 2 == 1 ? ordered[middle] : (ordered[middle - 1] + ordered[middle]) / 2
    }
}
