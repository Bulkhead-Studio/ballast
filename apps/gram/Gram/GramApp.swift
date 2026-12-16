// GramApp — Opens the local points log and routes reminder actions.
// INVARIANT: Open the existing App Group store in place. Never recreate an unreadable store.
// WHY: Widget and Shortcut inputs need the same store and sync history as the dial.

import SwiftData
import SwiftUI
import UserNotifications
import WidgetKit

@main
struct GramApp: App {
    private let runtime = GramRuntime.shared
    private let notifications = ReminderDelegate()

    init() {
        let center = UNUserNotificationCenter.current()
        center.delegate = notifications
        center.setNotificationCategories([NutritionNotifications.reminderCategory])
    }

    var body: some Scene {
        WindowGroup {
            if let session = runtime.session {
                GramRootView()
                    .environment(session.health)
                    .modelContainer(session.container)
            } else if runtime.storeUnavailable {
                ContentUnavailableView {
                    Label("Food log unavailable", systemImage: "lock")
                } description: {
                    Text("Gram couldn’t open the local food log. Unlock your device and try again.")
                } actions: {
                    Button("Retry") { GramRuntime.reconcile() }
                }
                .onReceive(NotificationCenter.default.publisher(
                    for: UIApplication.protectedDataDidBecomeAvailableNotification
                )) { _ in GramRuntime.reconcile() }
            } else {
                ProgressView().task { GramRuntime.reconcile() }
            }
        }
    }
}

private final class ReminderDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.notification.request.content.categoryIdentifier == "GRAM_REMINDER" else { return }
        await NutritionNotifications.handleAction(response.actionIdentifier)
    }
}

@MainActor @Observable
final class GramRuntime {
    struct Session {
        let container: ModelContainer
        let health: HealthKitService
    }

    static let shared = GramRuntime()
    private(set) var session: Session?
    private(set) var storeUnavailable = false

    static func container(at url: URL) throws -> ModelContainer {
        let schema = Schema([DailyLog.self, PointEntry.self, ReminderSchedule.self, UserGoals.self, WeeklySummary.self])
        let configuration = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    private static func open() throws -> Session {
        let group = GramConfig.appGroupID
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

    static func reconcile() {
        if shared.session == nil {
            do {
                shared.session = try open()
                shared.storeUnavailable = false
            } catch {
                shared.storeUnavailable = true
            }
            if GramConfig.storeReady() != (shared.session != nil) {
                GramConfig.setStoreReady(shared.session != nil)
                WidgetCenter.shared.reloadAllTimelines()
            }
        }
        guard let session = shared.session else { return }
        let context = session.container.mainContext
        do {
            var changed = try GramInboxIngestor.reconcileWidgetTaps(in: context)
            changed += try GramInboxIngestor.reconcilePendingExternalMeals(in: context)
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
        guard GramConfig.storeReady() else { return }
        let day = Date().isoDateString
        let log = try context.fetch(FetchDescriptor<DailyLog>(predicate: #Predicate { $0.dateString == day })).first
        let goals = try context.fetch(FetchDescriptor<UserGoals>()).first
        let base = goals?.targetsFor(date: .now) ?? .default
        let targets = DayTargets(
            protein: base.protein,
            carb: max(0.5, base.carb + (log?.carbTargetAdjustment ?? 0)),
            fat: max(0.5, base.fat + (log?.fatTargetAdjustment ?? 0))
        )
        let snapshot = GramWidgetSnapshot(
            proteinCurrent: log?.proteinPoints ?? 0, carbCurrent: log?.carbPoints ?? 0,
            fatCurrent: log?.fatPoints ?? 0, alcoholCurrent: log?.alcoholPoints ?? 0,
            cheatCurrent: log?.cheatPoints ?? 0, totalCalories: log?.estimatedCalories ?? 0,
            proteinTarget: targets.protein, carbTarget: targets.carb, fatTarget: targets.fat,
            targetCalories: targets.estimatedCalories, dateString: day
        )
        if snapshot != GramSharedStore.loadSnapshot() {
            try GramSharedStore.saveSnapshot(snapshot)
            WidgetCenter.shared.reloadAllTimelines()
        }
    }
}
