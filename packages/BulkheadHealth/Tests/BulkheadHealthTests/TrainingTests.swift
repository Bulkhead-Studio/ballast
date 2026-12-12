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

@Test func liftInMixedWeekSurvivesReconnectWithoutMovingFixedRun() async throws {
    let f = Fixture()
    defer { f.cleanup() }
    let watch = Watch()
    let phone = WorkoutInboxProcessor(store: f.store, scheduler: watch)
    var library = StrengthLibrary()
    let rack = GymStation(gym: "East", name: "Rack", kind: .dumbbell, weights: [20, 25])
    library.stations = [rack]
    let press = try #require(library.search("DB bench", gym: "East").first)
    #expect(press.id == "bench.db")
    var exercise = press.prescription(at: rack)
    exercise.load = 20
    exercise.rir = 2
    exercise.restSeconds = 60
    exercise.policy = LiftPolicy(maxJumpPercent: 10, allowMoreReps: true)
    let run = f.run("2027-03-09")
    let lift = TrainingSlot(programID: f.program.id, day: "2027-03-08", timeZone: run.timeZone,
        title: "Press", activity: "strength_training", exercises: [exercise])
    var missed = lift
    missed.id = UUID()
    missed.day = "2027-03-10"
    var later = missed
    later.id = UUID()
    later.day = "2027-03-12"
    try await phone.save([.program(f.program), .put(run), .put(lift), .put(missed), .put(later)],
                         baseRevision: 0, library: library, now: f.now)
    let start = LiftOperation(sessionID: lift.id, revision: 1, action: .start)
    try await phone.performLift(start, now: f.now)
    let result = SetSegment(load: 20, count: 10)
    let ordinary = SetPerformance(segments: [result], effort: .rir(2))
    let first = LiftOperation(sessionID: lift.id, revision: 2, action: .record(ordinary))
    try await phone.performLift(first, now: f.now)
    try await phone.performLift(first, now: f.now)
    let failed = SetPerformance(segments: [.init(load: 20, count: 6, partials: 1, misses: 1)], effort: .rpe(9.5))
    try await phone.performLift(.init(sessionID: lift.id, revision: 3, action: .record(failed)), now: f.now)
    let reboot = WorkoutInboxProcessor(store: f.store, scheduler: watch)
    let saved = try f.router.trainingCalendar()
    let log = try #require(saved.entries.first { $0.id == lift.id }?.lift)
    #expect(log.rows.map(\.performance) == [ordinary, failed])
    #expect(log.restUntil == f.now.addingTimeInterval(60))
    #expect(log.next?.round == 3)
    #expect(throws: TrainingError.self) {
        try f.router.trainingPreview(.init(id: UUID(), baseRevision: 4, actions: [.skip(lift.id)]), agentID: "coach")
    }
    try await reboot.performLift(.init(sessionID: lift.id, revision: 4, action: .record(ordinary)))
    try await reboot.performLift(.init(sessionID: lift.id, revision: 5, action: .finish(effort: 7)))
    let finished = try f.router.trainingCalendar()
    #expect(finished.suggestion(for: exercise)?.kind == .hold)
    #expect(finished.entries.first { $0.id == lift.id }?.workoutID == nil)
    let correction = LiftOperation(sessionID: lift.id, revision: 6, action: .correct(log.rows[1].id, ordinary))
    try await reboot.performLift(correction)
    try await reboot.performLift(first)
    let corrected = try f.router.trainingCalendar()
    let suggestion = try #require(corrected.suggestion(for: exercise))
    #expect(suggestion.kind == .hold && suggestion.load == 20 && suggestion.reason.contains("25%"))
    exercise.maxReps = 12
    #expect(corrected.suggestion(for: exercise)?.count == 11)
    var reduced = corrected
    reduced.library?.stations[0].weights = [25]
    #expect(reduced.suggestion(for: exercise)?.kind == .hold)
    exercise.policy?.allowMoreReps = false
    #expect(corrected.suggestion(for: exercise)?.kind == .hold)
    exercise.stationID = UUID()
    #expect(corrected.suggestion(for: exercise) == nil)
    let moves = try corrected.reschedule(missed.id, to: "2027-03-11", shiftRemaining: true)
    try await reboot.save(moves, baseRevision: 7, now: f.now)
    let moved = try f.router.trainingCalendar()
    #expect(moved.entries.first { $0.id == later.id }?.slot.day == "2027-03-13")
    #expect(moved.entries.first { $0.id == run.id }?.slot == run)
    #expect(await watch.submitted == [run.id])
    #expect(await watch.removed.isEmpty)
    try await reboot.revert(baseRevision: 8)
    let undone = try f.router.trainingCalendar()
    #expect(undone.entries.first { $0.id == later.id }?.slot == later)
    #expect(undone.entries.first { $0.id == lift.id }?.lift?.rows.count == 3)
}

