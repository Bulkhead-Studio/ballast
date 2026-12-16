// FeatureWatchTests — Exercise WorkoutKit retraction through the single calendar writer.
// INVARIANT: Turning off running retracts only managed occurrences, keeping the calendar.
// WHY: The system schedule can contain an unrelated workout or a second copy at another time.
import Foundation
import Testing
import WorkoutKit
@testable import BulkheadHealth

private actor FeatureSchedule: WatchWorkoutScheduling {
    let capacity = 10
    var rows: [ScheduledWatchPlanSummary] = []
    var beforeAuthorization: (@Sendable () async -> Void)?
    func onAuthorization(_ action: @escaping @Sendable () async -> Void) { beforeAuthorization = action }

    nonisolated func isSupported() -> Bool { true }
    func authorizationState() async -> WatchSchedulerAuthState {
        await beforeAuthorization?()
        return .authorized
    }
    func requestAuthorization() async -> WatchSchedulerAuthState { .authorized }
    func scheduledPlans() async -> [ScheduledWatchPlanSummary] { rows }

    func schedule(_ planned: PlannedWatchWorkout) async throws -> WorkoutPlan {
        let plan = try WorkoutPlanBuilder.buildWorkoutPlan(from: planned)
        rows.append(.init(id: planned.id, displayName: planned.displayName, activityType: planned.activityType,
                          scheduledDate: planned.scheduledFor, isComplete: false))
        return plan
    }
    func remove(_ planned: PlannedWatchWorkout) async throws {
        rows.removeAll { $0.id == planned.id && $0.scheduledDate == planned.scheduledFor }
    }
}

@Test func suspendedSyncCannotRestoreTransferredCalendarOrRevokedGrants() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let router = BallastCommandRouter(store: store)
    let watch = FeatureSchedule()
    let first = WorkoutInboxProcessor(store: store, scheduler: watch, deviceID: UUID())
    let newOwner = UUID()
    let second = WorkoutInboxProcessor(store: store, scheduler: FeatureSchedule(), deviceID: newOwner)
    _ = try router.updateConfig(.init(ballastMCPScope: true, features: .bridge))
    try await first.setAgentGrant(agentID: "coach", grant: .init(agentID: "coach", capabilities: [.trainingRead]))
    let stale = try router.calendarData()
    let previous = try router.trainingCalendar()
    await watch.onAuthorization { try? await second.claimCalendar() }
    await #expect(throws: TrainingError.self) { try await first.processInbox() }
    #expect(throws: TrainingError.self) { try router.persist(previous, replacingData: stale) }
    let calendar = try router.trainingCalendar()
    #expect(calendar.ownerID == newOwner)
    #expect(calendar.agentGrants == nil)
}

@Test func runningRetractionLeavesOtherWatchOccurrencesAndCalendarIntact() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let router = BallastCommandRouter(store: store)
    let watch = FeatureSchedule()
    let phone = WorkoutInboxProcessor(store: store, scheduler: watch)
    let run = TrainingSlot(day: "2027-03-09", time: "11:00", timeZone: "UTC", title: "Easy",
                           goal: .init(goalKind: .timeSeconds, goalValue: 900))
    let start = try #require(run.date)
    let now = start.addingTimeInterval(-3600)
    var other = run
    other.id = UUID()
    _ = try await watch.schedule(other.prescription(at: start))
    _ = try await watch.schedule(run.prescription(at: start.addingTimeInterval(7200)))
    let unmanaged = await watch.scheduledPlans()
    try await phone.save([.put(run)], baseRevision: 0, now: now)
    #expect(await watch.scheduledPlans().count == unmanaged.count + 1)

    var config = BallastConfig()
    config.features = .init(recovery: false, strength: false, running: false, scale: true)
    try store.saveConfig(config)
    let retraction = try await phone.processInbox(now: now)
    #expect(retraction.cancelledIDs == [run.id])
    #expect(try await phone.processInbox(now: now) == InboxSyncReport())
    #expect(await watch.scheduledPlans() == unmanaged)
    let calendar = try router.trainingCalendar()
    #expect(calendar.submitted.isEmpty)
    #expect(calendar.entries.first?.id == run.id && calendar.entries.first?.status == .planned)
    #expect(calendar.entries.first?.delivery == .notApplicable)
    #expect(WatchRunPlan.upcoming(in: calendar, now: now).map(\.id) == [run.id])

    // The split can enable Health reads for every sport without resuming Watch delivery.
    let migrated = try router.updateConfig(.init(features: .bridge))
    #expect(migrated.watchDeliveryEnabled == false)
    #expect(try await phone.processInbox(now: now).scheduledIDs.isEmpty)
    #expect(await watch.scheduledPlans() == unmanaged)
    _ = try router.updateConfig(.init(watchDeliveryEnabled: true))
    #expect(try await phone.processInbox(now: now).scheduledIDs == [run.id])
    #expect(await watch.scheduledPlans().count == unmanaged.count + 1)
}

