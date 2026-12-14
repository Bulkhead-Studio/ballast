// NutritionRootView — Hosts the points dial and isolates its SwiftData store from the rest of Ballast.
// INVARIANT: Open the existing App Group store in place. Never recreate an unreadable store.
// WHY: Widgets, Shortcuts and app views share the opt-in switch and a single daily log.

import SwiftData
import SwiftUI
import WidgetKit

typealias NutritionEstimator = @MainActor (String) async throws -> MealEstimateResult

struct NutritionRootView: View {
    var openAppSettings: (() -> Void)? = nil
    var estimateMeal: NutritionEstimator? = nil
    private let runtime = NutritionRuntime.shared

    var body: some View {
        if let session = runtime.session {
            NutritionDialView(openAppSettings: openAppSettings,
                              estimateMeal: runtime.agentsEnabled ? estimateMeal : nil)
                .environment(session.health)
                .modelContainer(session.container)
        } else if runtime.storeUnavailable {
            ContentUnavailableView {
                Label("Nutrition unavailable", systemImage: "lock")
            } description: {
                Text("Ballast couldn’t open the local food log. Unlock your device and try again.")
            } actions: {
                Button("Retry") { NutritionRuntime.reconcile() }
                if let openAppSettings { Button("Ballast settings", action: openAppSettings) }
            }
        } else {
            ProgressView()
        }
    }
}

@MainActor @Observable
final class NutritionRuntime {
    struct Session {
        let container: ModelContainer
        let health: HealthKitService
    }

    static let shared = NutritionRuntime()
    private(set) var session: Session?
    private(set) var agentsEnabled = false
    private(set) var storeUnavailable = false
    private var enabled = false

    static func container(at url: URL) throws -> ModelContainer {
        let schema = Schema([DailyLog.self, PointEntry.self, ReminderSchedule.self, UserGoals.self, WeeklySummary.self])
        let configuration = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    private static func open() throws -> Session {
        let group = NutritionConfig.appGroupID
        guard !group.isEmpty,
              let folder = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            throw CocoaError(.fileReadNoPermission)
        }
        // Preserve the location selected by SwiftData's original automatic group configuration.
        let support = folder.appending(path: "Library/Application Support", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let store = try container(at: support.appending(path: "default.store"))
        let context = store.mainContext
        if try context.fetchCount(FetchDescriptor<UserGoals>()) == 0 {
            context.insert(UserGoals())
            try context.save()
        }
        let versions = NutritionSyncVersionStore()
        versions.adoptExistingDays()
        return Session(container: store, health: HealthKitService(versionStore: versions))
    }

    static func setEnabled(_ enabled: Bool, agentsEnabled: Bool) {
        let previous = shared.enabled
        let previouslyShared = NutritionConfig.isEnabled()
        shared.enabled = enabled
        shared.agentsEnabled = enabled && agentsEnabled
        if !enabled {
            shared.session?.health.deactivate()
            shared.session = nil
            shared.storeUnavailable = false
            NutritionConfig.setEnabled(false)
            if previous || previouslyShared {
                Task { await NutritionNotifications().cancelIfDisabled() }
            }
        } else {
            reconcile()
        }
        if previous != enabled || previouslyShared != NutritionConfig.isEnabled() {
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    /// The dial need not be on screen when a Shortcut, widget or agent logs a meal.
    static func reconcile() {
        guard shared.enabled else { return }
        if shared.session == nil {
            do {
                shared.session = try open()
                shared.storeUnavailable = false
                NutritionConfig.setEnabled(true)
            } catch {
                shared.storeUnavailable = true
                NutritionConfig.setEnabled(false)
                return
            }
        }
        guard let session = shared.session else { return }
        let context = session.container.mainContext
        do {
            var changed = try NutritionInboxIngestor.reconcileWidgetTaps(in: context)
            changed += try NutritionInboxIngestor.reconcilePendingExternalMeals(in: context)
            if shared.agentsEnabled {
                let inbox = NutritionInboxIngestor.makeDefault()
                try inbox.reconcileTargets(in: context)
                changed += try inbox.reconcile(in: context).touchedLogs
            }
            try context.save()
            for log in changed { session.health.scheduleNutritionWrite(log: log) }
            try syncWidget(in: context)
            shared.syncIssue = false
        } catch {
            shared.syncIssue = true
        }
    }

    private(set) var syncIssue = false

    static func syncWidget(in context: ModelContext) throws {
        guard NutritionConfig.isEnabled() else { return }
        let day = Date().isoDateString
        let log = try context.fetch(FetchDescriptor<DailyLog>(predicate: #Predicate { $0.dateString == day })).first
        let goals = try context.fetch(FetchDescriptor<UserGoals>()).first
        let base = goals?.targetsFor(date: .now) ?? .default
        let targets = DayTargets(
            protein: base.protein,
            carb: max(0.5, base.carb + (log?.carbTargetAdjustment ?? 0)),
            fat: max(0.5, base.fat + (log?.fatTargetAdjustment ?? 0))
        )
        let snapshot = NutritionWidgetSnapshot(
            proteinCurrent: log?.proteinPoints ?? 0, carbCurrent: log?.carbPoints ?? 0,
            fatCurrent: log?.fatPoints ?? 0, alcoholCurrent: log?.alcoholPoints ?? 0,
            cheatCurrent: log?.cheatPoints ?? 0, totalCalories: log?.estimatedCalories ?? 0,
            proteinTarget: targets.protein, carbTarget: targets.carb, fatTarget: targets.fat,
            targetCalories: targets.estimatedCalories, dateString: day
        )
        if snapshot != NutritionSharedStore.loadSnapshot() {
            NutritionSharedStore.saveSnapshot(snapshot)
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    static func refreshReminders() async {
        guard NutritionConfig.isEnabled(), let session = shared.session else { return }
        let context = session.container.mainContext
        guard let goals = (try? context.fetch(FetchDescriptor<UserGoals>()))?.first else { return }
        let notifications = NutritionNotifications()
        await notifications.refreshPermissionStatus()
        guard notifications.permissionStatus == .authorized else { return }
        let reminders = ((try? context.fetch(FetchDescriptor<ReminderSchedule>())) ?? []).filter(\.isEnabled)
        let day = Date().isoDateString
        let activeLog = (try? context.fetch(FetchDescriptor<DailyLog>(predicate: #Predicate { $0.dateString == day })))?.first
        let baseTargets = goals.targetsFor(date: .now)
        let targets = DayTargets(
            protein: baseTargets.protein,
            carb: max(0.5, baseTargets.carb + (activeLog?.carbTargetAdjustment ?? 0)),
            fat: max(0.5, baseTargets.fat + (activeLog?.fatTargetAdjustment ?? 0))
        )
        await notifications.scheduleReminders(reminders: reminders, log: activeLog, targets: targets)
    }
}
