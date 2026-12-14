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

@MainActor @Test func trainSessionMergesBackoffPrescriptionAndBuildsCardioWorkoutKitPlan() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let state = BallastAppState(resolved: (directory, false))

    var benchTop = try #require(StrengthLibrary().variant("bench.bar")?.prescription())
    benchTop.sets = 3
    benchTop.load = 90
    benchTop.warmups = [WarmupSet(count: 8, load: 20), WarmupSet(count: 5, load: 60)]
    var benchBackoff = try #require(StrengthLibrary().variant("bench.bar")?.prescription())
    benchBackoff.sets = 1
    benchBackoff.minReps = 10
    benchBackoff.maxReps = 10
    benchBackoff.load = 60

    let strengthSlot = TrainingSlot(
        day: "2026-12-14",
        title: "U2 — Bench",
        activity: "strength_training",
        exercises: [benchTop, benchBackoff]
    )
    let merged = MergedStrengthExercise.group(strengthSlot.exercises)
    #expect(merged.count == 1)
    #expect(merged[0].totalWorkingSets == 4)
    #expect(merged[0].blocks.count == 2)
    #expect(merged[0].blocks[1].isBackoff == true)
    #expect(strengthSlot.trainSummary == "1 exercise")

    let runSlot = TrainingSlot(
        day: "2026-12-14",
        time: "07:30",
        title: "Zone 2 Run",
        activity: "running",
        kind: .singleGoal,
        goal: PlannedWorkoutStep(goalKind: .timeSeconds, goalValue: 2400)
    )
    #expect(state.workoutPlan(for: runSlot) != nil)
    #expect(state.workoutPlan(for: strengthSlot) == nil)
}

@MainActor @Test func hevyCachedWorkoutsFeedWeeklyMuscleVolumeAndCleanHistoryDelete() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = CoordinatedContainerFileStore(rootURL: directory)

    let now = Date()
    let hkID = UUID()
    try store.saveWorkout(WorkoutDeltaRecord(
        externalUUID: hkID,
        activityType: "strength_training",
        start: now.addingTimeInterval(-3600),
        end: now.addingTimeInterval(-600),
        durationSeconds: 3000,
        sourceName: "Hevy"
    ))
    try store.saveHevyWorkout(HevyWorkoutRecord(
        id: "hevy-ui-1",
        title: "Upper Bench",
        startTime: now.addingTimeInterval(-3600),
        endTime: now.addingTimeInterval(-600),
        exercises: [
            HevyLoggedExercise(
                index: 0,
                title: "Bench Press (Barbell)",
                exerciseTemplateId: "tpl-bench",
                sets: [
                    HevyLoggedSet(index: 0, type: .warmup, weightKg: 40, reps: 8),
                    HevyLoggedSet(index: 1, type: .normal, weightKg: 90, reps: 6, rpe: 8.0),
                    HevyLoggedSet(index: 2, type: .normal, weightKg: 90, reps: 6, rpe: 8.5)
                ]
            )
        ],
        linkedHealthWorkoutID: hkID
    ))

    let state = BallastAppState(resolved: (directory, false))
    await state.loadCachedHevyData()
    #expect(state.hevyWorkouts.count == 1)
    #expect(state.hevyWorkout(forHealthID: hkID)?.id == "hevy-ui-1")
    #expect(state.weeklyMuscleVolume(days: 7).totalPerformedSets == 2)

    await state.deleteWorkoutFromBallast(healthWorkoutID: hkID, hevyWorkoutID: "hevy-ui-1")
    #expect(state.hevyWorkouts.isEmpty)
    #expect(try store.loadHevyWorkout(id: "hevy-ui-1") == nil)
}

