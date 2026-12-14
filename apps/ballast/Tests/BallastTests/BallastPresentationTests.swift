// BallastPresentationTests — User-visible destinations, daily disclosure and training order.
// INVARIANT: Watch scheduling cannot create a second row for the same occurrence.
// WHY: These checks run against public inputs without a paired Watch or personal Health records.

import Foundation
import Testing
import BulkheadHealth
@testable import Ballast

@Test func existingLinksOpenTheCuratedDestinations() throws {
    #expect(BallastTab.allCases == [.today, .train, .weight, .biology, .nutrition])
    for (tokens, route): ([String], BallastRoute) in [
        (["cockpit", "today", "", "unknown"], .tab(.today)),
        (["train", "watch", "plans", "/TRAIN"], .tab(.train)),
        (["scale", "weight"], .tab(.weight)),
        (["journal", "habits", "healthspan", "trends", "biology", "conditions"], .tab(.biology)),
        (["settings", "scopes", "ballast-mcp"], .settings),
        (["sync"], .sync)
    ] {
        for token in tokens {
            let url = try #require(URL(string: "ballast://\(token)"))
            #expect(BallastRoute(url) == route)
        }
    }
    let external = try #require(URL(string: "https://example.com"))
    #expect(BallastRoute(external) == nil)
}

