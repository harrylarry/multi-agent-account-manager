import Foundation

// Swift port of the frozen detector and calibration from lmfpd 0.2.0
// (Ikaleio/lm-detector, MIT). Reference matrices are decoded, never executed.
struct FingerprintDetector {
    struct Model: Decodable {
        let id: String
        let family: String
        let response_count: Double
    }

    struct Bank: Decodable {
        let built_at: String
        let models: [Model]
    }

    struct Verdict {
        var status = "indeterminate"
        var model: String?
        var family: String?
        var probabilityPPM: Int?
        var samples: Int
        var method = "shared-detector-v2"
    }

    private struct Scale {
        let mean: [Double]
        let scale: [Double]

        func apply(_ input: [Double]) -> [Double] {
            input.indices.map { (input[$0] - mean[$0]) / scale[$0] }
        }
    }

    private struct FeatureBank {
        let scale: Scale
        let nuisanceBasis: [[Double]]
        let centroids: [[Double]]

        func projected(_ centered: [Double]) -> [Double] {
            let coefficients = nuisanceBasis.map { FingerprintSequence.dot(centered, $0) }
            return FingerprintDetector.unit(centered.indices.map { index in
                centered[index] - nuisanceBasis.indices.reduce(0) { $0 + coefficients[$1] * nuisanceBasis[$1][index] }
            })
        }
    }

    let bank: Bank
    let referenceSHA256: String
    private let head: [Scale]
    private let full: [Scale]
    private let lda: [[Double]]
    private let ldaBias: [Double]
    private let references: [[[Double]]]
    private let referenceNorms: [[Double]]
    private let marginal: FeatureBank
    private let ordered: FeatureBank
    private let environments: [[[Double]]]
    private let positions: [Scale]
    private let positionWeights: [[Double]]
    private let positionBias: [Double]
    private let frequencyBlend: Double
    private let positionBlend: Double
    private let temperature: Double?

    init(bank metadata: Data, binary: Data) throws {
        let invalid = SessionError(message: "模型指纹参考库与检测器无法匹配")
        let bank = try JSONDecoder().decode(Bank.self, from: metadata)
        self.bank = bank
        let source = try Binary(binary)
        let header = source.header
        let ids = bank.models.map(\.id)
        let count = ids.count
        guard (2...512).contains(count), Set(ids).count == count,
              header["schema"] as? String == "shared-detector-v2",
              header["bank_built_at"] as? String == bank.built_at,
              header["model_ids"] as? [String] == ids,
              try source.vector(header["response_counts"]) == bank.models.map(\.response_count),
              let sha = header["base_sha256"] as? String, sha.utf8.count == 64,
              let schema = header["ranker"] as? [String: Any], let banks = schema["bank"] as? [String: Any],
              let h = banks["hellinger"] as? [String: Any], let o = banks["ordered_blocks"] as? [String: Any],
              let positional = schema["positional"] as? [String: Any],
              let blend = schema["blend"] as? [String: Double], let frequency = blend["frequency"],
              let position = blend["positional"], frequency.isFinite, position.isFinite else { throw invalid }
        referenceSHA256 = sha
        head = try source.scales(schema["head_params"], dimensions: [355, 74])
        full = try source.scales(schema["full_params"], dimensions: [355, 74])
        lda = try source.rows(schema["lda_weights"], rows: count, cols: 429)
        ldaBias = try source.vector(schema["lda_bias"], size: count)
        guard let referenceGroups = schema["references"] as? [Any], referenceGroups.count == count,
              let environmentGroups = o["environment_centroids"] as? [Any], !environmentGroups.isEmpty else {
            throw invalid
        }
        let rows = try referenceGroups.map { try source.rows($0, cols: 429) }
        guard rows.allSatisfy({ !$0.isEmpty }) else { throw invalid }
        references = rows
        referenceNorms = rows.map { $0.map { FingerprintSequence.dot($0, $0) } }
        marginal = try source.bank(h, models: count, dimension: 355)
        ordered = try source.bank(o, models: count, dimension: 74)
        environments = try environmentGroups.map { try source.rows($0, rows: count, cols: 74) }
        positions = try source.scales(positional["params"], dimensions: [355, 74, 102, 220])
        positionWeights = try source.rows(positional["weights"], rows: count, cols: 751)
        positionBias = try source.vector(positional["bias"], size: count)
        frequencyBlend = frequency
        positionBlend = position
        if let calibration = header["calibration"] as? [String: Any],
           calibration["schema"] as? String == "shared-confidence-v2", calibration["method"] as? String == "ranking-temperature",
           let binding = calibration["binding"] as? [String: Any], binding["model_ids"] as? [String] == ids,
           binding["base_sha256"] as? String == sha,
           let reference = binding["reference_sha256"] as? String, reference == header["source_reference_sha256"] as? String,
           let value = calibration["tau"] as? Double, (0.001...1000).contains(value) {
            temperature = value
        } else { temperature = nil }
    }

