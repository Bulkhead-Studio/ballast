// BridgeTests — Exercise the upgrade, access editor and WorkoutKit delivery states.
// INVARIANT: A rebuilt UI cannot grant extra permission or invent a scheduled workout.
// WHY: The person making a change needs the same evidence as the agent.
import Foundation
import Testing
import HealthKit
import BulkheadCore
import BulkheadHealth
@testable import Ballast

@MainActor @Test func combinedAppEndpointsStayPausedUntilReconfirmed() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = CoordinatedContainerFileStore(rootURL: directory)
    let router = BallastCommandRouter(store: store)
    let processor = WorkoutInboxProcessor(store: store, scheduler: LiveWorkoutKitScheduler(), deviceID: UUID())
    let runningOnly = BallastFeatures(recovery: false, strength: false, running: true)
    _ = try router.updateConfig(.init(privateWebhooksScope: true, features: runningOnly))
    let keychain = InMemoryKeychainStore()
    let endpoint = WebhookConfiguration(endpointURL: URL(string: "https://example.test/finish"), isEnabled: true)
    try keychain.setData(JSONEncoder().encode(endpoint), forAccount: "ballast.webhook.config.v1")
    let config = try await BallastAppState.restoreBridge(router, using: processor)
    #expect(!config.scopes.privateWebhooks)
    let previous = BallastAppState.loadWebhookConfiguration(keychain)
    #expect(!previous.isEnabled && previous.endpointURL == endpoint.endpointURL)
    _ = try router.updateConfig(.init(privateWebhooksScope: true))
    #expect(try await BallastAppState.restoreBridge(router, using: processor).scopes.privateWebhooks)
    #expect(!BallastAppState.loadWebhookConfiguration(keychain).isEnabled)
}

@Test func managedRunsRequireMatchingPrescriptionAndDelivery() throws {
    var slot = TrainingSlot(day: "2027-09-08", time: "11:15", timeZone: "UTC", title: "Intervals",
                            goal: .init(goalKind: .timeSeconds, goalValue: 900))
    let old = try WorkoutPlanBuilder.buildWorkoutPlan(from: #require(slot.watchPlan))
    slot.goal = .init(goalKind: .timeSeconds, goalValue: 3600)
    let current = try WorkoutPlanBuilder.buildWorkoutPlan(from: #require(slot.watchPlan))
    let original = try JSONEncoder().encode(TrainingEntry(slot: slot))
    for delivery in [TrainingDelivery.unconfirmed, .scheduled] {
        var fields = try #require(JSONSerialization.jsonObject(with: original) as? [String: Any])
        fields["delivery"] = delivery.rawValue
        let entry = try JSONDecoder().decode(TrainingEntry.self, from: JSONSerialization.data(withJSONObject: fields))
        for composition in [old, current] {
            let watch = ScheduledWatchPlanSummary(id: slot.id, displayName: slot.title, activityType: slot.activity,
                                                  scheduledDate: slot.date, isComplete: false, composition: composition)
            let row = try #require(TrainingSession.schedule(entries: [entry], watch: [watch]).first)
            #expect((row.status == .scheduled) == (delivery == .scheduled && composition == current))
            #expect(TrainingSession.schedule(entries: [entry], watch: [watch, watch]).first?.status == .pending)
        }
    }
}

@Test func theUpgradeKeepsMCPAndDropsGlobalAccess() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = CoordinatedContainerFileStore(rootURL: directory)
    let router = BallastCommandRouter(store: store)
    let processor = WorkoutInboxProcessor(store: store, scheduler: LiveWorkoutKitScheduler(), deviceID: UUID())
    _ = try router.updateConfig(.init(strengthScope: true, ballastMCPScope: true, macHealthBridgeScope: true,
                                      requireAgentApprovalScope: true, openMCPAccessScope: true, aiMode: .chatGPT,
                                      features: BallastFeatures(nutrition: .points)))
    let current = try await BallastAppState.restoreBridge(router, using: processor)
    #expect(current.scopes.ballastMCP && current.scopes.requireAgentApproval && current.scopes.macHealthBridge)
    #expect(!current.scopes.openMCPAccess && !current.scopes.strength && !current.scopes.journal)
    #expect(current.features == .bridge && current.aiMode == .off)
    #expect(router.agentGrant(agentID: "unknown") == nil)
    #expect(try await BallastAppState.restoreBridge(router, using: processor) == current)
}

@Test func freshInstallRequiresExplicitAccess() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = CoordinatedContainerFileStore(rootURL: directory)
    let router = BallastCommandRouter(store: store)
    let processor = WorkoutInboxProcessor(store: store, scheduler: LiveWorkoutKitScheduler(), deviceID: UUID())
    let config = try await BallastAppState.restoreBridge(router, using: processor)
    #expect(!config.scopes.ballastMCP && !config.scopes.macHealthBridge && !config.scopes.privateWebhooks)
}

@Test func onlyDeviceCachesAreExcludedFromBackup() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = CoordinatedContainerFileStore(rootURL: directory.appending(path: "calendar"),
                                              healthCacheURL: directory.appending(path: "health"))
    try store.saveConfig(.init())
    let localState = directory.appending(path: "state")
    try BallastAppState.prepareDeviceStorage(store, localState: localState)
    for folder in [localState, store.healthCacheURL] {
        #expect(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }
    #expect(try store.rootURL.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup != true)
}