@MainActor @Test func disabledWeightNeverLeavesAnInvisibleTabSelected() async throws {
    let state = BallastAppState()
    let link = try #require(URL(string: "ballast://weight"))
    await state.handleDeepLink(link)
    // Scale starts off in default BallastFeatures; deep link falls back to Today.
    #expect(state.selectedTab == .today)
    await state.handleDeepLink(try #require(URL(string: "ballast://plans")))
    await state.handleDeepLink(try #require(URL(string: "ballast://settings")))
    #expect(state.sheet == .settings)
    #expect(state.selectedTab == .train)
}

@Test func preferredProgramChoosesPopulatedActiveProgramOverEmptyPlaceholder() {
    let empty = TrainingProgram(name: "Test", startDay: "2026-12-12", timeZone: "UTC", weeks: 8)
    let active = TrainingProgram(name: "Upper/Lower + Z2 & Sprints", startDay: "2026-12-13", timeZone: "UTC", weeks: 4)
    let slot = TrainingSlot(programID: active.id, day: "2026-12-13", timeZone: "UTC", title: "L1", activity: "strength_training",
                            exercises: [StrengthExercise(name: "Deadlift")])
    let picked = TrainView.preferredProgram(in: [empty, active], entries: [TrainingEntry(slot: slot)], on: "2026-12-13")
    #expect(picked?.id == active.id)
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

@Test func onlyUnusualVitalsExpandAndMissingReadingsAreNeverGreen() {
    let checks = [BiomarkerRangeStatus.inRange, .cycleExpected, .depressed, .elevated].map {
        BiomarkerCheck(metric: $0.rawValue, value: 1, unit: "", status: $0, note: "")
    }
    let report = HealthMonitorReport(status: .alert, outOfRangeCount: 2, checks: checks, headline: "")
    #expect(report.flaggedChecks.map(\.status) == [.depressed, .elevated])
    let empty = HealthMonitorReport(status: .nominal, outOfRangeCount: 0, headline: "")
    #expect(empty.vitalsTitle == "No vitals recorded")
    let nominal = HealthMonitorReport(status: .nominal, outOfRangeCount: 0, checks: Array(checks.prefix(2)), headline: "")
    #expect(nominal.flaggedChecks.isEmpty)
    #expect(nominal.vitalsTitle == "2 of 2 in range")
}

@MainActor @Test func aHabitAloneDoesNotReplaceHealthOnboardingWithAnEstimatedScore() {
    let state = BallastAppState()
    let day = "2026-12-12"
    state.cockpit = BallastPhysiologyEngine().evaluateCockpit(
        targetDay: day, dailySummaries: [], workouts: [],
        journalEntries: [JournalEntry(day: day, tags: [JournalTagEntry(tag: "travel")])]
    )
    #expect(state.cockpit?.timeline.first?.kind == .journal)
    #expect(!state.hasDailyData)
}

@Test func theNextSessionCanBeLaterOnTheSameDay() throws {
    let start = Calendar.current.startOfDay(for: Date())
    let evening = start.addingTimeInterval(18 * 3600)
    let plans = [7, 19, 31].map { hour in
        PlannedWatchWorkout(activityType: hour == 19 ? "strength_training" : "running",
                            displayName: "Workout \(hour)", scheduledFor: start.addingTimeInterval(Double(hour * 3600)))
    }
    let schedule = TrainingSession.schedule(entries: plans.map { TrainingEntry(slot: TrainingSlot(watchPlan: $0)) }, watch: [])
    #expect(schedule.first(where: { $0.isUpcoming(at: evening) })?.slot?.id == plans[1].id)
    #expect(schedule.first(where: { $0.isUpcoming(at: evening.addingTimeInterval(7200)) })?.slot?.id == plans[2].id)
}

@MainActor @Test func optionalCaptureFeaturesStartDisabled() {
    let state = BallastAppState()
    let day = "2026-12-12"
    state.cockpit = BallastPhysiologyEngine().evaluateCockpit(
        targetDay: day, dailySummaries: [DailyHealthSummary(day: day, sleep: SleepSummary(totalHours: 7))],
        workouts: []
    )
    #expect(!state.showsBody && !state.showsNutrition)
    let points = BallastFeatures(recovery: false, strength: false, running: false, nutrition: .points)
    #expect(points.tabs() == [.nutrition])
    #expect(!points.usesHealthSummary)
    #expect(BallastHealthKitPermissions.readTypes(for: points).isEmpty)
    #expect(BallastFeatures(recovery: false, strength: false, running: true).tabs() == [.train])
    #expect(BallastFeatures(recovery: true, strength: true, running: true, scale: true, nutrition: .points).tabs() == [.today, .train, .weight, .biology, .nutrition])
}

@Test func timedRunsPrecedeFlexibleSlotsAndRespectManualOrder() {
    let first = TrainingSlot(day:"2027-03-08",time:"07:00",order:1,title:"Run")
    let lift = TrainingSlot(day:first.day,title:"Lift",activity:"strength_training",exercises:[StrengthExercise(name:"Row")])
    let second = TrainingSlot(day:first.day,time:"07:00",order:2,title:"Second")
    let sessions = TrainingSession.schedule(entries:[lift,second,first].map { TrainingEntry(slot:$0) },watch:[])
    #expect(sessions.map(\.title) == ["Run","Second","Lift"])
}

@MainActor @Test func historicalWorkoutsDoNotHideTodaysConnectionAction() throws {
    let state = BallastAppState()
    let start = try #require(BulkheadHealthCodec.date(fromDayString: "2026-12-08"))
    let workout = WorkoutDeltaRecord(externalUUID: UUID(), activityType: "running",
                                     start: start, end: start.addingTimeInterval(1800), durationSeconds: 1800)
    state.recentWorkouts = [workout]
    let engine = BallastPhysiologyEngine()
    state.cockpit = engine.evaluateCockpit(targetDay: "2026-12-12", dailySummaries: [], workouts: [workout])
    #expect(!state.hasDailyData)
    state.cockpit = engine.evaluateCockpit(targetDay: "2026-12-08", dailySummaries: [], workouts: [workout])
    #expect(state.hasDailyData)
}

@Test func emptyTodayOffersConsentOnlyWhenHealthKitNeedsARequest() {
    func view(_ setup: HealthSetup?, syncing: Bool = false, locked: Bool = false, error: String? = nil) -> HealthPlaceholderState {
        .init(setup: setup, syncing: syncing, waitingForUnlock: locked, error: error)
    }
    #expect(view(nil) == .loading)
    #expect(view(.firstRequest) == .connect)
    #expect(view(.firstRequest, syncing: true) == .syncing)
    #expect(view(.reviewChanges) == .review)
    #expect(view(.reviewed) == .empty)
    #expect(view(.reviewed, syncing: true) == .syncing)
    #expect(view(.reviewed, locked: true, error: "Locked") == .locked)
    #expect(view(.locked) == .locked)
    #expect(view(.reviewed, error: "Could not read") == .failure("Could not read"))
    #expect(view(.unavailable) != .connect)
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

@MainActor @Test func aCancelledWindowChangeCanBeRetriedWithTheSamePeriod() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let state = BallastAppState(resolved: (directory, false))
    await state.reloadTrends(days: 30)
    #expect(state.trendsReport?.daysRequested == 30)
    let switching = Task { await state.reloadTrends(days: 60) }
    switching.cancel()
    await switching.value
    await state.reloadTrends(days: 60)
    #expect(state.trendsReport?.daysRequested == 60)
}

@MainActor @Test func liftTableKeepsSlotStableIdentityAndRenumbersWorkingSetsAroundWarmups() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let state = BallastAppState(resolved: (directory, false))
    var squat = try #require(StrengthLibrary().variant("squat.back")?.prescription())
    squat.sets = 3
    squat.load = 100
    let slot = TrainingSlot(day: "2026-12-13", title: "Legs", activity: "strength_training", exercises: [squat])
    try await state.saveTraining([.put(slot)], baseRevision: state.training.revision)
    try await state.performLift(.init(sessionID: slot.id, revision: state.training.revision, action: .start))
    let firstTarget = try #require(state.training.entries.first(where: { $0.id == slot.id })?.lift?.remaining.first)
    try await state.performLift(.init(sessionID: slot.id, revision: state.training.revision, action: .setKind(firstTarget.id, .warmup)))

    let beforeLog = try #require(state.training.entries.first(where: { $0.id == slot.id })?.lift)
    let blocksBefore = LiftBlock.make(beforeLog, remaining: beforeLog.remaining)
    let linesBefore = try #require(blocksBefore.first?.lines)
    #expect(linesBefore.map(\.setKind) == [.warmup, .normal, .normal])
    #expect(linesBefore[1].displayNumber == 1)
    #expect(linesBefore[2].displayNumber == 2)
    let firstAnchorBefore = linesBefore[0].id

    // Logging the warmup set keeps the exact same SwiftUI slot identity (zero row teardown/flash).
    try await state.performLift(.init(sessionID: slot.id, revision: state.training.revision, action: .recordSet(firstTarget.id, .init(segments: [.init(load: 60, count: 8)], kind: .warmup))))
    let afterLog = try #require(state.training.entries.first(where: { $0.id == slot.id })?.lift)
    let blocksAfter = LiftBlock.make(afterLog, remaining: afterLog.remaining)
    let linesAfter = try #require(blocksAfter.first?.lines)
    #expect(linesAfter[0].id == firstAnchorBefore)
    #expect(linesAfter[0].title == "Warm-up 1")
    #expect(linesAfter[1].displayNumber == 1)
    #expect(linesAfter[2].displayNumber == 2)

    // Marking a second set as warm-up produces sequential warm-up ordinals ("Warm-up 2") matching display(for:).
    let secondTarget = try #require(afterLog.remaining.first)
    try await state.performLift(.init(sessionID: slot.id, revision: state.training.revision, action: .setKind(secondTarget.id, .warmup)))
    let twoWarmups = try #require(state.training.entries.first(where: { $0.id == slot.id })?.lift)
    let linesTwo = try #require(LiftBlock.make(twoWarmups, remaining: twoWarmups.remaining).first?.lines)
    #expect(linesTwo[0].title == "Warm-up 1")
    #expect(linesTwo[1].title == "Warm-up 2")
    #expect(linesTwo[2].title == "Set 1")
}

@MainActor @Test func phoneLiveLiftAndMirrorPacketRoundTripForWatchCompanion() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let state = BallastAppState(resolved: (directory, false))
    var deadlift = try #require(StrengthLibrary().variant("hinge.deadlift")?.prescription())
    deadlift.sets = 2
    deadlift.load = 120
    deadlift.restSeconds = 90
    let slot = TrainingSlot(day: "2026-12-13", title: "L1 — Deadlift", activity: "strength_training", exercises: [deadlift])
    try await state.saveTraining([.put(slot)], baseRevision: state.training.revision)
    try await state.performLift(.init(sessionID: slot.id, revision: state.training.revision, action: .startWithHealth))
    let nextTarget = try #require(state.training.entries.first(where: { $0.id == slot.id })?.lift?.remaining.first)
    try await state.performLift(.init(sessionID: slot.id, revision: state.training.revision, action: .setKind(nextTarget.id, .failure)))

    let entry = try #require(state.training.entries.first(where: { $0.id == slot.id }))
    let live = try #require(PhoneLiveLift.make(from: entry, library: state.training.strengthLibrary))
    #expect(live.title == "L1 — Deadlift")
    #expect(live.recordsHealth)
    #expect(live.loggedSets == 0 && live.totalSets == 2)
    #expect(live.setKind == .failure)
    #expect(live.targetID == nextTarget.id)
    #expect(live.load == 120)
    #expect(live.isBarbell == true)
    #expect(live.isLoaded == true)
    #expect(live.exerciseSetIndex == 1 && live.exerciseSetTotal == 2)

    let encoded = try JSONEncoder().encode(LiftMirrorPacket.snapshot(live))
    let decoded = try JSONDecoder().decode(LiftMirrorPacket.self, from: encoded)
    #expect(decoded == .snapshot(live))

    // Idempotent Watch command packets and bounded endedCompanions round-trip cleanly.
    let commandID = UUID()
    let logPacket = LiftMirrorPacket.logCurrentSet(execution: live.execution, targetID: nextTarget.id, commandID: commandID)
    #expect(try JSONDecoder().decode(LiftMirrorPacket.self, from: JSONEncoder().encode(logPacket)) == logPacket)
    let editedPacket = LiftMirrorPacket.logEditedSet(
        execution: live.execution, targetID: nextTarget.id, load: 122.5, count: 6, commandID: UUID()
    )
    #expect(try JSONDecoder().decode(LiftMirrorPacket.self, from: JSONEncoder().encode(editedPacket)) == editedPacket)
    let nudgePacket = LiftMirrorPacket.adjustRest(
        execution: live.execution, targetID: nextTarget.id, deltaSeconds: 15, commandID: UUID()
    )
    #expect(try JSONDecoder().decode(LiftMirrorPacket.self, from: JSONEncoder().encode(nudgePacket)) == nudgePacket)
    let skipRestPacket = LiftMirrorPacket.skipRest(
        execution: live.execution, targetID: nextTarget.id, commandID: UUID()
    )
    #expect(try JSONDecoder().decode(LiftMirrorPacket.self, from: JSONEncoder().encode(skipRestPacket)) == skipRestPacket)

    let ended = (0..<12).map { i in
        CompanionOutcome(execution: UUID(), finishedAt: Date(timeIntervalSince1970: Double(1_800_000_000 + i)), discarded: i.isMultiple(of: 2))
    }
    let cardioLaunch = WatchCardioLaunch(
        plannedSlotID: UUID(),
        activity: "cycling",
        title: "Zone 2 Ride",
        indoor: false,
        plan: nil
    )
    let cardioPacket = LiftMirrorPacket.cardioLaunch(cardioLaunch)
    #expect(try JSONDecoder().decode(LiftMirrorPacket.self, from: JSONEncoder().encode(cardioPacket)) == cardioPacket)
    let report = PhoneReport(
        offer: nil, released: nil, liveLift: live, endedCompanions: ended, cardioLaunch: cardioLaunch,
        maxHeartRateBPM: 188, restingHeartRateBPM: 51
    )
    #expect(report.endedCompanions?.count == 8)
    let roundTripped = try JSONDecoder().decode(PhoneReport.self, from: JSONEncoder().encode(report))
    #expect(roundTripped.endedCompanions == Array(ended.suffix(8)))
    #expect(roundTripped.cardioLaunch == cardioLaunch)
    #expect(roundTripped.maxHeartRateBPM == 188 && roundTripped.restingHeartRateBPM == 51)

    // Legacy RunMetrics JSON without extended dynamics fields decodes cleanly and formats hour+ clocks.
    let legacyRunJSON = #"{"metres":5000,"seconds":1500,"bpm":148,"speed":3.333,"paused":false}"#
    let decodedMetrics = try JSONDecoder().decode(RunMetrics.self, from: Data(legacyRunJSON.utf8))
    #expect(decodedMetrics.distance == "5.00" && decodedMetrics.hrZone == nil)
    #expect(RunMetrics.durationClock(1500) == "25:00")
    #expect(RunMetrics.durationClock(3852) == "1:04:12")

    // Legacy CompanionOutcome JSON without endedAt decodes cleanly.
    let legacyJSON = #"{"execution":"00000000-0000-4000-8000-000000000001","discarded":true}"#
    let legacyOutcome = try JSONDecoder().decode(CompanionOutcome.self, from: Data(legacyJSON.utf8))
    #expect(legacyOutcome.discarded && legacyOutcome.endedAt == .distantPast)

    // Back-to-back Watch commands enqueued synchronously serialize cleanly without stale revision conflicts.
    let secondTarget = try #require(state.training.entries.first(where: { $0.id == slot.id })?.lift?.remaining.dropFirst().first)
    let log1Task = state.enqueueWatchCompanionPacket(.logEditedSet(
        execution: live.execution, targetID: nextTarget.id, load: 122.5, count: 5, commandID: UUID()
    ))
    await log1Task.value
    let initialRest = try #require(state.training.entries.first(where: { $0.id == slot.id })?.lift?.restUntil)

    state.enqueueWatchCompanionPacket(.adjustRest(
        execution: live.execution, targetID: secondTarget.id, deltaSeconds: 15, commandID: UUID()
    ))
    let secondNudge = state.enqueueWatchCompanionPacket(.adjustRest(
        execution: live.execution, targetID: secondTarget.id, deltaSeconds: 15, commandID: UUID()
    ))
    await secondNudge.value
    let nudgedRest = try #require(state.training.entries.first(where: { $0.id == slot.id })?.lift?.restUntil)
    #expect(abs(nudgedRest.timeIntervalSince(initialRest) - 30.0) < 0.01)

    state.enqueueWatchCompanionPacket(.skipRest(
        execution: live.execution, targetID: secondTarget.id, commandID: UUID()
    ))
    let lastTask = state.enqueueWatchCompanionPacket(.logEditedSet(
        execution: live.execution, targetID: secondTarget.id, load: 125, count: 6, commandID: UUID()
    ))
    await lastTask.value

    let finalLog = try #require(state.training.entries.first(where: { $0.id == slot.id })?.lift)
    #expect(finalLog.rows.count == 2)
    #expect(finalLog.rows[0].performance?.segments.first?.load == 122.5)
    #expect(finalLog.rows[0].performance?.segments.first?.count == 5)
    #expect(finalLog.rows[1].performance?.segments.first?.load == 125)
    #expect(finalLog.rows[1].performance?.segments.first?.count == 6)
    #expect(finalLog.restUntil == nil)
}
