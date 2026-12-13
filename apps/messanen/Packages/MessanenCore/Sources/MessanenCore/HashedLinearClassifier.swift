// Pure-Swift hashed character+word n-gram logistic classifier.
// INVARIANT: Uses deterministic FNV-1a 64-bit hashing (NEVER Swift.Hasher, whose seed randomizes
// per process), guaranteeing identical feature buckets between the main app trainer and the
// sandboxed ILMessageFilterExtension runtime. Fixed ~16 KB footprint, <1 ms inference.

import Foundation

public struct HashedLinearModel: Codable, Sendable, Equatable {
    public static let defaultDimension = 4096

    public var dimension: Int
    public var bias: Float
    public var weights: [Float]
    public var trainingExampleCount: Int
    public var validationAccuracy: Double

    public init(
        dimension: Int = HashedLinearModel.defaultDimension,
        bias: Float = 0,
        weights: [Float]? = nil,
        trainingExampleCount: Int = 0,
        validationAccuracy: Double = 0
    ) {
        self.dimension = dimension
        self.bias = bias
        self.weights = weights ?? Array(repeating: 0, count: dimension)
        self.trainingExampleCount = trainingExampleCount
        self.validationAccuracy = validationAccuracy
    }

    private enum CodingKeys: String, CodingKey {
        case dimension, bias, weights, trainingExampleCount, validationAccuracy
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.dimension = try c.decode(Int.self, forKey: .dimension)
        self.bias = try c.decode(Float.self, forKey: .bias)
        self.weights = try c.decode([Float].self, forKey: .weights)
        self.trainingExampleCount = try c.decodeIfPresent(Int.self, forKey: .trainingExampleCount) ?? 0
        self.validationAccuracy = try c.decodeIfPresent(Double.self, forKey: .validationAccuracy) ?? 0
    }

    /// Returns P(spam) in [0, 1].
    public func predictSpamProbability(signals: MessageSignals) -> Double {
        guard dimension > 0, weights.count == dimension else { return 0.5 }
        let features = FeatureExtractor.extract(signals: signals, dimension: dimension)
        var logit = Double(bias)
        for (idx, val) in features {
            logit += Double(weights[idx]) * Double(val)
        }
        return Self.sigmoid(logit)
    }

    public static func sigmoid(_ x: Double) -> Double {
        if x >= 0 {
            let z = exp(-x)
            return 1.0 / (1.0 + z)
        } else {
            let z = exp(x)
            return z / (1.0 + z)
        }
    }
}

