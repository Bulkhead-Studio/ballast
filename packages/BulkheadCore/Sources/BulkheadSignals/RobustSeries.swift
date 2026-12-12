// RobustSeries.swift — Daily observations, robust filtering and retrospective classification.
// INVARIANT: Exclusions advance neither the model clock nor the residual history.
// WHY: Clients can share one filter without importing storage or measurement frameworks.

import Foundation

extension BodyMeasurementTrendEngine {
    public static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        var greg = Calendar(identifier: .gregorian)
        greg.timeZone = calendar.timeZone
        let parts = greg.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }
}

public struct RobustSeriesConfig: Equatable, Sendable {
    public let robustSigmaFloor: Double
    public let robustSigmaCap: Double
    public let huberDeltaFloor: Double
    public let outlierFlagFloor: Double
    public let rhythmMinAmplitude: Double
    public let maxDailyVelocity: Double

    public init(floor: Double, cap: Double, huber: Double, flag: Double, rhythm: Double, velocity: Double) {
        robustSigmaFloor = floor
        robustSigmaCap = cap
        huberDeltaFloor = huber
        outlierFlagFloor = flag
        rhythmMinAmplitude = rhythm
        maxDailyVelocity = velocity
    }
}

public struct SeriesObservation: Equatable, Sendable {
    public let ordinal: Int
    public let rawValue: Double
    public let manual: OutlierOverride?

    public init(ordinal: Int, rawValue: Double, manual: OutlierOverride? = nil) {
        self.ordinal = ordinal
        self.rawValue = rawValue
        self.manual = manual
    }
}

public enum OutlierOverride: String, Codable, Equatable, Sendable {
    case outlier, normal
}

public struct TrendOutlierSettings: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var manualOverrides: [String: OutlierOverride]

    public init(isEnabled: Bool = false, manualOverrides: [String: OutlierOverride] = [:]) {
        self.isEnabled = isEnabled
        self.manualOverrides = manualOverrides
    }

    public static let `default` = TrendOutlierSettings()
}

extension TrendOutlierSettings {
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try values.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        manualOverrides = try values.decodeIfPresent([String: OutlierOverride].self, forKey: .manualOverrides) ?? [:]
    }
}

public enum OutlierKind: String, Equatable, Sendable {
    case normal, spike, dip, sustainedShift
}

public enum OutlierConfirmation: String, Equatable, Sendable {
    case none, pending, confirmedTransient, confirmedSustained, manualOutlier, manualNormal
}

public struct PointOutlierInfo: Equatable, Sendable {
    public let kind: OutlierKind
    public let confirmation: OutlierConfirmation
    public let residual: Double
    public let dampingWeight: Double

    public init(kind: OutlierKind, confirmation: OutlierConfirmation, residual: Double, dampingWeight: Double) {
        self.kind = kind
        self.confirmation = confirmation
        self.residual = residual
        self.dampingWeight = dampingWeight
    }

    public var isFlagged: Bool { kind == .spike || kind == .dip || confirmation == .manualOutlier }
    public var isManual: Bool { confirmation == .manualOutlier || confirmation == .manualNormal }
    public var nextOverride: OutlierOverride? {
        if isManual { return nil }
        return isFlagged ? .normal : .outlier
    }
}

public enum RobustStatistics {
    public static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }

    /// Median absolute deviation about the sample median (unscaled).
    public static func mad(_ values: [Double]) -> Double? {
        guard let center = median(values) else { return nil }
        return median(values.map { abs($0 - center) })
    }

    /// Linear interpolation between order statistics for a fraction in 0...1.
    public static func percentile(_ values: [Double], _ fraction: Double) -> Double? {
        guard !values.isEmpty, (0...1).contains(fraction) else { return nil }
        let sorted = values.sorted()
        let position = fraction * Double(sorted.count - 1)
        let lower = Int(position)
        if position == Double(lower) { return sorted[lower] }
        return sorted[lower] + (sorted[lower + 1] - sorted[lower]) * (position - Double(lower))
    }
}

public struct HoltStep: Equatable, Sendable {
    public let observation: SeriesObservation
    public let prediction: Double
    public let level: Double
    public let sigma: Double
    public let gapScale: Double
    public let weight: Double
    public var manual: OutlierOverride? { observation.manual }

    func weekday(_ originWeekday: Int) -> Int {
        // Normalize each operand before adding, including days before the reference date.
        let offset = (originWeekday % 7 - 1 + observation.ordinal % 7) % 7
        return (offset + 7) % 7 + 1
    }
}