@Test func malformedSetDoesNotOpenOrResetCalendar() async throws {
    let f = Fixture()
    defer { f.cleanup() }
    let phone = WorkoutInboxProcessor(store: f.store, scheduler: Watch())
    let lift = TrainingSlot(day: "2027-03-08", title: "Press", activity: "strength_training",
                            exercises: [StrengthExercise(name: "Press")])
    try await phone.save([.put(lift)], baseRevision: 0)
    try await phone.performLift(.init(sessionID: lift.id, revision: 1, action: .start))
    try await phone.performLift(.init(sessionID: lift.id, revision: 2, action: .record(.init(segments: [.init(count: 5)]))))
    let url = f.dir.appendingPathComponent("training/calendar.json")
    let damaged = try String(contentsOf: url, encoding: .utf8).replacingOccurrences(
        of: #""index"\s*:\s*0"#, with: #""index":9999"#, options: .regularExpression)
    try damaged.write(to: url, atomically: true, encoding: .utf8)
    #expect(throws: TrainingError.self) { try f.router.trainingCalendar() }
    #expect(try String(contentsOf: url, encoding: .utf8) == damaged)
}

@Test func skipRestoreAndShiftProtectPinsAndSurviveDST() async throws {
    let f = Fixture()
    defer { f.cleanup() }
    let actor = WorkoutInboxProcessor(store: f.store, scheduler: Watch())
    func lift(_ day: String) -> TrainingSlot {
        .init(programID: f.program.id, day: day, time: "18:00", timeZone: f.program.timeZone, title: "Lift",
              activity: "strength_training", exercises: [.init(name: "Row")])
    }
    let anchor = lift("2027-03-11"), later = lift("2027-03-13")
    let pin = lift("2027-03-12"), skip = lift("2027-03-14"), fixed = f.run("2027-03-14")
    try await actor.save([.program(f.program), .put(anchor), .put(later), .put(skip), .put(fixed)], baseRevision: 0, now: f.now)
    try await actor.save([.put(pin)], baseRevision: 1, pinNew: true, now: f.now)
    try await actor.save([.skip(anchor.id), .skip(skip.id)], baseRevision: 2, now: f.now)
    let before = try f.router.trainingCalendar()
    #expect(before.entries.first { $0.id == anchor.id }?.status == .skipped)
    #expect(try before.reschedule(anchor.id, to: "2027-03-12", shiftRemaining: false).count == 1)
    #expect(throws: TrainingError.self) { try before.reschedule(anchor.id, to: "2027-05-02", shiftRemaining: true) }
    let actions = try before.reschedule(anchor.id, to: "2027-03-12", shiftRemaining: true)
    #expect(actions.compactMap(\.id) == [anchor.id, later.id])
    try await actor.save(actions, baseRevision: 3, now: f.now)
    let moved = try f.router.trainingCalendar()
    let changed = try #require(moved.entries.first { $0.id == later.id }?.slot)
    #expect(changed.time == "18:00" && changed.timeZone == later.timeZone)
    #expect(changed.day == "2027-03-14")
    let elapsed = try #require(changed.date).timeIntervalSince(try #require(later.date))
    #expect(elapsed == 82_800, "\(later.day) to \(changed.day) in \(changed.timeZone)")
    for protected in [pin, fixed, skip] {
        #expect(moved.entries.first { $0.id == protected.id }?.slot == protected)
    }
    #expect(moved.entries.first { $0.id == skip.id }?.status == .skipped)
    try await actor.revert(baseRevision: moved.revision)
    let undone = try f.router.trainingCalendar()
    #expect(undone.entries.first { $0.id == anchor.id }?.status == .skipped)
    #expect(undone.entries.first { $0.id == later.id }?.slot == later)
}

@Test func finishedLiftBindsOneHealthIdentityWithoutWritingAWorkout() async throws {
    let f = Fixture()
    defer { f.cleanup() }
    let actor = WorkoutInboxProcessor(store: f.store, scheduler: Watch())
    let lift = TrainingSlot(day: "2027-03-08", title: "Upper", activity: "strength_training",
                            exercises: [.init(name: "Row", sets: 1)])
    var other = lift
    other.id = UUID()
    try await actor.save([.put(lift), .put(other)], baseRevision: 0)
    let start = LiftOperation(sessionID: lift.id, revision: 1, action: .start)
    try await actor.performLift(start)
    await #expect(throws: TrainingError.self) {
        try await actor.performLift(.init(sessionID: other.id, revision: 2, action: .start))
    }
    let set = LiftOperation(sessionID: lift.id, revision: 2, action: .record(.init(segments: [.init(count: 6)])))
    try await actor.performLift(set)
    await #expect(throws: TrainingError.self) {
        try await actor.performLift(.init(id: set.id, sessionID: lift.id, revision: 3, action: .skip))
    }
    let finish = LiftOperation(sessionID: lift.id, revision: 3, action: .finish(effort: 6))
    try await actor.performLift(finish)
    try await actor.performLift(finish)
    #expect(try f.store.loadWorkouts().isEmpty)
    let health = WorkoutDeltaRecord(externalUUID: UUID(), activityType: "strength_training", start: f.now,
        end: f.now.addingTimeInterval(1800), durationSeconds: 1800)
    try f.store.saveWorkout(health)
    try await actor.save([.link(lift.id, workoutID: health.id)], baseRevision: 4)
    let linked = try #require(f.router.trainingCalendar().entries.first { $0.id == lift.id })
    #expect(linked.strengthMetadata?.externalUUID == health.externalUUID)
    #expect(linked.lift?.id == start.id)
    await #expect(throws: TrainingError.self) {
        try await actor.save([.link(other.id, workoutID: health.id)], baseRevision: 5)
    }
    try await actor.save([.unlink(lift.id)], baseRevision: 5)
    try await actor.performLift(set)
    let saved = try #require(f.router.trainingCalendar().entries.first { $0.id == lift.id })
    #expect(saved.status == .completed && saved.workoutID == nil)
    #expect(saved.lift?.rows.count == 1)
    #expect(try f.store.loadWorkouts().count == 1)
}

