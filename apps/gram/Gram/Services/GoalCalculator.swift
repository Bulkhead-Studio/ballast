import Foundation

/// Pure static functions for TDEE and point target calculations.
/// No side effects, no dependencies — fully testable.
enum GoalCalculator {

    // MARK: - BMR (Mifflin-St Jeor)

    static func bmr(weightKg: Double, heightCm: Double, age: Int, sex: BiologicalSex) -> Double {
        let base = (10 * weightKg) + (6.25 * heightCm) - (5 * Double(age))
        return sex == .male ? base + 5 : base - 161
    }

    // MARK: - TDEE

    static func tdee(weightKg: Double, activityLevel: ActivityLevel) -> Double {
        weightKg * activityLevel.multiplier
    }

    // MARK: - Target calories

    static func targetCalories(tdee: Double, goal: NutritionGoal) -> Double {
        tdee + goal.calorieDelta
    }

    // MARK: - Point allocation

    /// Suggest macro points from a body weight and calorie target.
    /// Protein = 2.0g/kg; remainder split 58% carb / 42% fat.
    static func suggestedPoints(weightKg: Double, targetCalories: Double) -> DayTargets {
        let proteinPoints = roundToHalf(weightKg * 2.0 / 22.5)
        let remainingKcal = targetCalories - (proteinPoints * 200)
        let carbKcal = remainingKcal * 0.58
        let fatKcal = remainingKcal * 0.42
        let carbPoints = roundToHalf(carbKcal / 200)
        let fatPoints = roundToHalf(fatKcal / 120)
        return DayTargets(
            protein: max(1, proteinPoints),
            carb: max(0.5, carbPoints),
            fat: max(0.5, fatPoints)
        )
    }

    // MARK: - Cheat meal preset

    /// Pre-size a cheat meal relative to the user's daily targets.
    static func cheatMealPreset(dailyTargets: DayTargets) -> DayTargets {
        let protein = max(1.0, roundToHalf(dailyTargets.protein / 3.0))
        let carb = max(1.0, roundToHalf(dailyTargets.carb / 2.5))
        let fat = max(0.5, roundToHalf(dailyTargets.fat / 3.0))
        return DayTargets(protein: protein, carb: carb, fat: fat)
    }

    // MARK: - Weekly calorie budget with cheat meal accounted for

    /// Adjusted daily target when cheat meals are pre-subtracted from the weekly budget.
    static func adjustedDailyCalories(
        targetCalories: Double,
        cheatMealTargets: DayTargets,
        mealsPerWeek: Int
    ) -> Double {
        let weeklyBudget = targetCalories * 7
        let cheatCost = cheatMealTargets.estimatedCalories * Double(mealsPerWeek)
        return (weeklyBudget - cheatCost) / 7
    }

    // MARK: - Helpers

    /// Round to nearest 0.5.
    static func roundToHalf(_ value: Double) -> Double {
        (value * 2).rounded() / 2
    }
}