@Test func permissionsAreExplicitAndConsistent() {
    let afterRun = AccessDraft(nil, workoutsOnly: true)
    #expect(afterRun.permissions == [.workoutsRead])
    #expect(!afterRun.canSave)
    var draft = AccessDraft(nil)
    #expect(!draft.canSave)
    draft.name = "running-agent"
    #expect(draft.canSave)
    #expect(!draft.permissions.contains(.trainingWrite))
    #expect(!draft.permissions.contains(.medicationsRead))
    draft.set(.trainingWrite, to: true)
    #expect(draft.permissions.isSuperset(of: [.trainingRead, .trainingWrite]))
    draft.set(.trainingRead, to: false)
    #expect(!draft.permissions.contains(.trainingWrite))
    draft.name = AgentGrant.builtInID
    #expect(!draft.canSave)
    draft.name = "invalid ID"
    #expect(!draft.canSave)
    let legacy = AgentGrant(agentID: "runner", capabilities: [.strengthRead, .nutritionWrite, .workoutsRead])
    #expect(AccessDraft(legacy).permissions == [.workoutsRead])
}

@Test func onlyRetiredReminderRequestsAreRemoved() {
    #expect(AccessoryMigration.isRetired("gram_reminder_2"))
    #expect(AccessoryMigration.isRetired("gram_weekly_summary"))
    #expect(AccessoryMigration.isRetired("ballast.scale.held-123"))
    #expect(!AccessoryMigration.isRetired("training"))
}

@Test func trainingMergesWatchOccurrencesWithoutLosingDifferentDaysOrActivities() throws {
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    let plan = PlannedWatchWorkout(activityType: "running", displayName: "Intervals", scheduledFor: date.addingTimeInterval(20))
    let lift = PlannedWatchWorkout(activityType: "strength_training", displayName: "Squat", scheduledFor: date.addingTimeInterval(-3600))
    let completed = ScheduledWatchPlanSummary(id: plan.id, displayName: "Intervals", activityType: "running", scheduledDate: date, isComplete: true)
    let next = ScheduledWatchPlanSummary(id: plan.id, displayName: "Intervals", activityType: "running", scheduledDate: date.addingTimeInterval(86400), isComplete: false)
    let undated = ScheduledWatchPlanSummary(id: UUID(), displayName: "Ride", activityType: "cycling", scheduledDate: nil, isComplete: false)
    let slots = [plan, lift].map { TrainingEntry(slot: TrainingSlot(watchPlan: $0)) }
    let sessions = TrainingSession.schedule(entries: slots, watch: [next, undated, completed])
    #expect(sessions.map(\.title) == ["Squat", "Intervals", "Intervals", "Ride"])
    #expect(sessions.map(\.status) == [.pending, .completed, .scheduled, .scheduled])
    #expect(sessions.map { $0.slot?.id } == [lift.id, plan.id, nil, nil])
    #expect(Set(sessions.map(\.id)).count == sessions.count)
}

@Test func staleWatchPlansNeverResurrectFinishedOrSkippedRuns() throws {
    let slot = TrainingSlot(day: "2027-09-08", time: "11:15", timeZone: "UTC", title: "Intervals")
    let date = try #require(slot.date)
    let row = ScheduledWatchPlanSummary(id: slot.id, displayName: slot.title, activityType: slot.activity,
                                       scheduledDate: date, isComplete: false)
    let original = try JSONEncoder().encode(TrainingEntry(slot: slot))
    let decoder = JSONDecoder()
    let now = date.addingTimeInterval(-600)
    for status in [TrainingStatus.planned, .skipped, .cancelled, .completed] {
        var object = try #require(JSONSerialization.jsonObject(with: original) as? [String: Any])
        object["status"] = status.rawValue
        let entry = try decoder.decode(TrainingEntry.self, from: JSONSerialization.data(withJSONObject: object))
        let rows = TrainingSession.upcomingSchedule(entries: [entry], watch: [row], features: .init())
        #expect(rows.contains(where: { $0.isUpcoming(at: now) }) == (status == .planned))
        #expect(TrainingSession.upcomingSchedule(entries: [entry], watch: [row], features: .init(running: false)).isEmpty)
    }
}

@Test func healthKitReadTypesNeverContainPerObjectTypesAndPassStoreValidation() async throws {
    let readTypes = BallastHealthKitPermissions.readTypes()
    let perObjectTypes = readTypes.filter { $0.requiresPerObjectAuthorization() }
    #expect(perObjectTypes.isEmpty, "Per-object types crash bulk requestAuthorization: \(perObjectTypes.map(\.identifier))")

    guard HKHealthStore.isHealthDataAvailable() else { return }
    let store = HKHealthStore()
    let status = try await store.statusForAuthorizationRequest(toShare: [], read: readTypes)
    #expect(status == .shouldRequest || status == .unnecessary || status == .unknown)
}

@Test func onlyFreshHealthReadsCanConfirmSync() {
    let previous = Date(timeIntervalSince1970: 100)
    let fresh = previous.addingTimeInterval(60)
    func result(_ success: Date?, error: String? = nil, locked: Bool = false) -> Date? {
        let status = SyncStatusRecord(lastSuccessAt: success, lastError: error, wasDatabaseInaccessible: locked)
        return SyncRunOutcome(status: status, syncedWorkouts: [], syncedDailySummaries: [],
                              deferredUntilUnlock: locked).confirmation(after: previous)
    }
    #expect(result(fresh) == fresh)
    #expect(result(nil) == nil)
    #expect(result(previous) == nil)
    #expect(result(previous.addingTimeInterval(-1)) == nil)
    #expect(result(previous, error: "Failed") == nil)
    #expect(result(fresh, error: "Failed") == nil)
    #expect(result(fresh, locked: true) == nil)
}