@Test func reviewedAmendmentCommitsOnlyOneCopyAndReplaysAsRevised() async throws {
    let f = Fixture()
    defer { f.cleanup() }
    let actor = WorkoutInboxProcessor(store: f.store, scheduler: Watch())
    let fixed = f.run("2027-03-13")
    try await actor.save([.program(f.program), .put(fixed)], baseRevision: 0, pinNew: true, now: f.now)
    let lift = TrainingSlot(programID: f.program.id, day: "2027-03-11", timeZone: fixed.timeZone,
        title: "Upper", activity: "strength_training", exercises: [.init(name: "Press", minReps: 10)])
    let run = f.run("2027-03-14")
    let request = TrainingBatch(id: UUID(), baseRevision: 1, actions: [.put(lift, repeatWeeks: 3), .put(run)])
    let digest = try f.router.trainingPreview(request, agentID: "trainer").digest
    _ = try await f.router.submitTraining(request, digest: digest, agentID: "trainer")
    let original = try #require(f.router.trainingRequests().first)
    let current = try f.router.trainingCalendar()
    var draft = try TrainingProposal(original, in: current)
    let second = try #require(draft.proposed.values.first { $0.day == "2027-03-18" })
    var edited = second
    edited.exercises[0].minReps = 9
    edited.exercises[0].maxReps = 9
    try draft.replaceTarget(edited, in: current)
    var redirected = edited
    redirected.day = "2027-03-19"
    #expect(throws: TrainingError.self) { try draft.replaceTarget(redirected, in: current) }
    #expect(throws: TrainingError.self) { try draft.replaceTarget(fixed, in: current) }
    #expect(try f.router.trainingCalendar() == current)
    #expect(try f.router.trainingRequests() == [original])
    try await actor.approve(draft, now: f.now)
    let saved = try f.router.trainingCalendar()
    #expect(saved.revision == 2 && saved.canUndo)
    #expect(saved.entries.first { $0.id == second.id }?.slot == edited)
    #expect(saved.entries.filter(\.pinned).map(\.id) == [fixed.id, second.id])
    #expect(saved.entries.filter { $0.slot.seriesID == lift.id }.map { $0.slot.exercises[0].minReps } == [10, 9, 10])
    #expect(saved.entries.first { $0.id == fixed.id }?.slot == fixed)
    #expect(saved.entries.allSatisfy { $0.lift == nil })
    let receipt = try await f.router.submitTraining(request, digest: digest, agentID: "trainer")
    #expect(receipt.status == "revised" && receipt.digest == digest)
    #expect(receipt.appliedDigest != nil && receipt.appliedDigest != digest)
    #expect(try f.router.trainingRequests().isEmpty)
    try await actor.revert(baseRevision: 2)
    _ = try await f.router.submitTraining(request, digest: digest, agentID: "trainer")
    let after = try f.router.trainingCalendar()
    #expect(after.entries.filter { $0.status == .planned }.map(\.slot) == [fixed])
    #expect(after.revision == 3 && after.receipts == [receipt])
}

