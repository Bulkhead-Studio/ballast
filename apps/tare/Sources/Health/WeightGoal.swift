// WeightGoal.swift — Pure Sendable Weight Goal domain model, phase inference (Cutting/Bulking/Maintenance), and ETA math.
// INVARIANT: Foundation-only value logic; stays strictly neutral when disabled so OSS users cutting, bulking, or maintaining all get honest feedback.
// WHY: Lets users set a target weight + start date, filter Trends to their goal span, and see momentum-driven ETA without hardcoding weight-loss bias.

import BulkheadSignals
import Foundation

enum GoalPhasePreference: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto
    case cutting
    case bulking
    case maintenance

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "Auto"
        case .cutting: return "Cutting"
        case .bulking: return "Bulking"
        case .maintenance: return "Maintain"
        }
    }
}

enum ResolvedGoalPhase: String, Equatable, Sendable {
    case cutting
    case bulking
    case maintenance

    var label: String {
        switch self {
        case .cutting: return "Cutting"
        case .bulking: return "Bulking"
        case .maintenance: return "Maintenance"
        }
    }

    var shortLabel: String {
        switch self {
        case .cutting: return "Cut"
        case .bulking: return "Bulk"
        case .maintenance: return "Maintain"
        }
    }

    var symbolName: String {
        switch self {
        case .cutting: return "arrow.down.right"
        case .bulking: return "arrow.up.right"
        case .maintenance: return "equal"
        }
    }
}

struct WeightGoal: Codable, Equatable, Sendable {
    static let minTargetKg: Double = 20.0
    static let maxTargetKg: Double = 250.0
    static let defaultMaintenanceBandKg: Double = 1.0
    static let minMaintenanceBandKg: Double = 0.5
    static let maxMaintenanceBandKg: Double = 3.0
    static let autoPhaseDeadbandKg: Double = 0.5

    var isEnabled: Bool
    var targetWeightKg: Double
    var startDate: Date
    var phasePreference: GoalPhasePreference
    var maintenanceBandKg: Double

    static let disabled = WeightGoal(
        isEnabled: false,
        targetWeightKg: 75.0,
        startDate: Calendar.current.startOfDay(for: Date()),
        phasePreference: .auto,
        maintenanceBandKg: defaultMaintenanceBandKg
    )

    init(
        isEnabled: Bool,
        targetWeightKg: Double,
        startDate: Date,
        phasePreference: GoalPhasePreference = .auto,
        maintenanceBandKg: Double = WeightGoal.defaultMaintenanceBandKg
    ) {
        self.isEnabled = isEnabled
        self.targetWeightKg = Self.clampTarget(targetWeightKg)
        self.startDate = startDate
        self.phasePreference = phasePreference
        self.maintenanceBandKg = Self.clampBand(maintenanceBandKg)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        let rawTarget = try c.decodeIfPresent(Double.self, forKey: .targetWeightKg) ?? 75.0
        self.targetWeightKg = Self.clampTarget(rawTarget)
        self.startDate = try c.decodeIfPresent(Date.self, forKey: .startDate) ?? Calendar.current.startOfDay(for: Date())
        let rawPref = try c.decodeIfPresent(String.self, forKey: .phasePreference)
        self.phasePreference = rawPref.flatMap(GoalPhasePreference.init(rawValue:)) ?? .auto
        let rawBand = try c.decodeIfPresent(Double.self, forKey: .maintenanceBandKg) ?? Self.defaultMaintenanceBandKg
        self.maintenanceBandKg = Self.clampBand(rawBand)
    }

    static func clampTarget(_ kg: Double) -> Double {
        guard kg.isFinite else { return 75.0 }
        return min(max((kg * 20.0).rounded() / 20.0, minTargetKg), maxTargetKg)
    }

    static func clampBand(_ kg: Double) -> Double {
        guard kg.isFinite else { return defaultMaintenanceBandKg }
        return min(max((kg * 10.0).rounded() / 10.0, minMaintenanceBandKg), maxMaintenanceBandKg)
    }

    func resolvedPhase(startWeightKg: Double) -> ResolvedGoalPhase {
        switch phasePreference {
        case .cutting: return .cutting
        case .bulking: return .bulking
        case .maintenance: return .maintenance
        case .auto:
            let diff = targetWeightKg - startWeightKg
            if diff <= -Self.autoPhaseDeadbandKg { return .cutting }
            if diff >= Self.autoPhaseDeadbandKg { return .bulking }
            return .maintenance
        }
    }

