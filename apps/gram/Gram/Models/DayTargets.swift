/// The coding keys match the day profiles saved in the existing App Group store.
struct DayTargets: Codable, Equatable, Sendable {
    var protein: Double
    var carb: Double
    var fat: Double

    static let `default` = DayTargets(protein: 7.0, carb: 3.5, fat: 3.5)

    var estimatedCalories: Double {
        (protein * PointCategory.protein.caloriesPerPoint) +
        (carb * PointCategory.carb.caloriesPerPoint) +
        (fat * PointCategory.fat.caloriesPerPoint)
    }
}