@Test func reviewedRunCannotOverwriteNewerCalendarOrChangeOtherDates() async throws {
    let f = Fixture()
    defer { f.cleanup() }
    let phone = WorkoutInboxProcessor(store: f.store, scheduler: Watch())
    let run = f.run("2027-03-09")
    try await phone.save([.program(f.program), .put(run)], baseRevision: 0, now: f.now)
    let batch = TrainingBatch(id: UUID(), baseRevision: 1, actions: [.move(run.id, day: "2027-03-11", time: nil)])
    let digest = try f.router.trainingPreview(batch, agentID: "coach").digest
    _ = try await f.router.submitTraining(batch, digest: digest, agentID: "coach")
    let request = try #require(f.router.trainingRequests().first)
    let snapshot = try f.router.trainingCalendar()
    var draft = try TrainingProposal(request, in: snapshot)
    var moved = try #require(draft.proposed[run.id])
    #expect(moved.day == "2027-03-11")
    moved.goal = .init(goalKind: .timeSeconds, goalValue: 1500)
    try draft.replaceTarget(moved, in: snapshot)
    try await phone.save([.put(run)], baseRevision: 1, now: f.now)
    await #expect(throws: TrainingError.self) { try await phone.approve(draft, now: f.now) }
    let saved = try f.router.trainingCalendar()
    #expect(saved.entries.first?.slot == run && saved.entries.first?.pinned == true)
    #expect(saved.receipts.last?.status == "rejected")
}

@Test func delegationExcludesElapsedTimesAndRequiresReviewForCancellations() async throws {
    let f = Fixture()
    defer { f.cleanup() }
    let actor = WorkoutInboxProcessor(store: f.store, scheduler: Watch())
    let run = f.run("2027-03-08", time: "09:00")
    try await actor.save([.program(f.program), .put(run)], baseRevision: 0, now: f.now)
    let wrong = TrainingGrant(agentID: "coach", programID: f.program.id, throughDay: "2027-03-12",
                              actions: ["put", "move", "cancel"])
    await #expect(throws: TrainingError.self) { try await actor.setGrant(wrong) }
    // A grant from an earlier calendar cannot broaden the current phone's permissions.
    var calendar = try f.router.trainingCalendar()
    calendar.grant = wrong
    for action in [TrainingAction.cancel(run.id), .move(run.id, day: run.day, time: "03:00"),
                   .put(f.run("2027-03-08", time: "02:00"))] {
        let batch = TrainingBatch(id: UUID(), baseRevision: 1, actions: [action])
        #expect(try calendar.applying(batch, agentID: "coach", now: f.now).preview.requiresApproval)
    }
    let eligible = TrainingBatch(id: UUID(), baseRevision: 1, actions: [.move(run.id, day: run.day, time: "10:00")])
    #expect(try !calendar.applying(eligible, agentID: "coach", now: f.now).preview.requiresApproval)
    #expect(try calendar.applying(eligible, agentID: "coach", now: f.now.addingTimeInterval(3.5 * 3600)).preview.requiresApproval)
}

@Test func undoingProgrammeCreationRevokesItsDelegation() async throws {
    let f = Fixture()
    defer { f.cleanup() }
    let actor = WorkoutInboxProcessor(store: f.store, scheduler: Watch())
    try await actor.save([.program(f.program)], baseRevision: 0, now: f.now)
    try await actor.setGrant(.init(agentID: "coach", programID: f.program.id, throughDay: "2027-03-12", actions: ["put"]))
    try await actor.revert(baseRevision: 1)
    #expect(try f.router.trainingCalendar().grant == nil)
    try await actor.save([.program(f.program)], baseRevision: 2, now: f.now)
    let batch = TrainingBatch(id: UUID(), baseRevision: 3, actions: [.put(f.run("2027-03-10"))])
    let calendar = try f.router.trainingCalendar()
    #expect(try calendar.applying(batch, agentID: "coach", now: f.now).preview.requiresApproval)
}

