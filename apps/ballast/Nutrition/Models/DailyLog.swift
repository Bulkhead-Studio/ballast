// DailyLog — SwiftData aggregate per local calendar day ("YYYY-MM-DD") plus optional fiber & water.
// INVARIANT: Point totals never drop below 0; recalculation replays entries in chronological order.
// WHY: Ensures edits, deletes, and undo produce identical totals for UI, widgets, and Apple Health sync.

import Foundation
import SwiftData

@Model
final class DailyLog {
    /// Local calendar ISO date string "YYYY-MM-DD" used as the lookup key.
    var dateString: String

    var proteinPoints: Double = 0
    var carbPoints: Double = 0
    var fatPoints: Double = 0
    var alcoholPoints: Double = 0
    var cheatPoints: Double = 0

    /// Optional daily dietary fiber (grams) and water (milliliters) synced to Apple Health when tracked.
    var fiberGrams: Double = 0
    var waterMilliliters: Double = 0

    // WHY: Shortcuts with only water or fiber have no PointEntry to identify a replay.
    // Keep receipts in the same save as the totals. Existing days migrate with nil.
    var shortcutMealIDs: [UUID]?

    /// Per-day target reductions applied by auto-balance (negative values shrink today's target).
    var carbTargetAdjustment: Double = 0
    var fatTargetAdjustment: Double = 0

    @Relationship(deleteRule: .cascade)
    var entries: [PointEntry] = []

    init(dateString: String) {
        self.dateString = dateString
    }

    // MARK: - Computed

    var estimatedCalories: Double {
        (proteinPoints * PointCategory.protein.caloriesPerPoint) +
        (carbPoints * PointCategory.carb.caloriesPerPoint) +
        (fatPoints * PointCategory.fat.caloriesPerPoint) +
        (alcoholPoints * PointCategory.alcohol.caloriesPerPoint) +
        (cheatPoints * PointCategory.cheat.caloriesPerPoint)
    }

    var estimatedProteinGrams: Double { proteinPoints * (PointCategory.protein.gramsPerPoint ?? 22.5) }
    var estimatedCarbGrams: Double { carbPoints * (PointCategory.carb.gramsPerPoint ?? 50) }
    var estimatedFatGrams: Double { fatPoints * (PointCategory.fat.gramsPerPoint ?? 13) }

    var nutritionSnapshot: DailyNutritionSnapshot {
        DailyNutritionSnapshot(
            dateString: dateString,
            proteinPoints: proteinPoints,
            carbPoints: carbPoints,
            fatPoints: fatPoints,
            alcoholPoints: alcoholPoints,
            cheatPoints: cheatPoints,
            fiberGrams: fiberGrams > 0 ? fiberGrams : nil,
            waterMilliliters: waterMilliliters > 0 ? waterMilliliters : nil
        )
    }

    // MARK: - Helpers

    /// Apply a signed delta to the appropriate aggregate field.
    func apply(delta: Double, to category: PointCategory) {
        switch category {
        case .protein:
            proteinPoints = max(0, proteinPoints + delta)
        case .carb:
            carbPoints = max(0, carbPoints + delta)
        case .fat:
            fatPoints = max(0, fatPoints + delta)
        case .alcohol:
            alcoholPoints = max(0, alcoholPoints + delta)
        case .cheat:
            cheatPoints = max(0, cheatPoints + delta)
        }
    }

    /// Recalculate all aggregate totals chronologically from the entries array.
    func recalculateTotals() {
        proteinPoints = 0
        carbPoints = 0
        fatPoints = 0
        alcoholPoints = 0
        cheatPoints = 0
        for entry in entries.sorted(by: { $0.timestamp < $1.timestamp }) {
            apply(delta: entry.delta, to: entry.category)
        }
    }

    /// Points for a given category.
    func points(for category: PointCategory) -> Double {
        switch category {
        case .protein: proteinPoints
        case .carb: carbPoints
        case .fat: fatPoints
        case .alcohol: alcoholPoints
        case .cheat: cheatPoints
        }
    }
}
