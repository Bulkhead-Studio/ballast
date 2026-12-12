// TrainingTests — Exercise review, retries and rolling schedule with an independent device.
// INVARIANT: A write to the inbox or a successful API call is not proof of scheduling.
// WHY: Use a date-sensitive fake with overflow and silent failures, without live Health data.

import Foundation
import Testing
import WorkoutKit
@testable import BulkheadHealth

private actor Watch: WatchWorkoutScheduling {
    nonisolated let capacity: Int
    let discard: Bool
    var rows: [ScheduledWatchPlanSummary] = []
    var submitted: [UUID] = []
    var removed: [UUID] = []
    init(_ cap: Int = 50, discard: Bool = false) { capacity = cap; self.discard = discard }
    nonisolated func isSupported() -> Bool { true }
    func authorizationState() async -> WatchSchedulerAuthState { .authorized }
    func requestAuthorization() async -> WatchSchedulerAuthState { .authorized }
    func schedule(_ plan: PlannedWatchWorkout) async throws -> WorkoutPlan {
        let result = try WorkoutPlanBuilder.buildWorkoutPlan(from: plan)
        submitted.append(plan.id)
        if !discard && rows.count < capacity { add(plan) }
        return result
    }
    func add(_ plan: PlannedWatchWorkout, complete: Bool = false) {
        rows.append(ScheduledWatchPlanSummary(id: plan.id, displayName: plan.displayName,
            activityType: plan.activityType, scheduledDate: plan.scheduledFor, isComplete: complete))
    }
    func complete(_ plan: PlannedWatchWorkout) {
        rows.removeAll { $0.id == plan.id }
        add(plan, complete: true)
    }
    func remove(_ plan: PlannedWatchWorkout) async throws {
        removed.append(plan.id)
        rows.removeAll { $0.id == plan.id && $0.scheduledDate == plan.scheduledFor }
    }
    func scheduledPlans() async -> [ScheduledWatchPlanSummary] { rows }
}

private struct Fixture {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: CoordinatedContainerFileStore { .init(rootURL: dir) }
    var router: BallastCommandRouter { .init(store: store) }
    func cleanup() { try? FileManager.default.removeItem(at: dir) }
    let program = TrainingProgram(name: "Eight weeks", startDay: "2027-03-08", timeZone: "America/New_York", weeks: 8)
    func run(_ day: String, time: String = "07:00") -> TrainingSlot {
        TrainingSlot(programID: program.id, day: day, time: time, timeZone: program.timeZone, title: "Easy",
                     goal: PlannedWorkoutStep(goalKind: .timeSeconds, goalValue: 1200))
    }
    var block: TrainingBatch {
        var actions: [TrainingAction] = [.program(program)]
        for day in ["2027-03-08", "2027-03-10", "2027-03-13"] {
            actions.append(.put(run(day), repeatWeeks: 8))
        }
        for day in ["2027-03-08", "2027-03-12"] {
            actions.append(.put(TrainingSlot(programID: program.id, day: day, time: "18:00", timeZone: program.timeZone,
                title: "Lift", activity: "strength_training", exercises: [StrengthExercise(name: "Squat")]), repeatWeeks: 8))
        }
        return TrainingBatch(id: UUID(), baseRevision: 0, actions: actions)
    }
    var now: Date { run("2027-03-08",time: "06:00").date! }
}

