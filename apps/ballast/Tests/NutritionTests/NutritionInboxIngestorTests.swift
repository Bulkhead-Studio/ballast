import BulkheadHealth
import Foundation
import SwiftData
import Testing
import WorkoutKit
@testable import Ballast

private struct NoWatch: WatchWorkoutScheduling {
    let capacity = 0
    func isSupported() -> Bool { false }
    func authorizationState() async -> WatchSchedulerAuthState { .unsupported }
    func requestAuthorization() async -> WatchSchedulerAuthState { .unsupported }
    func scheduledPlans() async -> [ScheduledWatchPlanSummary] { [] }
    func remove(_ planned: PlannedWatchWorkout) async throws { Issue.record("Unexpected Watch removal") }
    func schedule(_ planned: PlannedWatchWorkout) async throws -> WorkoutPlan { throw GramTargetError.disabled }
}

@Suite("NutritionInboxIngestor")
@MainActor
struct NutritionInboxIngestorTests {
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
        NutritionConfig.setEnabled(true, in: defaults)
        return (defaults, suiteName)
    }

    @Test("Nutrition saves only delegated targets and drops stale meal authority")
    func delegatedTargetsAndMeals() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let container = try makeTestContainer()
        let context = container.mainContext
        let goals = UserGoals()
        goals.heightCm = 180
        goals.age = 37
        goals.useWeeklyDistribution = true
        goals.dayTypeAssignments = [1: .training, 2: .rest]
        goals.dayTypeTargets = [.rest: DayTargets(protein: 5, carb: 3.5, fat: 4)]
        context.insert(goals)
        try context.save()

        let store = CoordinatedContainerFileStore(rootURL: directory)
        let ingest = NutritionInboxIngestor(store: store, defaults: defaults)
        let processor = WorkoutInboxProcessor(store: store, scheduler: NoWatch(), deviceID: UUID())
        let draft = AgentGrant(agentID: "food", capabilities: [.nutritionRead, .nutritionWrite])
        let issued = try await processor.setAgentGrant(agentID: draft.agentID, grant: draft)
        let caller = AgentDelegation(try #require(issued))
        try ingest.reconcileTargets(in: context)
        let inbox = GramTargetsInbox(store: store)
        let targets = try inbox.targets(for: caller).0
        let json = #"{"base":{"carb":5.5},"profiles":{"rest":{"protein":6}},"assignments":{"7":"rest"}}"#
        let patch = try JSONDecoder().decode(GramTargetPatch.self, from: Data(json.utf8))
        let id = UUID()
        _ = try inbox.submit(patch, id: id, baseRevision: targets.revision, caller: caller)
        try ingest.reconcileTargets(in: context)

        let fresh = ModelContext(container)
        let saved = try #require(try fresh.fetch(FetchDescriptor<UserGoals>()).first)
        #expect(saved.carbTarget == 5.5 && saved.proteinTarget == 7)
        #expect(saved.heightCm == 180 && saved.age == 37)
        #expect(saved.dayTypeAssignments == [1: .training, 2: .rest, 7: .rest])
        #expect(saved.dayTypeTargets[.rest] == .init(protein: 6, carb: 3.5, fat: 4))
        #expect(try inbox.targets(for: caller, changeID: id).1 == .applied)

        let meal = PlannedGramMeal(id: UUID(), delegation: caller, dateString: "2027-02-01",
                                   proteinPoints: 2, carbPoints: 1, fatPoints: 2, label: "Meal")
        try store.saveGramMeal(meal)
        try await processor.setAgentGrant(agentID: draft.agentID, grant: draft)
        let ignored = try ingest.reconcile(in: context)
        #expect(ignored.ingestedIDs.isEmpty)
        #expect(try context.fetch(FetchDescriptor<DailyLog>()).isEmpty)
    }

    @Test("Ingests pending meal, idempotently replaces on upsert, and removes on cancel")
    func ingestUpsertAndCancelLifecycle() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gram-inbox-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let container = try makeTestContainer()
        let context = container.mainContext
        let store = CoordinatedContainerFileStore(rootURL: tempDir)
        let ingestor = NutritionInboxIngestor(store: store, defaults: defaults)

        let mealID = UUID()
        let initialMeal = PlannedGramMeal(
            id: mealID,
            dateString: "2026-12-09",
            proteinPoints: 1.5,
            carbPoints: 1.0,
            fatPoints: 0.5,
            fiberGrams: 8,
            waterMilliliters: 500,
            label: "Chicken Rice Bowl",
            emoji: "🍗",
            note: "Coach estimate",
            status: .pending
        )
        try store.saveGramMeal(initialMeal)

        // 1. Initial ingest creates grouped entries, updates totals + fiber/water, marks .ingested.
        let first = try ingestor.reconcile(in: context)
        #expect(first.ingestedIDs == [mealID])
        #expect(first.cancelledIDs.isEmpty)
        #expect(first.touchedLogs.count == 1)

        let log = try #require(first.touchedLogs.first)
        #expect(log.dateString == "2026-12-09")
        #expect(log.proteinPoints == 1.5)
        #expect(log.carbPoints == 1.0)
        #expect(log.fatPoints == 0.5)
        #expect(log.fiberGrams == 8)
        #expect(log.waterMilliliters == 500)
        #expect(log.estimatedCalories == 560)
        #expect(log.entries.count == 3)
        #expect(log.entries.allSatisfy { $0.mealGroupId == mealID && $0.label == "Chicken Rice Bowl" && $0.emoji == "🍗" && $0.note == "Coach estimate" })
        #expect(try store.loadGramMeal(id: mealID)?.status == .ingested)

        // 2. Re-running reconcile when already .ingested is a clean no-op.
        let noop = try ingestor.reconcile(in: context)
        #expect(noop.touchedLogs.isEmpty)
        #expect(noop.ingestedIDs.isEmpty)

        // 3. Coach upsert with same UUID replaces prior entries & adjusts fiber/water without duplication.
        let updatedMeal = PlannedGramMeal(
            id: mealID,
            dateString: "2026-12-09",
            proteinPoints: 2.0,
            carbPoints: 1.5,
            fatPoints: 1.0,
            fiberGrams: 10,
            waterMilliliters: 250,
            label: "Double Chicken Bowl",
            emoji: "🍗",
            note: "Adjusted portion",
            status: .pending
        )
        try store.saveGramMeal(updatedMeal)

        let second = try ingestor.reconcile(in: context)
        #expect(second.ingestedIDs == [mealID])
        #expect(log.entries.count == 3)
        #expect(log.proteinPoints == 2.0)
        #expect(log.carbPoints == 1.5)
        #expect(log.fatPoints == 1.0)
        #expect(log.fiberGrams == 10)
        #expect(log.waterMilliliters == 250)
        #expect(log.estimatedCalories == 820)
        #expect(log.entries.allSatisfy { $0.label == "Double Chicken Bowl" })

        // 4. Coach cancel removes entries, reverts fiber/water, recalculates totals, deletes inbox file.
        try store.saveGramMeal(updatedMeal.withStatus(.cancelled))
        let third = try ingestor.reconcile(in: context)
        #expect(third.cancelledIDs == [mealID])
        #expect(third.touchedLogs.map(\.dateString) == ["2026-12-09"])
        #expect(log.entries.isEmpty)
        #expect(log.proteinPoints == 0)
        #expect(log.carbPoints == 0)
        #expect(log.fatPoints == 0)
        #expect(log.fiberGrams == 0)
        #expect(log.waterMilliliters == 0)
        #expect(try store.loadGramMeal(id: mealID) == nil)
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
        NutritionSharedStore.recordExternalMeal(meal, defaults: defaults)

        let touched = try NutritionInboxIngestor.reconcilePendingExternalMeals(in: context, defaults: defaults)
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
        #expect(NutritionSharedStore.loadPendingExternalMeals(from: defaults).isEmpty)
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
        NutritionSharedStore.recordExternalMeal(meal, defaults: defaults)
        NutritionSharedStore.recordExternalMeal(drink, defaults: defaults)
        NutritionSharedStore.recordWidgetTap(categoryRaw: "carb", defaults: defaults)
        let tap = try #require(defaults.data(forKey: "gram.widget.pendingDeltas.v1"))
        let meals = try #require(defaults.data(forKey: "gram.widget.pendingMeals.v1"))
        for _ in 0...1 {
            defaults.set(tap, forKey: "gram.widget.pendingDeltas.v1")
            defaults.set(meals, forKey: "gram.widget.pendingMeals.v1")
            _ = try NutritionInboxIngestor.reconcileWidgetTaps(in: context, defaults: defaults)
            _ = try NutritionInboxIngestor.reconcilePendingExternalMeals(in: context, defaults: defaults)
            let log = try #require(try context.fetch(FetchDescriptor<DailyLog>()).first)
            #expect(log.proteinPoints == 2)
            #expect(log.carbPoints == 1)
            #expect(log.waterMilliliters == 350)
            #expect(log.entries.count == 2)
        }
    }
}