public enum DampedHuberHoltFilter {
    /// Input is one observation per measured day in ascending ordinal order.
    /// A paged view still seeds from the first three eligible days of the entire series.
    public static func filter(_ points: [SeriesObservation], config: RobustSeriesConfig,
                              through endIndex: Int? = nil, tau: Double = 4) -> [HoltStep] {
        let end = min(endIndex ?? points.count - 1, points.count - 1)
        guard end >= 0, tau > 0 else { return [] }
        let seed = points.lazy.filter { $0.manual != .outlier }.prefix(3)
        // Without a seed, only the raw points and their override actions are available.
        guard !seed.isEmpty else {
            return points[...end].map {
                HoltStep(observation: $0, prediction: $0.rawValue, level: $0.rawValue, sigma: config.robustSigmaFloor,
                         gapScale: 1, weight: 0)
            }
        }
        var level = RobustStatistics.median(Array(seed.map(\.rawValue)))!
        var lastEligibleOrdinal: Int?
        var velocity = 0.0
        let phi = 0.85
        let alphaBase = 1 - exp(-0.25)
        // Tare 0.6.3 estimates scale about zero from absolute prediction errors.
        var residuals: [Double] = []
        var steps: [HoltStep] = []
        steps.reserveCapacity(end + 1)

        for i in 0...end {
            let manual = points[i].manual
            let sigma = residuals.count < 4 ? config.robustSigmaFloor
                : min(config.robustSigmaCap, max(config.robustSigmaFloor, 1.4826 * RobustStatistics.median(residuals)!))
            // Excluded days retain the last level without advancing the forecast clock.
            if manual == .outlier {
                steps.append(HoltStep(observation: points[i], prediction: level, level: level, sigma: sigma,
                                      gapScale: 1, weight: 0))
                continue
            }
            let dt = lastEligibleOrdinal.map { Double(max(1, points[i].ordinal - $0)) } ?? 1
            let decay = pow(phi, dt)
            let prediction = level + velocity * phi * (1 - decay) / (1 - phi)
            let residual = points[i].rawValue - prediction
            let gapScale = dt > 10 ? min(2.5, sqrt(dt / 3)) : 1.0
            let delta = max(config.huberDeltaFloor, 1.75 * sigma) * gapScale
            let psi = manual == .normal ? residual : min(delta, max(-delta, residual))
            let weight = abs(residual) > 1e-6 ? min(1, abs(psi / residual)) : 1
            if lastEligibleOrdinal != nil {
                let alpha = 1 - exp(-dt / tau)
                let beta = 0.04 * (alpha / alphaBase) / dt
                level = prediction + alpha * psi
                velocity = min(config.maxDailyVelocity, max(-config.maxDailyVelocity, decay * velocity + beta * psi))
                if manual == nil {
                    if residuals.count == 21 { residuals.removeFirst() }
                    residuals.append(abs(residual))
                }
            }
            lastEligibleOrdinal = points[i].ordinal
            steps.append(HoltStep(observation: points[i], prediction: prediction, level: level, sigma: sigma,
                                  gapScale: gapScale, weight: weight))
        }
        return steps
    }
}

public enum OutlierClassifier {
    public static func classify(_ steps: [HoltStep], originWeekday: Int, rhythm: PersonalWeeklyRhythm?,
                                config: RobustSeriesConfig) -> [PointOutlierInfo] {
        var offsets = Array(repeating: 0.0, count: 8)
        for day in rhythm?.days ?? [] { offsets[day.weekday] = day.medianOffset }
        var eligibleCount = 0
        var previousLevel: Double?
        return steps.indices.map { i -> PointOutlierInfo in
            let step = steps[i]
            let residual = step.observation.rawValue - step.prediction
            let offset = offsets[step.weekday(originWeekday)]
            let adjusted: Double
            if residual > 0 && offset > 0 { adjusted = max(0, residual - offset) }
            else if residual < 0 && offset < 0 { adjusted = min(0, residual - offset) }
            else { adjusted = residual }
            let threshold = max(config.outlierFlagFloor, 2.35 * step.sigma) * step.gapScale
            func info(_ kind: OutlierKind, _ confirmation: OutlierConfirmation) -> PointOutlierInfo {
                PointOutlierInfo(kind: kind, confirmation: confirmation, residual: residual, dampingWeight: step.weight)
            }
            defer {
                if step.manual != .outlier {
                    eligibleCount += 1
                    previousLevel = step.level
                }
            }
            switch step.manual {
            case .outlier: return info(residual >= 0 ? .spike : .dip, .manualOutlier)
            case .normal: return info(.normal, .manualNormal)
            case nil: break
            }
            guard eligibleCount >= 3, let before = previousLevel, abs(adjusted) > threshold else {
                return info(.normal, .none)
            }

            // Orient both tails the same way, so a return or sustained change has identical criteria.
            let sign = adjusted > 0 ? 1.0 : -1.0
            let kind: OutlierKind = sign > 0 ? .spike : .dip
            let future = ((i + 1)..<min(i + 6, steps.count))
                .prefix { steps[$0].observation.ordinal - step.observation.ordinal <= 5 }
                .filter { steps[$0].manual != .outlier }
                .prefix(3)
                .map { sign * (steps[$0].observation.rawValue - before) }
            let returnTolerance = max(config.huberDeltaFloor * 0.9, 1.4 * step.sigma)
            let sustainTolerance = max(config.huberDeltaFloor * 1.15, 1.6 * step.sigma)
            if future.contains(where: { $0 <= returnTolerance }) { return info(kind, .confirmedTransient) }
            if future.count == 3 && future.allSatisfy({ $0 >= sustainTolerance }) {
                return info(.sustainedShift, .confirmedSustained)
            }
            return info(kind, .pending)
        }
    }
}
