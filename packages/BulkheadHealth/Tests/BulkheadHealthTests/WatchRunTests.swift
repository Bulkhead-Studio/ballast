// WatchRunTests — Validate run selection, execution recovery and stable identity.
// INVARIANT: Reconnection cannot restart an interrupted Health save.
// WHY: A delayed Watch transfer may repeat a plan after the runner has finished.
import Foundation
import Testing
import HealthKit
@testable import BulkheadHealth

@Test func runWindowIncludesOnlyBoundedOutdoorPrescriptions() throws {
    let now = Date()
    var calendar = TrainingCalendar()
    let today = BulkheadHealthCodec.dayString(from: now)
    let next = BulkheadHealthCodec.dayString(from: Calendar.current.date(byAdding: .day, value: 7, to: now)!)
    let outdoor = TrainingSlot(day: today, title: "Intervals", kind: .custom, warmup: .init(goalKind: .timeSeconds, goalValue: 60),
                               blocks: [.init(iterations: 2, work: .init(goalKind: .distanceMeters, goalValue: 200),
                                              recovery: .init(goalKind: .timeSeconds, goalValue: 30))], notes: "private")
    var completed = TrainingEntry(slot: .init(day: today, title: "Finished"))
    completed.status = .completed
    calendar.entries = [
        TrainingEntry(slot: .init(day: today, title: "Treadmill", indoor: true)),
        TrainingEntry(slot: .init(day: next, title: "Next week")),
        TrainingEntry(slot: .init(day: today, title: "Lift", activity: "strength_training")),
        completed, TrainingEntry(slot: outdoor)
    ]
    let offered = WatchRunPlan.upcoming(in: calendar, now: now)
    #expect(offered.map(\.id) == [outdoor.id])
    #expect(try !String(decoding: JSONEncoder().encode(offered), as: UTF8.self).contains("private"))
    let plan = try #require(offered.first)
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
