// WatchRunTests — Validate cardio plan selection, execution recovery, and lift rest adjustment.
// INVARIANT: Reconnection cannot restart an interrupted Health save or stall interval advancement.
// WHY: HealthDeltaSyncEngine still reconciles legacy WatchRunPlan metadata and LiftRecord rest actions.
import Foundation
import Testing
import HealthKit
@testable import BulkheadHealth

@Test func runWindowIncludesBoundedIndoorAndMultiSportCardioPrescriptions() throws {
    let now = Date()
    var calendar = TrainingCalendar()
    let today = BulkheadHealthCodec.dayString(from: now)
    let next = BulkheadHealthCodec.dayString(from: Calendar.current.date(byAdding: .day, value: 7, to: now)!)
    let outdoor = TrainingSlot(
        day: today, title: "Intervals", kind: .custom,
        warmup: .init(goalKind: .timeSeconds, goalValue: 60),
        blocks: [.init(
            iterations: 2,
            work: .init(goalKind: .distanceMeters, goalValue: 200, alertKind: .paceRangeSecondsPerKm, alertMin: 270, alertMax: 290),
            recovery: .init(goalKind: .timeSeconds, goalValue: 30)
        )],
        notes: "private"
    )
    let treadmill = TrainingSlot(
        day: today, title: "Treadmill Z2", activity: "running", indoor: true,
        goal: .init(goalKind: .timeSeconds, goalValue: 1500, alertKind: .heartRateZone, alertMin: 2)
    )
    let ride = TrainingSlot(
        day: today, title: "Zone 2 Ride", activity: "cycling", indoor: false,
        goal: .init(goalKind: .timeSeconds, goalValue: 2400, alertKind: .powerRangeWatts, alertMin: 180, alertMax: 220)
    )
    var completed = TrainingEntry(slot: .init(day: today, title: "Finished"))
    completed.status = .completed
    calendar.entries = [
        TrainingEntry(slot: treadmill),
        TrainingEntry(slot: ride),
        TrainingEntry(slot: .init(day: next, title: "Next week")),
        TrainingEntry(slot: .init(day: today, title: "Lift", activity: "strength_training")),
        completed,
        TrainingEntry(slot: outdoor)
    ]

    let offered = WatchRunPlan.upcoming(in: calendar, now: now)
    #expect(Set(offered.map(\.id)) == Set([outdoor.id, treadmill.id, ride.id]))
    #expect(try !String(decoding: JSONEncoder().encode(offered), as: UTF8.self).contains("private"))

    let treadmillPlan = try #require(offered.first { $0.id == treadmill.id })
    #expect(treadmillPlan.isIndoor && treadmillPlan.resolvedActivity == "running")
    #expect(treadmillPlan.shortSummary == "25 min · Z2")

    let ridePlan = try #require(offered.first { $0.id == ride.id })
    #expect(ridePlan.resolvedActivity == "cycling" && !ridePlan.isIndoor)

    let plan = try #require(offered.first { $0.id == outdoor.id })
    #expect(plan.steps.count == 5)
    var run = WatchRunRecord(plan: plan)
    let beforeWarmup = !run.advance(seconds: 59, metres: 210)
    #expect(beforeWarmup)
    let warmupDone = run.advance(seconds: 60, metres: 215)
    #expect(warmupDone)
    let beforeDistance = !run.advance(seconds: 90, metres: 414)
    #expect(beforeDistance)
    let distanceDone = run.advance(seconds: 94, metres: 415)
    #expect(distanceDone)
    #expect(run.index == 2)
    #expect(run.nextStep != nil)
    let stored = try JSONDecoder().decode(WatchRunRecord.self, from: JSONEncoder().encode(run))
    #expect(stored.id == run.id)
    #expect(stored.index == 2)
    #expect(WatchRunPlan.planID(metadata: run.metadata) == outdoor.id)
    var alien = run.metadata
    alien[HKMetadataKeySyncIdentifier] = "another-app"
    #expect(WatchRunPlan.planID(metadata: alien) == nil)
}