@Test func mixedBlockPublishesOnceWithApprovalAndSurvivesReplay() async throws {
    let f = Fixture()
    defer { f.cleanup() }
    let batch = f.block
    let preview = try f.router.trainingPreview(batch, agentID: "coach")
    #expect(preview.created == 40)
    #expect(try f.router.trainingCalendar().entries.isEmpty)
    let queued = try await f.router.submitTraining(batch, digest: preview.digest, agentID: "coach")
    #expect(queued.status == "queued")
    let watch = Watch()
    let actor = WorkoutInboxProcessor(store: f.store, scheduler: watch)
    _ = try await actor.processInbox(now: f.now)
    #expect(await watch.submitted.isEmpty)
    try await actor.review(batch.id, digest: preview.digest, approve: true, now: f.now)
    let saved = try f.router.trainingCalendar()
    #expect(saved.revision == 1)
    #expect(Set(saved.entries.map(\.id)).count == 40)
    #expect(saved.entries.filter { $0.slot.activity == "strength_training" }.count == 16)
    #expect(saved.entries.filter { $0.delivery == .scheduled }.count == 3)
    let receipt = try await f.router.submitTraining(batch, digest: preview.digest, agentID: "coach")
    #expect(receipt.status == "accepted")
    _ = try await WorkoutInboxProcessor(store: f.store, scheduler: watch).processInbox(now: f.now)
    #expect(await watch.submitted.count == 3)
    #expect(try f.router.trainingCalendar().revision == 1)
    let next = f.run("2027-03-15",time:"06:00").date!
    _ = try await actor.processInbox(now: next)
    #expect(await watch.rows.count == 3)
    #expect(await watch.removed.count == 3)
    #expect(try f.router.trainingCalendar().entries.count == 40)
    let first = saved.entries.first { $0.slot.day == "2027-03-08" && $0.slot.activity == "running" }!
    let repeatRun = saved.entries.first { $0.slot.day == "2027-03-15" && $0.slot.activity == "running" }!
    #expect(repeatRun.slot.date!.timeIntervalSince(first.slot.date!) == 167 * 3600)
}

@Test func schedulingRespectsCapacityOwnershipReadbackAndCleanup() async throws {
    let f = Fixture()
    defer { f.cleanup() }
    let watch = Watch(2)
    let outside = f.run("2027-03-09").watchPlan!
    await watch.add(outside)
    let actor = WorkoutInboxProcessor(store:f.store, scheduler:watch)
    let a = f.run("2027-03-08"), b = f.run("2027-03-10")
    try await actor.save([.program(f.program),.put(b),.put(a)], baseRevision:0, now:f.now)
    #expect(await watch.submitted == [a.id])
    #expect(try f.router.trainingCalendar().entries.first { $0.id == b.id }?.delivery == .capacity)
    var moved = a
    moved.day = "2027-03-09"
    try await actor.save([.put(moved)], baseRevision:1, now:f.now)
    #expect(await watch.removed == [a.id])
    #expect(await watch.rows.last?.scheduledDate == moved.date)
    try await actor.save([.cancel(a.id)], baseRevision:2, now:f.now)
    #expect(await watch.rows.map(\.id) == [outside.id,b.id])
    await watch.complete(b.watchPlan!)
    _ = try await actor.processInbox(now:f.now)
    let entry = try #require(f.router.trainingCalendar().entries.first { $0.id == b.id })
    #expect(entry.watchCompleted && entry.status == .completed && entry.workoutID == nil)
    #expect(await watch.rows.map(\.id) == [outside.id])
    #expect(await watch.submitted.count == 3)
}

@Test func silentDropStaysUnconfirmedAndDoesNotExhaustCapacity() async throws {
    let f = Fixture()
    defer { f.cleanup() }
    let watch = Watch(1,discard:true)
    let actor = WorkoutInboxProcessor(store:f.store, scheduler:watch)
    try await actor.save([.program(f.program),.put(f.run("2027-03-09"))], baseRevision:0, now:f.now)
    #expect(try f.router.trainingCalendar().entries.first?.delivery == .unconfirmed)
    #expect(await watch.rows.isEmpty)
}