    func isAligned(deltaKg: Double, resolvedPhase: ResolvedGoalPhase, deadband: Double = 0.05) -> Bool? {
        guard abs(deltaKg) >= deadband else {
            return resolvedPhase == .maintenance ? true : nil
        }
        switch resolvedPhase {
        case .cutting: return deltaKg < 0
        case .bulking: return deltaKg > 0
        case .maintenance: return abs(deltaKg) <= maintenanceBandKg
        }
    }

    func isAligned(direction: TrendDirection, resolvedPhase: ResolvedGoalPhase) -> Bool? {
        switch resolvedPhase {
        case .cutting:
            switch direction {
            case .decreasing: return true
            case .increasing: return false
            case .steady: return nil
            }
        case .bulking:
            switch direction {
            case .increasing: return true
            case .decreasing: return false
            case .steady: return nil
            }
        case .maintenance:
            return direction == .steady ? true : nil
        }
    }
}

struct GoalProgressSummary: Equatable, Sendable {
    let goal: WeightGoal
    let resolvedPhase: ResolvedGoalPhase
    let startWeightKg: Double
    let currentTrendKg: Double
    let changeSinceStartKg: Double
    let remainingKg: Double
    let progressFraction: Double?
    let isGoalReached: Bool
    let isWithinMaintenanceBand: Bool
    let estimatedWeeksRemaining: Double?
    let estimatedCompletionDate: Date?
}

enum WeightGoalEngine {
    static let maxProjectedETADays: Double = 730.0

    static func evaluate(
        goal: WeightGoal,
        analysis: MetricTrendAnalysis,
        calendar: Calendar = .current
    ) -> GoalProgressSummary? {
        guard goal.isEnabled, analysis.metric == .weight, let latest = analysis.latestEligiblePoint else {
            return nil
        }

        // Prefer the trend value on/before goal startDate (within 14d), else first point on/after startDate, else latest.
        let anchorPoint = analysis.anchorPoint(near: goal.startDate, maxLookbackDays: 14, calendar: calendar) ?? latest

        let startWeight = anchorPoint.rollingAverage
        let currentTrend = latest.rollingAverage
        let phase = goal.resolvedPhase(startWeightKg: startWeight)
        let changeSinceStart = currentTrend - startWeight
        let remaining = goal.targetWeightKg - currentTrend

        let isWithinBand = abs(currentTrend - goal.targetWeightKg) <= goal.maintenanceBandKg + 1e-9
        let progressFraction: Double?
        let isReached: Bool

        switch phase {
        case .cutting:
            let totalNeeded = startWeight - goal.targetWeightKg
            isReached = currentTrend <= goal.targetWeightKg + 0.05
            if totalNeeded > 0.05 {
                progressFraction = min(max((startWeight - currentTrend) / totalNeeded, 0.0), 1.0)
            } else {
                progressFraction = isReached ? 1.0 : 0.0
            }
        case .bulking:
            let totalNeeded = goal.targetWeightKg - startWeight
            isReached = currentTrend >= goal.targetWeightKg - 0.05
            if totalNeeded > 0.05 {
                progressFraction = min(max((currentTrend - startWeight) / totalNeeded, 0.0), 1.0)
            } else {
                progressFraction = isReached ? 1.0 : 0.0
            }
        case .maintenance:
            progressFraction = nil
            isReached = isWithinBand
        }

        var estWeeks: Double?
        var estDate: Date?
        if phase != .maintenance && !isReached,
           let momentum = analysis.momentum,
           abs(momentum.ratePerWeek) >= 0.05 {
            // Rate must point in the same direction as remaining kg.
            let movingTowardGoal = (remaining < 0 && momentum.ratePerWeek < 0)
                || (remaining > 0 && momentum.ratePerWeek > 0)
            if movingTowardGoal {
                let weeks = abs(remaining / momentum.ratePerWeek)
                let days = weeks * 7.0
                if days >= 1.0 && days <= maxProjectedETADays {
                    estWeeks = (weeks * 10.0).rounded() / 10.0
                    estDate = calendar.date(byAdding: .day, value: Int(days.rounded()), to: latest.date)
                }
            }
        }

        return GoalProgressSummary(
            goal: goal,
            resolvedPhase: phase,
            startWeightKg: startWeight,
            currentTrendKg: currentTrend,
            changeSinceStartKg: changeSinceStart,
            remainingKg: remaining,
            progressFraction: progressFraction,
            isGoalReached: isReached,
            isWithinMaintenanceBand: isWithinBand,
            estimatedWeeksRemaining: estWeeks,
            estimatedCompletionDate: estDate
        )
    }
}
