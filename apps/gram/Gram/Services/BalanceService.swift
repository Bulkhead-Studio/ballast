import Foundation

/// Result of an auto-balance calculation.
struct BalanceResult: Equatable, Sendable {
    let bannerMessage: String
    let carbAdjustment: Double
    let fatAdjustment: Double
}

/// Treats the total calorie budget as the hard constraint.
/// When any macro exceeds its target, the calorie surplus is absorbed
/// by reducing another macro — protein is never auto-reduced.
enum BalanceService {

    /// Evaluate whether auto-balance should fire after a point change.
    /// Returns nil if no adjustment is needed.
    static func autoBalance(
        log: DailyLog,
        targets: DayTargets
    ) -> BalanceResult? {
        let currentKcal = log.estimatedCalories
        let targetKcal = targets.estimatedCalories

        guard currentKcal > targetKcal else { return nil }

        let surplus = currentKcal - targetKcal

        // Prefer absorbing surplus from fat first (120 kcal/pt),
        // then carbs (200 kcal/pt).
        var remaining = surplus
        var fatAdj = 0.0
        var carbAdj = 0.0

        let maxFatReduction = log.fatPoints  // can't go below 0
        let fatReduction = min(maxFatReduction, GoalCalculator.roundToHalf(remaining / 120))
        if fatReduction > 0 {
            fatAdj = -fatReduction
            remaining -= fatReduction * 120
        }

        if remaining > 0 {
            let maxCarbReduction = log.carbPoints
            let carbReduction = min(maxCarbReduction, GoalCalculator.roundToHalf(remaining / 200))
            if carbReduction > 0 {
                carbAdj = -carbReduction
                remaining -= carbReduction * 200
            }
        }

        guard fatAdj != 0 || carbAdj != 0 else { return nil }

        var parts: [String] = []
        if carbAdj != 0 { parts.append("\(carbAdj > 0 ? "+" : "")\(carbAdj.pointString)C") }
        if fatAdj != 0 { parts.append("\(fatAdj > 0 ? "+" : "")\(fatAdj.pointString)F") }
        let banner = "⚖️ Auto-balanced: " + parts.joined(separator: ", ")

        return BalanceResult(
            bannerMessage: banner,
            carbAdjustment: carbAdj,
            fatAdjustment: fatAdj
        )
    }
}