@Test func staleEditsPinsCancellationAndAmbiguousDatesFailAtomically() async throws {
    let f = Fixture()
    defer { f.cleanup() }
    let a = f.run("2027-03-08")
    let actor = WorkoutInboxProcessor(store:f.store, scheduler:Watch())
    try await actor.save([.program(f.program),.put(a)], baseRevision:0, now:f.now)
    let edit = TrainingBatch(id:UUID(),baseRevision:1,actions:[.skip(a.id)])
    let preview = try f.router.trainingPreview(edit,agentID:"coach")
    _ = try await f.router.submitTraining(edit,digest:preview.digest,agentID:"coach")
    var moved = a
    moved.day = "2027-03-11"
    try await actor.save([.put(moved)],baseRevision:1,now:f.now)
    #expect(try f.router.trainingReceipt(id:edit.id,agentID:"coach")?.status == "rejected")
    #expect(throws:TrainingError.self) { try f.router.trainingPreview(TrainingBatch(id:UUID(),baseRevision:2,actions:[.skip(a.id)]),agentID:"coach") }
    for day in ["2027-03-14","2027-11-07","2027-02-30"] {
        var invalid = f.run(day,time:day == "2027-11-07" ? "01:30":"02:30")
        invalid.programID = nil
        await #expect(throws: TrainingError.self) {
            try await actor.save([.cancel(a.id),.put(invalid)],baseRevision:2,now:f.now)
        }
    }
    #expect(try f.router.trainingCalendar().entries.first?.slot == moved)
    try await actor.save([.cancel(a.id)],baseRevision:2,now:f.now)
    await #expect(throws: TrainingError.self) {
        try await actor.save([.put(a)],baseRevision:3,now:f.now)
    }
}

@Test func anUnmanagedRepeatCannotCompleteOrEvictAnOwnedMinute() async throws {
    let f = Fixture()
    defer { f.cleanup() }
    let watch = Watch(2)
    let slot = f.run("2027-03-08")
    var other = slot
    other.day = "2027-03-10"
    let actor = WorkoutInboxProcessor(store: f.store, scheduler: watch)
    try await actor.save([.program(f.program), .put(slot)], baseRevision: 0, now: f.now)
    await watch.add(other.watchPlan!, complete: true)
    _ = try await actor.processInbox(now: f.now)
    #expect(await watch.rows.count == 2)
    #expect(await watch.removed.isEmpty)
    #expect(try f.router.trainingCalendar().entries.first?.status == .planned)
    #expect(try f.router.trainingCalendar().entries.first?.delivery == .scheduled)
}

@Test func invalidRequestCannotBlockOfflineEdits() async throws {
    let f = Fixture()
    defer { f.cleanup() }
    let dir = f.dir.appendingPathComponent("training/requests")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data("{}".utf8).write(to: dir.appendingPathComponent(UUID().uuidString.lowercased() + ".json"))
    let actor = WorkoutInboxProcessor(store: f.store, scheduler: Watch())
    try await actor.save([.program(f.program)], baseRevision: 0, now: f.now)
    #expect(try f.router.trainingCalendar().programs.count == 1)
}

@Test func previewEstimatesOnlyNextSevenDaysAndPrioritizesUpcomingSessions() async throws {
    let f = Fixture()
    defer { f.cleanup() }
    let preview = try TrainingCalendar().applying(f.block, agentID: "coach", now: f.now).preview
    #expect(preview.watchChanges == 3)
    let watch = Watch(1)
    let actor = WorkoutInboxProcessor(store: f.store, scheduler: watch)
    let late = f.run("2027-03-08", time: "05:00"), next = f.run("2027-03-08", time: "09:00")
    try await actor.save([.program(f.program), .put(late), .put(next)], baseRevision: 0, now: f.now)
    #expect(await watch.submitted == [next.id])
}

@Test func revisionsAndScopedDelegationProtectManualDecisions() async throws {
    let f = Fixture()
    defer { f.cleanup() }
    let watch = Watch()
    let actor = WorkoutInboxProcessor(store: f.store, scheduler: watch)
    let first = f.run("2027-03-08")
    try await actor.save([.program(f.program), .put(first)], baseRevision: 0, now: f.now)
    let grant = TrainingGrant(agentID:"coach", programID:f.program.id, throughDay:"2027-03-15", actions:["move"])
    try await actor.setGrant(grant)
    let change = TrainingBatch(id: UUID(), baseRevision: 1, actions: [.move(first.id, day: "2027-03-09", time: nil)])
    #expect(try f.router.trainingPreview(change, agentID: "other").requiresApproval)
    let preview = try f.router.trainingPreview(change, agentID:"coach")
    #expect(!preview.requiresApproval)
    _ = try await f.router.submitTraining(change, digest:preview.digest, agentID:"coach")
    _ = try await actor.processInbox(now:f.now)
    #expect(try f.router.trainingReceipt(id:change.id,agentID:"coach")?.status == "accepted")
    let beyond = TrainingBatch(id:UUID(),baseRevision:2,actions:[.move(first.id,day:"2027-03-18",time:nil)])
    #expect(try f.router.trainingPreview(beyond,agentID:"coach").requiresApproval)
    try await actor.revert(baseRevision:2)
    let saved = try f.router.trainingCalendar()
    #expect(saved.revision == 3 && saved.entries.first?.slot == first)
}

