// GramIntegrationTests — Exercise migration, user consent and replay across launch boundaries.
// INVARIANT: Synthetic SwiftData and isolated defaults only, never the active app group or HealthKit.
// WHY: Widgets must wait for a readable log, and launch retries must preserve existing data.

import Foundation
import SwiftData
import Testing
@testable import Gram

@MainActor
@Suite("Gram handoff")
struct GramIntegrationTests {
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
            goals.dayTypeAssignmentsData = Data(#"{"1":"training","2":"social"}"#.utf8)
            goals.dayTypeTargetsData = Data(#"{"training":{"protein":8,"carb":4.5,"fat":3}}"#.utf8)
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
            let reopened = try GramRuntime.container(at: file)
            let history = try reopened.mainContext.fetch(FetchDescriptor<DailyLog>())
            #expect(history.count == 1)
            #expect(history.first?.entries.first?.id == item)
            #expect(history.first?.proteinPoints == 2.5)
            let goals = try #require(try reopened.mainContext.fetch(FetchDescriptor<UserGoals>()).first)
            #expect(goals.proteinTarget == 6.5)
            #expect(goals.dayTypeAssignments == [1: .training, 2: .social])
            #expect(goals.dayTypeTargets[.training] == DayTargets(protein: 8, carb: 4.5, fat: 3))
            #expect(try reopened.mainContext.fetch(FetchDescriptor<ReminderSchedule>()).map(\.displayTitle) == ["Lunch"])
        }
    }

    @Test("An unreadable store remains intact after a failed open and retry")
    func unreadableStore() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "default.store")
        let unreadable = Data(repeating: 0x5a, count: 4096)
        try unreadable.write(to: file)
        for _ in 0...1 {
            #expect(throws: (any Error).self) { try GramRuntime.container(at: file) }
            #expect(try Data(contentsOf: file) == unreadable)
        }
    }

    @Test("An unavailable store blocks new widget taps and shortcuts without deleting queued meals")
    func unavailableStore() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let intent = LogGramMealIntent(protein: 1)
        #expect(intent.execute(defaults: defaults, reloadWidgets: false).meal == nil)
        GramConfig.setStoreReady(true, in: defaults)
        let saved = try #require(intent.execute(defaults: defaults, reloadWidgets: false).meal)
        GramConfig.setStoreReady(false, in: defaults)
        #expect(intent.execute(defaults: defaults, reloadWidgets: false).meal == nil)
        #expect(GramSharedStore.recordWidgetTap(categoryRaw: "protein", defaults: defaults) == nil)
        #expect(try GramSharedStore.loadPendingDeltas(from: defaults).isEmpty)
        #expect(try GramSharedStore.loadPendingExternalMeals(from: defaults) == [saved])
        #expect(GramSharedStore.widgetSnapshot(from: defaults) == nil)
    }

    @Test("Only days exported by Ballast are protected, even after digest eviction and relaunch")
    func previousSource() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = NutritionSyncVersionStore(defaults: defaults)
        let original = DailyNutritionSnapshot(dateString: "2026-12-08", proteinPoints: 2)
        first.markSynced(original)
        defaults.set([original.dateString], forKey: "ballast.nutrition.previousSourceDays")
        let old = DailyNutritionSnapshot(dateString: "2026-12-09", proteinPoints: 2)
        first.markSynced(old)
        _ = first.nextVersion(for: DietaryNutrientKind.energy.syncIdentifier(for: "2026-12-07"))
        first.adoptExistingDays()
        let current = DailyNutritionSnapshot(dateString: "2026-12-10", proteinPoints: 1)
        first.markSynced(current)

        let next = NutritionSyncVersionStore(defaults: defaults)
        next.adoptExistingDays()
        #expect(!next.belongsToPreviousSource(original.dateString))
        #expect(next.belongsToPreviousSource("2026-12-07"))
        #expect(next.belongsToPreviousSource(old.dateString))
        #expect(!next.belongsToPreviousSource(current.dateString))
        #expect(NutritionSyncPayloadBuilder.buildSamples(
            for: DailyNutritionSnapshot(dateString: old.dateString, proteinPoints: 3), versionStore: next, force: true
        ).isEmpty)
        #expect(NutritionSyncPayloadBuilder.buildSamples(
            for: DailyNutritionSnapshot(dateString: original.dateString, proteinPoints: 3), versionStore: next
        ).count == 4)
    }

    @Test("Direct Gram upgrades keep original Health export ownership")
    func directUpgrade() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let versions = NutritionSyncVersionStore(defaults: defaults)
        let snapshot = DailyNutritionSnapshot(dateString: "2026-12-14", proteinPoints: 2)
        versions.markSynced(snapshot)
        versions.adoptExistingDays()
        #expect(!versions.belongsToPreviousSource(snapshot.dateString))
    }
}