public enum FeatureExtractor {
    /// Deterministic FNV-1a 64-bit hash — process-independent across app and extension.
    @inline(__always)
    public static func fnv1a64(_ text: String) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return hash
    }

    /// Extracts sparse L2-normalized signed hashed feature vector for a message.
    public static func extract(signals: MessageSignals, dimension: Int) -> [(Int, Float)] {
        guard dimension > 0 else { return [] }
        var accum: [Int: Float] = [:]
        accum.reserveCapacity(192)

        func add(_ key: String, weight: Float = 1.0) {
            let h = fnv1a64(key)
            let idx = Int(h % UInt64(dimension))
            // Signed hashing (Weinberger et al.) reduces collision bias.
            let sign: Float = ((h >> 63) == 0) ? 1.0 : -1.0
            accum[idx, default: 0] += sign * weight
        }

        // 1. Word unigrams, Hebrew prefix-stripped stems, and word bigrams.
        let tokens = signals.tokens
        for i in tokens.indices {
            let tok = tokens[i]
            if tok.count >= 2 {
                add("w:\(tok)", weight: 1.3)
            }
            if let heStem = TextNormalizer.stripHebrewProclitic(tok) {
                add("hs:\(heStem)", weight: 1.1)
            }
            if i + 1 < tokens.count {
                add("b:\(tok)_\(tokens[i + 1])", weight: 1.5)
            }
        }

        // 2. Character 3-grams and 4-grams (crucial for Hebrew prefixes/morphologies & typos).
        let paddedBody = "^\(signals.deLeetedBody.prefix(280))$"
        let bodyChars = Array(paddedBody)
        if bodyChars.count >= 3 {
            for i in 0...(bodyChars.count - 3) {
                let c3 = String(bodyChars[i..<(i + 3)])
                if c3 != "   " {
                    add("c3:\(c3)", weight: 0.45)
                }
                if i + 4 <= bodyChars.count {
                    let c4 = String(bodyChars[i..<(i + 4)])
                    add("c4:\(c4)", weight: 0.55)
                }
            }
        }

        // 3. Sender identity + sender character 3-grams (captures rotating/leetspeak sender IDs).
        if !signals.normalizedSender.isEmpty {
            add("snd:\(signals.normalizedSender)", weight: 2.2)
            if signals.deLeetedSender != signals.normalizedSender {
                add("snd_leet:\(signals.deLeetedSender)", weight: 2.0)
                add("f:sender_leetspeak", weight: 1.8)
            }
            let sndChars = Array("^\(signals.deLeetedSender)$")
            if sndChars.count >= 3 {
                for i in 0...(sndChars.count - 3) {
                    add("s3:\(String(sndChars[i..<(i + 3)]))", weight: 0.7)
                }
            }
        }

        // 4. URL hosts (distinguishes cellopark.co.il / clalit.co.il from bit.ly / spam domains).
        for host in signals.urlHosts {
            add("host:\(host)", weight: 1.8)
        }

        // 5. Structural interaction features — prevents naive "link + alphanumeric sender" false positives.
        add("f:sender_\(signals.senderKind.rawValue)", weight: 0.6)
        if signals.hasURL { add("f:has_url", weight: 0.6) }
        if signals.hasShortenerURL { add("f:has_shortener", weight: 1.4) }
        if signals.hasSuspiciousTLD { add("f:has_suspicious_tld", weight: 1.5) }
        if signals.hasUnsubscribeCue { add("f:has_unsub", weight: 1.7) }
        if signals.hasOTPCode { add("f:has_otp", weight: 2.0) }
        if signals.hasPromoCue { add("f:has_promo_cue", weight: 1.4) }
        if signals.hasTransactionalCue { add("f:has_tx_cue", weight: 1.6) }
        if signals.exclamationCount >= 2 { add("f:multi_excl", weight: 0.9) }
        if signals.percentCount >= 1 { add("f:has_percent", weight: 1.1) }
        if signals.emojiCount >= 1 { add("f:has_emoji", weight: 0.8) }

        // Key interaction pairs: link + intent decides spam vs legit service.
        if signals.hasURL && signals.hasUnsubscribeCue { add("f:url_x_unsub", weight: 2.0) }
        if signals.hasURL && signals.hasPromoCue { add("f:url_x_promo", weight: 1.9) }
        if signals.hasURL && signals.hasTransactionalCue { add("f:url_x_tx", weight: 2.0) }
        if signals.senderKind == .alphanumeric && signals.hasTransactionalCue { add("f:alpha_x_tx", weight: 1.7) }
        if signals.senderKind == .alphanumeric && signals.hasPromoCue { add("f:alpha_x_promo", weight: 1.7) }
        if signals.senderKind == .alphanumeric && signals.hasURL && !signals.hasTransactionalCue {
            add("f:alpha_url_no_tx", weight: 1.0)
        }

        // L2 normalize so long messages don't overwhelm short ones.
        var sumSq: Float = 0
        for v in accum.values { sumSq += v * v }
        let norm = max(sqrt(sumSq), 1e-6)
        return accum.map { ($0.key, $0.value / norm) }
    }
}