@Test func linkedWorkoutsUseExplicitIdentityAndManualUnlinkPersists() async throws {
    let f = Fixture()
    defer { f.cleanup() }
    let a = f.run("2027-03-09")
    let actor = WorkoutInboxProcessor(store:f.store,scheduler:Watch())
    try await actor.save([.program(f.program),.put(a)],baseRevision:0,now:f.now)
    let recorded = WorkoutDeltaRecord(externalUUID:UUID(),activityType:"running",start:f.now,
        end:f.now.addingTimeInterval(1800),durationSeconds:1800,trainingPlanID:a.id)
    try f.store.saveWorkout(recorded)
    _ = try await actor.processInbox(now:f.now)
    let saved = try f.router.trainingCalendar()
    #expect(saved.entries.first?.status == .completed)
    #expect(saved.entries.first?.workoutID == recorded.id)
    try await actor.save([.unlink(a.id)],baseRevision:saved.revision,now:f.now)
    _ = try await actor.processInbox(now:f.now)
    #expect(try f.router.trainingCalendar().entries.first?.status == .planned)
    #expect(try f.store.loadWorkouts().count == 1)
}

@Test func aMissedTimeIsNeverBackfilledAndMetadataEditsDoNotResend() async throws {
    let f = Fixture()
    defer { f.cleanup() }
    let watch = Watch()
    let actor = WorkoutInboxProcessor(store:f.store,scheduler:watch)
    let missed = f.run("2027-03-08",time:"05:00")
    var run = f.run("2027-03-08")
    try await actor.save([.program(f.program), .put(missed), .put(run)], baseRevision:0, now:f.now)
    #expect(await watch.submitted == [run.id])
    run.notes = "Meet at the park"
    try await actor.save([.put(run)],baseRevision:1,now:f.now)
    #expect(await watch.submitted == [run.id])
    #expect(await watch.removed.isEmpty)
    run.goal = PlannedWorkoutStep(goalKind:.timeSeconds, goalValue:1800)
    try await actor.save([.put(run)],baseRevision:2,now:f.now)
    #expect(await watch.rows.count == 1)
    #expect(await watch.submitted == [run.id,run.id])
    #expect(await watch.removed == [run.id])
}

@Test func duplicateRowsAreCleanedWithoutTouchingUntrackedWorkouts() async throws {
    let f = Fixture()
    defer { f.cleanup() }
    let watch = Watch(3)
    let actor = WorkoutInboxProcessor(store:f.store,scheduler:watch)
    let run = f.run("2027-03-09"), outside = f.run("2027-03-09")
    await watch.add(outside.watchPlan!)
    try await actor.save([.program(f.program), .put(run)],baseRevision:0,now:f.now)
    await watch.add(run.watchPlan!)
    _ = try await actor.processInbox(now:f.now)
    #expect(await watch.rows.map(\.id) == [outside.id,run.id])
    #expect(await watch.removed == [run.id])
    _ = try await actor.processInbox(now:f.now)
    #expect(await watch.submitted == [run.id,run.id])
}