@Test func returningReservedLiftWhileStrengthIsOffFreesTheWatch() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let router = BallastCommandRouter(store: store)
    let phone = WorkoutInboxProcessor(store: store, scheduler: FeatureSchedule(), deviceID: UUID())
    var watch = WatchJournal()
    let exercise = try #require(StrengthLibrary().variant("pushup")?.prescription())
    let slot = TrainingSlot(day: "2027-03-09", title: "Lift", activity: "strength_training", exercises: [exercise])
    try await phone.save([.put(slot)], baseRevision: 0)
    func perform(_ action: LiftAction) async throws {
        let revision = try router.trainingCalendar().revision
        try await phone.performLift(.init(sessionID: slot.id, revision: revision, action: action))
    }
    let prepare = LiftAction.prepareWatch(watch.watchID)
    try await perform(prepare)
    let first = try #require(try router.trainingCalendar().entries.first)
    let offer = try #require(WatchOffer(first, library: .init()))
    try watch.accept(offer)
    try await perform(.setWatchAside)
    _ = try router.updateConfig(.init(features: .init(strength: false)))
    try watch.record(.discardEmpty)
    let batch = try #require(watch.pending)
    try await phone.receive(batch)
    #expect(try router.trainingCalendar().entries.first?.lift == nil)
    try watch.release(offer.execution)
    await #expect(throws: TrainingError.self) { try await perform(prepare) }
    _ = try router.updateConfig(.init(features: .init()))
    try await perform(prepare)
    let next = try #require(try router.trainingCalendar().entries.first)
    try watch.accept(try #require(WatchOffer(next, library: .init())))
    #expect(watch.offer?.execution != offer.execution)
}

private actor RetiredWorkoutKitMock: WatchWorkoutScheduling {
    let capacity = 0
    var rows: [ScheduledWatchPlanSummary] = []
    var queryCount = 0

    nonisolated func isSupported() -> Bool { false }
    func authorizationState() async -> WatchSchedulerAuthState {
        queryCount += 1
        return rows.isEmpty ? .unsupported : .authorized
    }
    func requestAuthorization() async -> WatchSchedulerAuthState { .unsupported }
    func scheduledPlans() async -> [ScheduledWatchPlanSummary] { rows }
    func schedule(_ planned: PlannedWatchWorkout) async throws -> WorkoutPlan {
        throw CocoaError(.featureUnsupported)
    }
    func remove(_ planned: PlannedWatchWorkout) async throws {
        rows.removeAll { $0.id == planned.id && $0.scheduledDate == planned.scheduledFor }
    }
    func seed(_ row: ScheduledWatchPlanSummary) { rows.append(row) }
}

@Test func retiredWorkoutKitRetractsLegacyManagedOnceWithoutChurningUnmanagedRows() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let router = BallastCommandRouter(store: store)

    // Seed calendar with one legacy Ballast-submitted WorkoutKit run plus one unmanaged third-party WorkoutKit row.
    let run = TrainingSlot(day: "2027-03-09", time: "11:00", timeZone: "UTC", title: "Easy",
                           goal: .init(goalKind: .timeSeconds, goalValue: 900))
    let start = try #require(run.date)
    let now = start.addingTimeInterval(-3600)
    let legacyPlan = run.prescription(at: start)
    let thirdParty = ScheduledWatchPlanSummary(id: UUID(), displayName: "ThirdParty", activityType: "running",
                                               scheduledDate: start.addingTimeInterval(3600), isComplete: false)
    let managed = ScheduledWatchPlanSummary(id: run.id, displayName: run.title, activityType: "running",
                                            scheduledDate: start, isComplete: false)

    var seeded = TrainingCalendar()
    seeded.entries = [TrainingEntry(slot: run)]
    seeded.submitted[run.id.uuidString] = legacyPlan
    try router.persist(seeded)

    let scheduler = RetiredWorkoutKitMock()
    await scheduler.seed(managed)
    await scheduler.seed(thirdParty)
    let phone = WorkoutInboxProcessor(store: store, scheduler: scheduler)

    // Pass 1: retracts ONLY Ballast's legacy managed row, leaves unmanaged third-party row intact, sets .notApplicable.
    let firstReport = try await phone.processInbox(now: now)
    #expect(firstReport.cancelledIDs == [run.id])
    #expect(await scheduler.scheduledPlans() == [thirdParty])
    let afterFirst = try router.trainingCalendar()
    #expect(afterFirst.submitted.isEmpty)
    #expect(afterFirst.entries.first?.delivery == .notApplicable)
    #expect(afterFirst.authorization == WatchSchedulerAuthState.unsupported.rawValue)

    // Pass 2 (30 minutes later): zero WorkoutKit queries and zero calendar rewrites even though unmanaged row remains.
    let queriesBefore = await scheduler.queryCount
    let secondReport = try await phone.processInbox(now: now.addingTimeInterval(1800))
    #expect(secondReport == InboxSyncReport())
    #expect(await scheduler.queryCount == queriesBefore)
    #expect(try router.trainingCalendar() == afterFirst)
}