public enum HashedLinearTrainer {
    /// Trains a compact L2-regularized logistic classifier on device in ~20-60 ms.
    /// Deterministic order & initialization ensure reproducible unit tests and zero jitter.
    public static func train(
        examples: [LabeledExample],
        dimension: Int = HashedLinearModel.defaultDimension,
        epochs: Int = 35,
        learningRate: Float = 0.65,
        l2Lambda: Float = 1e-4
    ) -> HashedLinearModel {
        guard !examples.isEmpty else {
            return HashedLinearModel(dimension: dimension)
        }

        let dataset: [TrainingRow] = examples.map { ex in
            let sig = TextNormalizer.extractSignals(for: SMSMessage(sender: ex.sender, body: ex.body))
            let feats = FeatureExtractor.extract(signals: sig, dimension: dimension)
            // Treat .junk as positive class (1.0); .allow and .transaction as negative class (0.0).
            let target: Float = (ex.action == .junk) ? 1.0 : 0.0
            return TrainingRow(features: feats, target: target, weight: max(ex.weight, 0.1))
        }

        let (bias, weights) = fitWeights(
            rows: dataset,
            dimension: dimension,
            epochs: epochs,
            learningRate: learningRate,
            l2Lambda: l2Lambda
        )

        let cvAccuracy = computeCrossValidationAccuracy(
            dataset: dataset,
            dimension: dimension,
            epochs: max(12, epochs / 2),
            learningRate: learningRate,
            l2Lambda: l2Lambda
        )

        return HashedLinearModel(
            dimension: dimension,
            bias: bias,
            weights: weights,
            trainingExampleCount: examples.count,
            validationAccuracy: cvAccuracy
        )
    }

    private struct TrainingRow {
        let features: [(Int, Float)]
        let target: Float
        let weight: Float
    }

    private static func fitWeights(
        rows: [TrainingRow],
        dimension: Int,
        epochs: Int,
        learningRate: Float,
        l2Lambda: Float
    ) -> (Float, [Float]) {
        let posSum = rows.reduce(Float(0)) { $0 + ($1.target > 0.5 ? $1.weight : 0) }
        let negSum = rows.reduce(Float(0)) { $0 + ($1.target <= 0.5 ? $1.weight : 0) }
        let posScale: Float = (posSum > 0 && negSum > 0) ? min(max(negSum / posSum, 0.5), 2.0) : 1.0

        var weights = Array(repeating: Float(0), count: dimension)
        var bias: Float = 0
        let n = rows.count
        guard n > 0 else { return (bias, weights) }

        for epoch in 0..<epochs {
            let lr = learningRate / (1.0 + 0.08 * Float(epoch))
            let stride = (n > 2) ? ((epoch * 7 + 3) % n) : 0
            for step in 0..<n {
                let row = rows[(step + stride) % n]
                var logit = Double(bias)
                for (fIdx, fVal) in row.features {
                    logit += Double(weights[fIdx]) * Double(fVal)
                }
                let pred = Float(HashedLinearModel.sigmoid(logit))
                let classScale: Float = row.target > 0.5 ? posScale : 1.0
                let err = (pred - row.target) * row.weight * classScale

                bias -= lr * err * 0.25
                let decay = 1.0 - lr * l2Lambda
                for (fIdx, fVal) in row.features {
                    weights[fIdx] = weights[fIdx] * decay - lr * err * fVal
                }
            }
        }
        return (bias, weights)
    }

    private static func computeCrossValidationAccuracy(
        dataset: [TrainingRow],
        dimension: Int,
        epochs: Int,
        learningRate: Float,
        l2Lambda: Float
    ) -> Double {
        let folds = 5
        guard dataset.count >= folds * 2 else { return 1.0 }
        var correct = 0
        for fold in 0..<folds {
            var trainRows: [TrainingRow] = []
            var valRows: [TrainingRow] = []
            trainRows.reserveCapacity(dataset.count)
            for (idx, row) in dataset.enumerated() {
                if idx % folds == fold {
                    valRows.append(row)
                } else {
                    trainRows.append(row)
                }
            }
            let (b, w) = fitWeights(
                rows: trainRows,
                dimension: dimension,
                epochs: epochs,
                learningRate: learningRate,
                l2Lambda: l2Lambda
            )
            for row in valRows {
                var logit = Double(b)
                for (fIdx, fVal) in row.features {
                    logit += Double(w[fIdx]) * Double(fVal)
                }
                let predSpam = HashedLinearModel.sigmoid(logit) >= 0.5
                let actualSpam = row.target > 0.5
                if predSpam == actualSpam { correct += 1 }
            }
        }
        return Double(correct) / Double(dataset.count)
    }
}