@Test func declineReplayAndConcurrentApprovalsCannotOverwriteManualIntent() async throws {
    let f = Fixture()
    defer { f.cleanup() }
    let watch = Watch()
    let actor = WorkoutInboxProcessor(store:f.store,scheduler:watch)
    let batch = f.block
    let preview = try f.router.trainingPreview(batch,agentID:"coach")
    _ = try await f.router.submitTraining(batch,digest:preview.digest,agentID:"coach")
    try await actor.review(batch.id,digest:preview.digest,approve:false,now:f.now)
    let replay = try await f.router.submitTraining(batch,digest:preview.digest,agentID:"coach")
    #expect(replay.status == "rejected")
    #expect(try f.router.trainingRequests().isEmpty)
    let conflicting = TrainingBatch(id:batch.id,baseRevision:0,actions:[.program(f.program)])
    let alternate = try f.router.trainingPreview(conflicting,agentID:"coach")
    await #expect(throws:TrainingError.self) {
        try await f.router.submitTraining(conflicting,digest:alternate.digest,agentID:"coach")
    }
    await withTaskGroup(of: Bool.self) { group in
        for _ in 0..<5 {
            group.addTask { (try? await actor.save([.program(f.program)],baseRevision:0,now:f.now)) != nil }
        }
        var count = 0
        for await accepted in group where accepted { count += 1 }
        #expect(count == 1)
    }
    #expect(try f.router.trainingCalendar().revision == 1)
}

@Test func statusGrantsBelongToOnePhoneAndExpireIndependentlyOfEdits() async throws {
    let f = Fixture()
    defer { f.cleanup() }
    let owner = WorkoutInboxProcessor(store: f.store, scheduler: Watch(), deviceID: UUID())
    let other = WorkoutInboxProcessor(store: f.store, scheduler: Watch(), deviceID: UUID())
    let now = f.now
    #expect(!f.router.canReadChangeStatus(agentID: "coach", now: now))
    try await owner.setStatusAccess(agentID: "coach", allowed: true, now: now)
    #expect(f.router.canReadChangeStatus(agentID: "coach", now: now))
    #expect(!f.router.canReadChangeStatus(agentID: "coach", now: now.addingTimeInterval(-1)))
    #expect(!f.router.canReadChangeStatus(agentID: "coach", now: now.addingTimeInterval(86400)))
    #expect(!f.router.canReadChangeStatus(agentID: "other", now: now))
    #expect(try f.router.trainingCalendar().revision == 0)
    #expect(try f.router.trainingCalendar().grant == nil)
    await #expect(throws: TrainingError.self) { try await other.setStatusAccess(agentID: "other", allowed: true) }
    await #expect(throws: TrainingError.self) { try await owner.setStatusAccess(agentID: "bad id", allowed: true) }

    try await owner.setStatusAccess(agentID: "other", allowed: true, now: now)
    try await owner.setStatusAccess(agentID: "coach", allowed: false, now: now)
    #expect(!f.router.canReadChangeStatus(agentID: "coach", now: now))
    #expect(f.router.canReadChangeStatus(agentID: "other", now: now))
    _ = try f.router.updateConfig(.init(telegraphMCPScope: false))
    #expect(!f.router.canReadChangeStatus(agentID: "other", now: now))
    await #expect(throws: TrainingError.self) { try await owner.setStatusAccess(agentID: "coach", allowed: true) }
    _ = try f.router.updateConfig(.init(telegraphMCPScope: true))
    try await other.claimCalendar()
    #expect(!f.router.canReadChangeStatus(agentID: "other", now: now))
}

@Test func remoteStatusRequiresReadableSyncedState() async throws {
    let f = Fixture()
    defer { f.cleanup() }
    let owner = WorkoutInboxProcessor(store: f.store, scheduler: Watch(), deviceID: UUID())
    try await owner.setStatusAccess(agentID: "reader", allowed: true)
    #expect(f.router.canReadChangeStatus(agentID: "reader"))
    #expect(!f.router.canReadChangeStatus(agentID: "Reader"))
    for path in ["config/ballast-config.json", "training/calendar.json"] {
        let file = f.dir.appendingPathComponent(path)
        let data = try Data(contentsOf: file)
        try FileManager.default.removeItem(at: file)
        #expect(!f.router.canReadChangeStatus(agentID: "reader"))
        try Data("{".utf8).write(to: file)
        #expect(!f.router.canReadChangeStatus(agentID: "reader"))
        try data.write(to: file)
        #expect(f.router.canReadChangeStatus(agentID: "reader"))
    }
}
