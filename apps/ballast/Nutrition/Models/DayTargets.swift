import BulkheadHealth

/// Macro point targets for a single day.
typealias DayTargets = GramDayTargets

extension GramDayTargets {
    static let `default` = DayTargets(protein: 7.0, carb: 3.5, fat: 3.5)

    var estimatedCalories: Double {
        (protein * PointCategory.protein.caloriesPerPoint) +
        (carb * PointCategory.carb.caloriesPerPoint) +
        (fat * PointCategory.fat.caloriesPerPoint)
    }
}