@Test func interruptedRunSaveNeverStartsAnotherFinish() throws {
    var run = WatchRunRecord(plan: nil)
    #expect(WatchRunPlan.planID(metadata: run.metadata) == nil)
    #expect(run.matches(metadata: run.metadata))
    #expect(!run.matches(metadata: WatchRunRecord(plan: nil).metadata))
    let noTarget = !run.advance(seconds: 100, metres: 450)
    #expect(noTarget)
    let firstFinish = run.beginFinish()
    #expect(firstFinish)
    let blockedDuplicate = !run.beginFinish()
    #expect(blockedDuplicate)
    var restored = try JSONDecoder().decode(WatchRunRecord.self, from: JSONEncoder().encode(run))
    #expect(restored.saving)
    let blockedReplay = !restored.beginFinish()
    #expect(blockedReplay)
    #expect(!restored.matches(metadata: [:]))

    // Energy goal advancement and backward-compatible decoding without startKcal.
    let kcalSlot = TrainingSlot(
        day: BulkheadHealthCodec.dayString(from: Date()),
        title: "Calorie Burn",
        goal: .init(goalKind: .energyKcal, goalValue: 200)
    )
    let kcalPlan = try #require(WatchRunPlan.plan(for: kcalSlot))
    var kcalRun = WatchRunRecord(plan: kcalPlan)
    let kcalBefore = !kcalRun.advance(seconds: 600, metres: 1500, activeKcal: 199)
    #expect(kcalBefore)
    let kcalDone = kcalRun.advance(seconds: 610, metres: 1520, activeKcal: 205)
    #expect(kcalDone)
    #expect(kcalRun.current == nil)

    // WatchRunRecord.advance never stalls time/manual transitions when activeKcal is 0 after prior kcal.
    let multi = TrainingSlot(
        day: BulkheadHealthCodec.dayString(from: Date()), title: "Intervals", kind: .custom,
        warmup: .init(goalKind: .timeSeconds, goalValue: 60),
        blocks: [.init(iterations: 1, work: .init(goalKind: .timeSeconds, goalValue: 60), recovery: .init(goalKind: .open))]
    )
    let multiPlan = try #require(WatchRunPlan.plan(for: multi))
    var multiRun = WatchRunRecord(plan: multiPlan)
    let step0Done = multiRun.advance(seconds: 60, metres: 200, activeKcal: 55)
    #expect(step0Done && multiRun.index == 1)
    let step1Done = multiRun.advance(seconds: 120, metres: 420, activeKcal: 0)
    #expect(step1Done && multiRun.index == 2)
    let manualDone = multiRun.advance(seconds: 125, metres: 430, activeKcal: 0, manual: true)
    #expect(manualDone && multiRun.current == nil)
}

@Test func watchRunPlanHonoursCalendarBoundsAndAvoidsUnboundedExpansion() {
    let today = BulkheadHealthCodec.dayString(from: Date())
    var schedule = TrainingCalendar()
    schedule.entries = (0..<500).map { TrainingEntry(slot: .init(day: today, title: "Run \($0)")) }
    var large = TrainingSlot(day: today, title: "Too many", kind: .custom)
    large.blocks = [.init(iterations: .max, work: .init(goalKind: .distanceMeters, goalValue: 200))]
    schedule.entries.insert(TrainingEntry(slot: large), at: 0)
    let plans = WatchRunPlan.upcoming(in: schedule)
    #expect(plans.count == 7)
    #expect(!plans.contains(where: { $0.id == large.id }))
}

@Test func adjustRestActionNudgesAndEndsRestOnPhone() throws {
    let today = BulkheadHealthCodec.dayString(from: Date())
    var ex = try #require(StrengthLibrary().variant("bench.bar")?.prescription())
    ex.sets = 3
    ex.minReps = 8
    ex.maxReps = 8
    ex.load = 100
    ex.unit = "kg"
    ex.restSeconds = 90
    let slot = TrainingSlot(day: today, title: "Upper", activity: "strength_training", exercises: [ex])
    var calendar = TrainingCalendar()
    calendar.entries = [TrainingEntry(slot: slot)]

    let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    func apply(_ action: LiftAction, at time: Date) throws {
        try calendar.performLift(.init(sessionID: slot.id, revision: calendar.revision, action: action), now: time)
    }

    try apply(.start, at: t0)
    let target = try #require(calendar.entries[0].lift?.next)
    try apply(.recordSet(target.id, SetPerformance(segments: [.init(load: 100, count: 8)])), at: t0)
    #expect(calendar.entries[0].lift?.restUntil == t0.addingTimeInterval(90))

    try apply(.adjustRest(seconds: 15), at: t0.addingTimeInterval(10))
    #expect(calendar.entries[0].lift?.restUntil == t0.addingTimeInterval(105))

    try apply(.adjustRest(seconds: -15), at: t0.addingTimeInterval(20))
    #expect(calendar.entries[0].lift?.restUntil == t0.addingTimeInterval(90))

    // Out-of-range delta throws cleanly instead of mutating calendar/revision.
    #expect(throws: Error.self) {
        try apply(.adjustRest(seconds: 900), at: t0.addingTimeInterval(25))
    }

    // Nudging past remaining time cleanly ends rest.
    try apply(.adjustRest(seconds: -120), at: t0.addingTimeInterval(30))
    #expect(calendar.entries[0].lift?.restUntil == nil)

    // Adjusting when no rest is active throws cleanly.
    #expect(throws: Error.self) {
        try apply(.adjustRest(seconds: 15), at: t0.addingTimeInterval(35))
    }
}