    func score(_ replies: [(text: String, expected: Int)]) throws -> Verdict {
        let samples = replies.compactMap { FingerprintSequence.accepted($0.text, expected: $0.expected) }
        var verdict = Verdict(samples: samples.count)
        guard (1...3).contains(samples.count), FingerprintSequence.isModelLike(samples) else { return verdict }
        let blocks = samples.map(FingerprintSequence.frequency)
        let transformed = blocks.map { Self.transform($0, scales: full, weights: [0.75, 0.25]) }
        let ldaRows = samples.map { sample in
            let input = Self.transform(FingerprintSequence.frequency(Array(sample.prefix(128))), scales: head, weights: [0.75, 0.25])
            return Self.z(zip(lda, ldaBias).map { FingerprintSequence.dot($0.0, input) + $0.1 })
        }
        let linear = Self.z(Self.columnMean(ldaRows))
        let near = Self.z(references.indices.map { model in
            FingerprintSequence.median(transformed.map { input in
                let xx = FingerprintSequence.dot(input, input)
                let distances = references[model].indices.map { idx in
                    max(0, xx + referenceNorms[model][idx] - 2 * FingerprintSequence.dot(input, references[model][idx]))
                }.sorted()
                return -FingerprintSequence.mean(Array(distances.prefix(7)))
            })
        })
        let baselineScores = Self.z(Self.columnMean(blocks.map { self.baseline($0) }))
        let frequency = Self.z(linear.indices.map { 0.5 * linear[$0] + 0.25 * near[$0] + 0.25 * baselineScores[$0] })
        let position = Self.z(Self.columnMean(samples.map { sample in
            let blocks = FingerprintSequence.positional(sample)
            let input = Self.transform(blocks, scales: positions, weights: [0.6, 0.15, 0.125, 0.125])
            return Self.z(zip(positionWeights, positionBias).map { parameters in
                zip(parameters.0, input).reduce(parameters.1) { $0 + $1.0 * $1.1 }
            })
        }))
        let ranking = frequency.indices.map { frequencyBlend * frequency[$0] + positionBlend * position[$0] }
        guard ranking.allSatisfy(\.isFinite), let first = ranking.indices.first else {
            throw SessionError(message: "模型指纹评分无法核验")
        }
        let top = ranking.indices.dropFirst().reduce(first) { ranking[$1] > ranking[$0] ? $1 : $0 }
        verdict.status = samples.count == 3 ? "scored" : "partial"
        verdict.model = bank.models[top].id
        verdict.family = bank.models[top].family
        if samples.count == 3, let temperature {
            let maximum = ranking[top]
            let total = ranking.reduce(0) { $0 + exp(temperature * ($1 - maximum)) }
            verdict.probabilityPPM = Int((1_000_000 / total).rounded())
        }
        if samples.count < 3 { verdict.method = "shared-ranker-partial-v1" }
        return verdict
    }

    private func baseline(_ blocks: [[Double]]) -> [Double] {
        let marginalVector = marginal.projected(marginal.scale.apply(blocks[0]))
        let margins = Self.z(marginal.centroids.map { FingerprintSequence.dot(marginalVector, $0) })
        let orderedVector = ordered.scale.apply(blocks[1])
        let raw = Self.unit(orderedVector)
        let projected = ordered.projected(orderedVector)
        let templates = Self.z(ordered.centroids.indices.map { idx in
            environments.map { FingerprintSequence.dot(raw, $0[idx]) }.max() ?? 0
        })
        let nuisance = Self.z(ordered.centroids.map { FingerprintSequence.dot(projected, $0) })
        let orders = Self.z(templates.indices.map { 0.5 * templates[$0] + 0.5 * nuisance[$0] })
        return margins.indices.map { 0.5 * margins[$0] + 0.5 * orders[$0] }
    }

