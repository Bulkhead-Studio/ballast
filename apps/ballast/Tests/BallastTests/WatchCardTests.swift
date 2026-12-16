// WatchCardTests — The home preview must reflect the actual workout.
// INVARIANT: Pending delivery, untimed sessions and complex changes stay explicit.
// WHY: A compact graphic or summary can otherwise tell a different story from the full review.
import Foundation
import Testing
import BulkheadHealth
@testable import Ballast

@Test func watchCardRequiresConfirmedSchedulingAndDoesNotInventAMidnightTime() throws {
    let slot = TrainingSlot(day: "2027-09-08", timeZone: "UTC", title: "Easy")
    let untimed = try #require(TrainingSession.schedule(entries: [TrainingEntry(slot: slot)], watch: []).first)
    #expect(untimed.cardStatus == "Needs time")
    #expect(untimed.cardDate == slot.day)
    var timed = slot
    timed.time = "09:00"
    let pending = try #require(TrainingSession.schedule(entries: [TrainingEntry(slot: timed)], watch: []).first)
    #expect(pending.cardStatus == "Pending")
    let watch = ScheduledWatchPlanSummary(id: UUID(), displayName: "Intervals", activityType: "running",
                                         scheduledDate: Date(), isComplete: false)
    let scheduled = try #require(TrainingSession.schedule(entries: [], watch: [watch]).first)
    #expect(scheduled.cardStatus == "Scheduled on Watch")
}

@Test func watchCardOnlySummarizesTimeOnlyChanges() {
    let slot = TrainingSlot(day: "2027-09-08", time: "07:00", timeZone: "UTC", title: "Intervals")
    var changed = slot
    #expect(WatchTimeChange(from: slot, to: changed) == nil)
    changed.time = "08:00"
    #expect(WatchTimeChange(from: slot, to: changed)?.times == "07:00 → 08:00")
    changed.day = "2027-09-09"
    #expect(WatchTimeChange(from: slot, to: changed) == nil)
    changed.day = slot.day
    changed.title = "Long run"
    #expect(WatchTimeChange(from: slot, to: changed) == nil)
    let day = Date.now.addingTimeInterval(86_400)
    let local = TrainingSlot(day: BulkheadHealthCodec.dayString(from: day), time: "07:00", title: "Tempo")
    var later = local
    later.time = "08:00"
    #expect(WatchTimeChange(from: local, to: later)?.detail.hasSuffix(TimeZone.current.identifier) == false)
}

@Test func watchCardUsesActualWorkoutKitStepsOrOmitsTheStrip() throws {
    func phases(_ count: Int, recovery: PlannedWorkoutStep?) throws -> [WatchPhase] {
        let workout = PlannedWatchWorkout(kind: .custom, activityType: "running", displayName: "Intervals",
            scheduledFor: Date(), warmup: .init(), blocks: [.init(iterations: count, work: .init(), recovery: recovery)],
            cooldown: .init())
        return WatchPhase.preview(try WorkoutPlanBuilder.buildWorkoutPlan(from: workout))
    }
    #expect(try phases(2, recovery: .init()) == [.easy, .work, .recovery, .work, .recovery, .easy])
    #expect(try phases(2, recovery: nil) == [.easy, .work, .work, .easy])
    #expect(try phases(30, recovery: .init()).isEmpty)
}
