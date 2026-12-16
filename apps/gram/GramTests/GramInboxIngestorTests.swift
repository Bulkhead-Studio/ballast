import Foundation
import SwiftData
import Testing
@testable import Gram

@Suite("GramInboxIngestor")
@MainActor
struct GramInboxIngestorTests {
    private func makeTestContainer() throws -> ModelContainer {
        let schema = Schema([
            DailyLog.self,
            PointEntry.self,
            ReminderSchedule.self,
            UserGoals.self,
            WeeklySummary.self
        ])
        let config = ModelConfiguration(
            schema: schema,
            isStoredInMemoryOnly: true,
            cloudKitDatabase: .none
        )
        return try ModelContainer(for: schema, configurations: [config])
    }

    private func makeIsolatedDefaults() -> (UserDefaults, String) {
        let suiteName = "gram.tests.inbox.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        GramConfig.setStoreReady(true, in: defaults)
        return (defaults, suiteName)
    }

    @Test("Reconciles queued AppIntent external meals into SwiftData and clears queue")
    func reconcilesExternalMeals() throws {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let container = try makeTestContainer()
        let context = container.mainContext

        let meal = PendingExternalMeal(
            dateString: "2026-12-09",
            proteinPoints: 1.5,
            carbPoints: 1.0,
            fatPoints: 1.0,
            fiberGrams: 5,
            waterMilliliters: 350,
            label: "Steak + Potato",
            emoji: "🥩"
        )
        GramSharedStore.recordExternalMeal(meal, defaults: defaults)

        let touched = try GramInboxIngestor.reconcilePendingExternalMeals(in: context, defaults: defaults)
        #expect(touched.count == 1)
        let log = try #require(touched.first)
        #expect(log.proteinPoints == 1.5)
        #expect(log.carbPoints == 1.0)
        #expect(log.fatPoints == 1.0)
        #expect(log.fiberGrams == 5)
        #expect(log.waterMilliliters == 350)
        #expect(log.estimatedCalories == 620)
        #expect(log.entries.count == 3)
        #expect(log.entries.allSatisfy { $0.mealGroupId == meal.id && $0.label == "Steak + Potato" })
        #expect(try GramSharedStore.loadPendingExternalMeals(from: defaults).isEmpty)
    }

    @Test("Replaying a saved widget or Shortcut after a missed acknowledgement adds nothing")
    func replayAfterSave() throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let container = try makeTestContainer()
        let context = container.mainContext
        let day = Date().isoDateString
        let meal = PendingExternalMeal(dateString: day, proteinPoints: 2, waterMilliliters: 100, label: "Lunch")
        let drink = PendingExternalMeal(dateString: day, waterMilliliters: 250, label: "Water")
        GramSharedStore.recordExternalMeal(meal, defaults: defaults)
        GramSharedStore.recordExternalMeal(drink, defaults: defaults)
        GramSharedStore.recordWidgetTap(categoryRaw: "carb", defaults: defaults)
        let tap = try #require(defaults.data(forKey: "gram.widget.pendingDeltas.v1"))
        let meals = try #require(defaults.data(forKey: "gram.widget.pendingMeals.v1"))
        for _ in 0...1 {
            defaults.set(tap, forKey: "gram.widget.pendingDeltas.v1")
            defaults.set(meals, forKey: "gram.widget.pendingMeals.v1")
            _ = try GramInboxIngestor.reconcileWidgetTaps(in: context, defaults: defaults)
            _ = try GramInboxIngestor.reconcilePendingExternalMeals(in: context, defaults: defaults)
            let log = try #require(try context.fetch(FetchDescriptor<DailyLog>()).first)
            #expect(log.proteinPoints == 2)
            #expect(log.carbPoints == 1)
            #expect(log.waterMilliliters == 350)
            #expect(log.entries.count == 2)
        }
    }
}