    private static func unit(_ vector: [Double]) -> [Double] {
        let size = max(1e-12, sqrt(FingerprintSequence.dot(vector, vector)))
        return vector.map { $0 / size }
    }

    private static func z(_ values: [Double]) -> [Double] {
        let center = FingerprintSequence.mean(values)
        let deviations = values.map { $0 - center }
        let sd = max(1e-12, sqrt(FingerprintSequence.mean(deviations.map { $0 * $0 })))
        return deviations.map { $0 / sd }
    }

    private static func columnMean(_ rows: [[Double]]) -> [Double] {
        guard let first = rows.first else { return [] }
        return first.indices.map { index in rows.reduce(0) { $0 + $1[index] } / Double(rows.count) }
    }

    private static func transform(_ blocks: [[Double]], scales: [Scale], weights: [Double]) -> [Double] {
        blocks.indices.flatMap { index in
            let weight = sqrt(weights[index])
            return unit(scales[index].apply(blocks[index])).map { $0 * weight }
        }
    }

    private struct Binary {
        let header: [String: Any]
        let data: Data
        let bytesPerPlane: Int
        let offset: Int
        let invalid = SessionError(message: "检测器参数格式无法核验")

        init(_ data: Data) throws {
            self.data = data
            let bad = SessionError(message: "检测器文件头无法读取")
            guard data.count >= 4 else { throw bad }
            let size = data.prefix(4).enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
            let start = (size + 7) / 4 * 4
            guard size <= data.count - 4, start <= data.count, (data.count - start) % 4 == 0,
                  let header = try JSONSerialization.jsonObject(with: data[4..<(4 + size)]) as? [String: Any] else { throw bad }
            self.header = header
            offset = start
            bytesPerPlane = (data.count - start) / 4
        }

        func vector(_ raw: Any?, size: Int? = nil) throws -> [Double] {
            let result: [Double]
            if let row = raw as? [String: Int], let begin = row["$f32"], let length = row["n"] {
                guard begin >= 0, length >= 0, begin <= bytesPerPlane, length <= bytesPerPlane - begin,
                      size == nil || size == length else { throw invalid }
                result = (begin..<(begin + length)).map { index in
                    let i = offset + index
                    let first = UInt32(data[i])
                    let second = UInt32(data[i + bytesPerPlane]) << 8
                    let third = UInt32(data[i + 2 * bytesPerPlane]) << 16
                    let fourth = UInt32(data[i + 3 * bytesPerPlane]) << 24
                    return Double(Float(bitPattern: first | second | third | fourth))
                }
            } else if let numbers = raw as? [Double] {
                result = numbers
            } else { throw invalid }
            guard (size == nil || size == result.count), result.allSatisfy(\.isFinite) else { throw invalid }
            return result
        }

        func rows(_ value: Any?, rows expected: Int? = nil, cols: Int) throws -> [[Double]] {
            guard let raw = value as? [Any], expected == nil || expected == raw.count else { throw invalid }
            return try raw.map { try vector($0, size: cols) }
        }

        func scales(_ value: Any?, dimensions: [Int]) throws -> [Scale] {
            guard let fields = value as? [[String: Any]], fields.count == dimensions.count else { throw invalid }
            return try zip(fields, dimensions).map { try scale($0.0, mean: "mean", deviation: "scale", dimension: $0.1) }
        }

        func bank(_ row: [String: Any], models: Int, dimension: Int) throws -> FeatureBank {
            try FeatureBank(scale: scale(row, mean: "feature_mean", deviation: "feature_scale", dimension: dimension),
                nuisanceBasis: rows(row["nuisance_basis"], cols: dimension),
                centroids: rows(row["centroids"], rows: models, cols: dimension))
        }

        private func scale(_ row: [String: Any], mean: String, deviation: String, dimension: Int) throws -> Scale {
            let values = try vector(row[deviation], size: dimension)
            guard values.allSatisfy({ $0 > 0 }) else { throw invalid }
            return try Scale(mean: vector(row[mean], size: dimension), scale: values)
        }
    }
}