@MainActor @Test func hevyReconcilePreservesLinkedSessionAcrossOverlapResyncAndPrioritizesRoutineMatch() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = CoordinatedContainerFileStore(rootURL: directory)

    let completedSlotID = UUID()
    let backstopSlotID = UUID()
    let plannedSlotA = UUID()
    let plannedSlotB = UUID()
    let oldHKID = UUID()
    let backstopHKID = UUID()
    let startOld = BulkheadHealthCodec.parseISO8601("2026-01-10T10:00:00Z")!
    let startBackstop = BulkheadHealthCodec.parseISO8601("2026-02-12T10:00:00Z")!
    let startDay = BulkheadHealthCodec.parseISO8601("2026-12-14T10:00:00Z")!
    let oldDay = BulkheadHealthCodec.dayString(from: startOld)
    let backstopDay = BulkheadHealthCodec.dayString(from: startBackstop)
    let targetDay = BulkheadHealthCodec.dayString(from: startDay)

    try store.saveWorkout(WorkoutDeltaRecord(
        externalUUID: oldHKID,
        activityType: "strength_training",
        start: startOld,
        end: startOld.addingTimeInterval(2400),
        durationSeconds: 2400,
        sourceName: "Hevy"
    ))
    try store.saveWorkout(WorkoutDeltaRecord(
        externalUUID: backstopHKID,
        activityType: "strength_training",
        start: startBackstop,
        end: startBackstop.addingTimeInterval(2400),
        durationSeconds: 2400,
        sourceName: "Hevy"
    ))

    let state = BallastAppState(resolved: (directory, false))
    let bench = StrengthExercise(name: "Bench Press")
    let oldSlot = TrainingSlot(id: completedSlotID, day: oldDay, title: "Old Bench", activity: "strength_training", exercises: [bench])
    let backstopSlot = TrainingSlot(id: backstopSlotID, day: backstopDay, title: "Backstop Bench", activity: "strength_training", exercises: [bench])
    let slotA = TrainingSlot(id: plannedSlotA, day: targetDay, order: 0, title: "Session A", activity: "strength_training", exercises: [bench])
    let slotB = TrainingSlot(id: plannedSlotB, day: targetDay, order: 1, title: "Session B", activity: "strength_training", exercises: [bench])

    try await state.saveTraining([
        .put(oldSlot),
        .put(backstopSlot),
        .put(slotA),
        .put(slotB)
    ], baseRevision: state.training.revision)
    try await state.saveTraining([
        .link(completedSlotID, workoutID: oldHKID),
        .link(backstopSlotID, workoutID: backstopHKID)
    ], baseRevision: state.training.revision)
    let entries = state.training.entries

    // Cached workout (>180d old) already linked to completedSlotID & oldHKID; Hevy API re-sends it with nil links.
    let cachedOld = HevyWorkoutRecord(
        id: "hevy-old",
        title: "Old Bench",
        startTime: startOld,
        endTime: startOld.addingTimeInterval(2400),
        exercises: [],
        linkedHealthWorkoutID: oldHKID,
        linkedSessionID: completedSlotID
    )
    let incomingOverlap = HevyWorkoutRecord(
        id: "hevy-old",
        title: "Old Bench (Edited)",
        startTime: startOld,
        endTime: startOld.addingTimeInterval(2400),
        exercises: []
    )
    // Cached workout with linkedHealthWorkoutID but nil linkedSessionID exercises entryByWorkoutID backstop.
    let cachedBackstop = HevyWorkoutRecord(
        id: "hevy-backstop",
        title: "Backstop Bench",
        startTime: startBackstop,
        endTime: startBackstop.addingTimeInterval(2400),
        exercises: [],
        linkedHealthWorkoutID: backstopHKID,
        linkedSessionID: nil
    )
    // Two same-day workouts: earlier one has NO routineId, later one matches plannedSlotB via routineId.
    let noRoutine = HevyWorkoutRecord(
        id: "hevy-a",
        title: "Ad-hoc Lift",
        startTime: startDay,
        endTime: startDay.addingTimeInterval(1800),
        exercises: []
    )
    let exactRoutine = HevyWorkoutRecord(
        id: "hevy-b",
        title: "Session B",
        startTime: startDay.addingTimeInterval(3600),
        endTime: startDay.addingTimeInterval(5400),
        routineId: "rtn-b",
        exercises: []
    )

    let merged = BallastAppState.reconcileHevyWorkouts(
        existing: [cachedOld, cachedBackstop],
        upserted: [incomingOverlap, noRoutine, exactRoutine],
        deletedIDs: [],
        healthWorkouts: [],
        entries: entries,
        routineIDBySlot: [plannedSlotB.uuidString: "rtn-b"]
    )
    let byID = Dictionary(uniqueKeysWithValues: merged.records.map { ($0.id, $0) })
    #expect(byID["hevy-old"]?.linkedSessionID == completedSlotID)
    #expect(byID["hevy-old"]?.linkedHealthWorkoutID == oldHKID)
    #expect(byID["hevy-old"]?.title == "Old Bench (Edited)")
    #expect(byID["hevy-backstop"]?.linkedSessionID == backstopSlotID)
    #expect(merged.dirtyIDs.contains("hevy-backstop"))
    #expect(byID["hevy-b"]?.linkedSessionID == plannedSlotB)
    #expect(byID["hevy-a"]?.linkedSessionID == plannedSlotA)
}
