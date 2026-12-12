import Foundation
import Testing
@testable import Ballast

@Suite("LogNutritionMealIntent & PendingExternalMeal")
struct LogNutritionMealIntentTests {
    private func makeIsolatedDefaults() -> (UserDefaults, String) {
        let suiteName = "gram.tests.intent.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        NutritionConfig.setEnabled(true, in: defaults)
        return (defaults, suiteName)
    }

    @Test("Executes meal math, updates widget snapshot, queues external meal, and formats crisp dialog")
    func executesIntentAndFormatsDialog() throws {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let fixedDate = try #require(Date.fromISODateString("2026-12-09"))
        let intent = LogNutritionMealIntent(
            protein: 1.5,
            carbs: 1.0,
            fat: 1.0,
            alcohol: 0,
            cheat: 0,
            label: "Steak + Potato",
            emoji: "🥩"
        )

        let outcome = intent.execute(now: fixedDate, defaults: defaults, reloadWidgets: false)
        let meal = try #require(outcome.meal)
        #expect(meal.estimatedCalories == 620)
        #expect(meal.dateString == "2026-12-09")
        #expect(outcome.summary == "Logged Steak + Potato (1.5P · 1C · 1F · 620 kcal) in Ballast.")

        let snapshot = NutritionSharedStore.loadSnapshot(from: defaults, today: fixedDate)
        #expect(snapshot.proteinCurrent == 1.5)
        #expect(snapshot.carbCurrent == 1.0)
        #expect(snapshot.fatCurrent == 1.0)
        #expect(snapshot.totalCalories == 620)

        let drained = NutritionSharedStore.loadPendingExternalMeals(from: defaults)
        NutritionSharedStore.acknowledgeMeals(Set(drained.map(\.id)), in: defaults)
        #expect(drained == [meal])
        #expect(NutritionSharedStore.loadPendingExternalMeals(from: defaults).isEmpty)
    }

    @Test("Clamps negative parameters to zero and skips empty submissions")
    func clampsNegativesAndRejectsZeroMeal() throws {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let fixedDate = try #require(Date.fromISODateString("2026-12-09"))
        let clampedIntent = LogNutritionMealIntent(
            protein: -2.0,
            carbs: 1.0,
            fat: -0.5,
            label: "  Rice & Water  ",
            fiberGrams: -10,
            waterMilliliters: 500
        )
        let outcome = clampedIntent.execute(now: fixedDate, defaults: defaults, reloadWidgets: false)
        let meal = try #require(outcome.meal)
        #expect(meal.proteinPoints == 0)
        #expect(meal.carbPoints == 1.0)
        #expect(meal.fatPoints == 0)
        #expect(meal.fiberGrams == nil)
        #expect(meal.waterMilliliters == 500)
        #expect(meal.label == "Rice & Water")
        #expect(outcome.summary == "Logged Rice & Water (1C · 200 kcal · 500 mL) in Ballast.")

        let emptyIntent = LogNutritionMealIntent(protein: -1, carbs: 0, fat: 0)
        let emptyOutcome = emptyIntent.execute(now: fixedDate, defaults: defaults, reloadWidgets: false)
        #expect(emptyOutcome.meal == nil)
        #expect(NutritionSharedStore.loadPendingExternalMeals(from: defaults).count == 1)
    }
}