@Test func watchReplaysOfflineWorkThroughThePhoneWriterExactlyOnce() async throws {
    let fixture = Fixture()
    defer { fixture.cleanup() }
    let watch = Watch()
    var wrist = WatchJournal()
    let phone = WorkoutInboxProcessor(store: fixture.store, scheduler: watch, deviceID: UUID())
    let station = GymStation(gym: "East", name: "Pairs", kind: .dumbbell, weights: [20, 25])
    var library = StrengthLibrary()
    library.stations = [station, GymStation(gym: "West", name: "Other", kind: .dumbbell, weights: [10])]
    let picked = try #require(library.search("DB bench", gym: "East", recent: []).first)
    var press = picked.prescription(at: station)
    press.load = 20
    press.warmups = [.init(count: 4, load: 20, restSeconds: 30)]
    let slot = TrainingSlot(day: "2027-03-08", title: "Lift", activity: "strength_training", exercises: [press])
    var fixed = fixture.run("2027-03-09")
    fixed.programID = nil
    try await phone.save([.put(slot), .put(fixed)], baseRevision: 0, library: library, pinNew: true, now: fixture.now)
    let original = try fixture.router.trainingCalendar()
    let command = LiftOperation(sessionID: slot.id, revision: original.revision, action: .prepareWatch(wrist.watchID))
    try await phone.performLift(command, now: fixture.now)
    func offer() throws -> WatchOffer {
        let calendar = try fixture.router.trainingCalendar()
        let entry = try #require(calendar.entries.first { $0.id == slot.id })
        return try #require(WatchOffer(entry, library: calendar.strengthLibrary))
    }
    let invitation = try offer()
    #expect(invitation.library.stations == [station])
    try wrist.accept(invitation)
    var other = WatchJournal()
    #expect(throws: TrainingError.self) { try other.accept(invitation) }
    let reserved = try fixture.router.trainingCalendar()
    for wrong in [LiftAction.start, .discardEmpty, .skip, .undo, .record(.init(segments: [.init(count: 10)]))] {
        await #expect(throws: TrainingError.self) {
            try await phone.performLift(.init(sessionID: slot.id, revision: reserved.revision, action: wrong))
        }
    }
    try wrist.record(.start, at: fixture.now)
    let warm = try #require(wrist.log?.next)
    try wrist.record(.skipSet(warm.id), at: fixture.now)
    let prefix = try #require(wrist.pending)
    let work = try #require(wrist.log?.next)
    let result = SetPerformance(segments: [.init(load: 20, count: 10)], effort: .rir(2))
    try wrist.record(.recordSet(work.id, result), at: fixture.now)
    #expect(throws: TrainingError.self) { try wrist.record(.recordSet(work.id, result)) }
    wrist = try JSONDecoder().decode(WatchJournal.self, from: JSONEncoder().encode(wrist))
    try await phone.receive(prefix)
    try await phone.receive(try #require(wrist.pending))
    let revision = try fixture.router.trainingCalendar().revision
    try await phone.receive(prefix)
    #expect(try fixture.router.trainingCalendar().revision == revision)
    try wrist.accept(try offer())
    #expect(wrist.pending == nil)
    for _ in 0..<2 {
        let next = try #require(wrist.log?.next)
        try wrist.record(.recordSet(next.id, result), at: fixture.now)
    }
    try wrist.record(.finish(effort: 7), at: fixture.now.addingTimeInterval(600))
    let tail = try #require(wrist.pending)
    let gap = WatchBatch(watchID: wrist.watchID, execution: tail.execution, sessionID: slot.id,
                         first: tail.first + 1, events: tail.events)
    await #expect(throws: TrainingError.self) { try await phone.receive(gap) }
    try await phone.receive(tail)
    try await phone.receive(tail)
    try wrist.release(invitation.execution)
    #expect(throws: TrainingError.self) { try wrist.accept(invitation) }
    let metadata = StrengthWorkoutMetadataSeam(externalUUID: invitation.execution)
    let health = WorkoutDeltaRecord(externalUUID: metadata.externalUUID, activityType: "strength_training",
                                    syncIdentifier: metadata.syncIdentifier, start: fixture.now,
                                    end: fixture.now.addingTimeInterval(600), durationSeconds: 600)
    try fixture.store.saveWorkout(health)
    _ = try await phone.processInbox(now: fixture.now)
    let saved = try fixture.router.trainingCalendar()
    let entry = try #require(saved.entries.first { $0.id == slot.id })
    #expect(entry.lift?.rows.count == 4 && entry.lift?.rows.first?.performance == nil)
    #expect(entry.status == .completed && entry.workoutID == metadata.externalUUID)
    #expect(saved.entries.first { $0.id == fixed.id } == original.entries.first { $0.id == fixed.id })
    #expect(saved.suggestion(for: press)?.load != 25)
    #expect(await watch.submitted == [fixed.id])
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
