import Foundation
import SwiftData

/// Singleton model — always fetch the first (and only) record.
/// Stores all user targets and preferences.
@Model
final class UserGoals {
    // MARK: - Macro targets (default / base)
    var proteinTarget: Double = 7.0
    var carbTarget: Double = 3.5
    var fatTarget: Double = 3.5
    // Saved atomically with point changes so inbox retries can acknowledge a prior commit.
    var targetsRevision: UUID?

    // MARK: - Body stats (used for goal wizard)
    var heightCm: Double?
    var weightKg: Double?
    var age: Int?
    var sex: BiologicalSex?
    var activityLevel: ActivityLevel?
    var goal: NutritionGoal?

    // MARK: - Weekly distribution
    var useWeeklyDistribution: Bool = false

    /// JSON-encoded [Int: DayType] where key = weekday (1=Mon … 7=Sun).
    var dayTypeAssignmentsData: Data?

    /// JSON-encoded [String: DayTargets] where key = DayType.rawValue.
    var dayTypeTargetsData: Data?

    // MARK: - Cheat meal
    var cheatMealProtein: Double = 2.0
    var cheatMealCarbs: Double = 1.5
    var cheatMealFat: Double = 1.0
    var cheatMealsPerWeek: Int = 1
    var adjustDailyForCheatMeal: Bool = true

    // MARK: - App behaviour
    /// Minimum increment for point interactions: 0.25, 0.5, or 1.0.
    var minimumIncrement: Double = 0.5

    /// Whether to display weight and height in imperial units (lbs/ft/in) instead of metric.
    var useImperialUnits: Bool = false

    /// JSON-encoded custom point examples plus per-section ordering.
    var pointExampleCustomizationsData: Data?

    /// Target weight in kg (optional, shown as dashed line on weight chart).
    var targetWeightKg: Double?

    var updatedAt: Date = Date()

    init() {}

    // MARK: - Decoded dictionaries

    var dayTypeAssignments: [Int: DayType] {
        get {
            guard let data = dayTypeAssignmentsData else { return [:] }
            return (try? JSONDecoder().decode([Int: DayType].self, from: data)) ?? [:]
        }
        set {
            dayTypeAssignmentsData = try? JSONEncoder().encode(newValue)
        }
    }

    var dayTypeTargets: [DayType: DayTargets] {
        get {
            guard let data = dayTypeTargetsData else { return [:] }
            let raw = (try? JSONDecoder().decode([String: DayTargets].self, from: data)) ?? [:]
            return Dictionary(uniqueKeysWithValues: raw.compactMap { key, value in
                DayType(rawValue: key).map { ($0, value) }
            })
        }
        set {
            let raw = Dictionary(uniqueKeysWithValues: newValue.map { ($0.key.rawValue, $0.value) })
            dayTypeTargetsData = try? JSONEncoder().encode(raw)
        }
    }

    var pointExampleCustomizations: PointExampleCustomizationStore {
        get {
            guard let data = pointExampleCustomizationsData else { return PointExampleCustomizationStore() }
            return (try? JSONDecoder().decode(PointExampleCustomizationStore.self, from: data)) ?? PointExampleCustomizationStore()
        }
        set {
            pointExampleCustomizationsData = try? JSONEncoder().encode(newValue)
        }
    }

    // MARK: - Convenience

    var baseTargets: DayTargets {
        DayTargets(protein: proteinTarget, carb: carbTarget, fat: fatTarget)
    }

    var cheatMealTargets: DayTargets {
        DayTargets(protein: cheatMealProtein, carb: cheatMealCarbs, fat: cheatMealFat)
    }

    /// Returns the correct targets for a given calendar date,
    /// respecting weekly distribution if enabled.
    func targetsFor(date: Date, calendar: Calendar = .current) -> DayTargets {
        guard useWeeklyDistribution else { return baseTargets }
        let weekday = calendar.component(.weekday, from: date)
        // Convert Sunday=1…Saturday=7 to Monday=1…Sunday=7
        let mondayBased = weekday == 1 ? 7 : weekday - 1
        guard let dayType = dayTypeAssignments[mondayBased],
              let targets = dayTypeTargets[dayType] else {
            return baseTargets
        }
        return targets
    }
}
