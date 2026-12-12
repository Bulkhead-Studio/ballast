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

    nonisolated func isSupported() -> Bool { true }
    func authorizationState() async -> WatchSchedulerAuthState { .authorized }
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

    config.features?.running = true
    try store.saveConfig(config)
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
