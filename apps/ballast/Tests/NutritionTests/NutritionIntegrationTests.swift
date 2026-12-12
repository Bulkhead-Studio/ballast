// NutritionIntegrationTests — Exercise migration, user consent and replay across launch boundaries.
// INVARIANT: Synthetic SwiftData and isolated defaults only, never the active app group or HealthKit.
// WHY: A module toggle must cover every surface and launching twice must preserve a single meal.

import Foundation
import SwiftData
import Testing
@testable import Ballast

@MainActor
@Suite("Nutrition consolidation")
struct NutritionIntegrationTests {
    @Test("Reopening the existing points store preserves history, goals and reminders")
    func reopenStore() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "default.store")
        let item = UUID()
        do {
            let schema = Schema([DailyLog.self, PointEntry.self, ReminderSchedule.self, UserGoals.self, WeeklySummary.self])
            let legacy = ModelConfiguration(schema: schema, url: file, cloudKitDatabase: .none)
            let original = try ModelContainer(for: schema, configurations: [legacy])
            let goals = UserGoals()
            goals.proteinTarget = 6.5
            original.mainContext.insert(goals)
            original.mainContext.insert(ReminderSchedule(title: "Lunch", isEnabled: true))
            let log = DailyLog(dateString: "2026-12-08")
            let entry = PointEntry(category: .protein, delta: 2.5)
            entry.id = item
            log.entries = [entry]
            log.recalculateTotals()
            original.mainContext.insert(log)
            try original.mainContext.save()
        }
        for _ in 0...1 {
            let reopened = try NutritionRuntime.container(at: file)
            let history = try reopened.mainContext.fetch(FetchDescriptor<DailyLog>())
            #expect(history.count == 1)
            #expect(history.first?.entries.first?.id == item)
            #expect(history.first?.proteinPoints == 2.5)
            #expect(try reopened.mainContext.fetch(FetchDescriptor<UserGoals>()).map(\.proteinTarget) == [6.5])
            #expect(try reopened.mainContext.fetch(FetchDescriptor<ReminderSchedule>()).map(\.displayTitle) == ["Lunch"])
        }
    }

    @Test("A disabled feature rejects new widget taps and shortcuts without deleting queued meals")
    func disabled() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let intent = LogNutritionMealIntent(protein: 1)
        #expect(intent.execute(defaults: defaults, reloadWidgets: false).meal == nil)
        NutritionConfig.setEnabled(true, in: defaults)
        let saved = try #require(intent.execute(defaults: defaults, reloadWidgets: false).meal)
        NutritionConfig.setEnabled(false, in: defaults)
        #expect(intent.execute(defaults: defaults, reloadWidgets: false).meal == nil)
        #expect(NutritionSharedStore.recordWidgetTap(categoryRaw: "protein", defaults: defaults) == nil)
        #expect(NutritionSharedStore.loadPendingDeltas(from: defaults).isEmpty)
        #expect(NutritionSharedStore.loadPendingExternalMeals(from: defaults) == [saved])
        #expect(NutritionSharedStore.widgetSnapshot(from: defaults) == nil)
    }

    @Test("Each pre-migration dietary day remains owned by its original Health app source")
    func previousSource() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = NutritionSyncVersionStore(defaults: defaults)
        let old = DailyNutritionSnapshot(dateString: "2026-12-09", proteinPoints: 2)
        first.markSynced(old)
        first.adoptExistingDays()
        let current = DailyNutritionSnapshot(dateString: "2026-12-10", proteinPoints: 1)
        first.markSynced(current)

        let next = NutritionSyncVersionStore(defaults: defaults)
        next.adoptExistingDays()
        #expect(next.belongsToPreviousSource(old.dateString))
        #expect(!next.belongsToPreviousSource(current.dateString))
        #expect(NutritionSyncPayloadBuilder.buildSamples(
            for: DailyNutritionSnapshot(dateString: old.dateString, proteinPoints: 3), versionStore: next
        ).isEmpty)
    }
}
