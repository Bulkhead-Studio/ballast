// WatchRunTests — Validate cardio plan selection, execution recovery, HR zones, splits, and target coaching.
// INVARIANT: Reconnection cannot restart an interrupted Health save or emit bogus recovery laps.
// WHY: Ballast Watch records runs and cardio phone-free and reconciles finished workouts via Apple Health.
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

@Test func heartRateZonesFollowKarvonenReserveAndMaxHRFallback() throws {
    // Max 190, Resting 50 -> Reserve 140 -> Z2 is 50+84=134 .. 50+98=148 bpm
    let z2 = try #require(HeartRateZones.evaluate(bpm: 141, maxHeartRateBPM: 190, restingHeartRateBPM: 50))
    #expect(z2.zone == 2)
    #expect(abs(z2.lowerBPM - 134) < 0.01)
    #expect(abs(z2.upperBPM - 148) < 0.01)
    #expect(abs(z2.progressInZone - 0.5) < 0.01)

    let z5 = try #require(HeartRateZones.evaluate(bpm: 180, maxHeartRateBPM: 190, restingHeartRateBPM: 50))
    #expect(z5.zone == 5)

    // Without resting HR -> %MaxHR: Z2 is 60-70% of 200 = 120..140 bpm
    let fallbackZ2 = try #require(HeartRateZones.evaluate(bpm: 130, maxHeartRateBPM: 200, restingHeartRateBPM: nil))
    #expect(fallbackZ2.zone == 2)
    #expect(abs(fallbackZ2.lowerBPM - 120) < 0.01 && abs(fallbackZ2.upperBPM - 140) < 0.01)
    #expect(HeartRateZones.evaluate(bpm: .nan) == nil)
}

@Test func runSplitTrackerAutoLapsManualSegmentsAndSafeRecoverySync() throws {
    var tracker = RunSplitTracker(autoLapMeters: 1000)
    let halfKm = tracker.update(elapsedSeconds: 150, totalMetres: 500, bpm: 144)
    #expect(halfKm == nil)
    let km1Update = tracker.update(elapsedSeconds: 300, totalMetres: 1005, bpm: 148)
    let km1 = try #require(km1Update)
    #expect(km1.index == 1 && !km1.isManual)
    #expect(abs((km1.averageBPM ?? 0) - 146) < 0.01)
    #expect(abs((km1.paceSecondsPerKm ?? 0) - (300 / 1.005)) < 0.5)

    let manualSeg = tracker.markManualSegment(elapsedSeconds: 420, totalMetres: 1405, bpm: 162)
    let seg = try #require(manualSeg)
    #expect(seg.index == 2 && seg.isManual)
    #expect(abs(seg.distanceMeters - 400) < 0.01 && abs(seg.durationSeconds - 120) < 0.01)

    // Recovery mid-run at 3.2 km aligns baseline without emitting a bogus 3.2 km lap.
    var recovered = RunSplitTracker(autoLapMeters: 1000)
    recovered.synchronizeRecovered(elapsedSeconds: 960, totalMetres: 3200)
    let recoveredEarly = recovered.update(elapsedSeconds: 965, totalMetres: 3215, bpm: 150)
    #expect(recoveredEarly == nil)
    #expect(recovered.splits.isEmpty)
    let km4Update = recovered.update(elapsedSeconds: 1200, totalMetres: 4010, bpm: 155)
    let km4 = try #require(km4Update)
    #expect(km4.index == 1 && km4.displayNumber == 4 && abs(km4.distanceMeters - 810) < 0.1)
}

@Test func targetZoneCoachInvertsPaceSignAndDebouncesWristCues() throws {
    var coach = TargetZoneCoach(graceSeconds: 15, driftConfirmSeconds: 8, cooldownSeconds: 25)
    // Pace target: 4:40 (280s/km) to 5:00 (300s/km)
    let step = PlannedWorkoutStep(
        displayName: "Tempo",
        goalKind: .timeSeconds,
        goalValue: 600,
        alertKind: .paceRangeSecondsPerKm,
        alertMin: 280,
        alertMax: 300
    )

    // Running at 5:30/km (speed = 1000/330 m/s) is TOO SLOW -> speedUp, but suppressed during 15s grace period.
    let graceEval = coach.evaluate(
        step: step, stepIndex: 0, elapsedSeconds: 10, stepElapsedSeconds: 10,
        speedMetersPerSecond: 1000.0 / 330.0, bpm: 150, powerWatts: nil, cadenceSPM: nil
    )
    let grace = try #require(graceEval)
    #expect(grace.guidance == .speedUp && !grace.shouldCue && grace.gaugePosition < 0.25)

    // After grace (t=20): begins drift confirmation, still no cue until +8s.
    let driftStartEval = coach.evaluate(
        step: step, stepIndex: 0, elapsedSeconds: 20, stepElapsedSeconds: 20,
        speedMetersPerSecond: 1000.0 / 330.0, bpm: 150, powerWatts: nil, cadenceSPM: nil
    )
    let driftStart = try #require(driftStartEval)
    #expect(!driftStart.shouldCue)

    // Confirmed drift at t=28 -> fires cue once!
    let driftFireEval = coach.evaluate(
        step: step, stepIndex: 0, elapsedSeconds: 28, stepElapsedSeconds: 28,
        speedMetersPerSecond: 1000.0 / 330.0, bpm: 150, powerWatts: nil, cadenceSPM: nil
    )
    let driftFire = try #require(driftFireEval)
    #expect(driftFire.guidance == .speedUp && driftFire.shouldCue)

    // Inside 25s cooldown (t=40) -> suppressed.
    let cooldownEval = coach.evaluate(
        step: step, stepIndex: 0, elapsedSeconds: 40, stepElapsedSeconds: 40,
        speedMetersPerSecond: 1000.0 / 330.0, bpm: 150, powerWatts: nil, cadenceSPM: nil
    )
    let cooldown = try #require(cooldownEval)
    #expect(!cooldown.shouldCue)

    // Running at 4:20/km (260s/km) is TOO FAST -> slowDown, gauge > 0.75.
    let tooFastEval = coach.evaluate(
        step: step, stepIndex: 0, elapsedSeconds: 55, stepElapsedSeconds: 55,
        speedMetersPerSecond: 1000.0 / 260.0, bpm: 165, powerWatts: nil, cadenceSPM: nil
    )
    let tooFast = try #require(tooFastEval)
    #expect(tooFast.guidance == .slowDown && tooFast.gaugePosition > 0.75)

    // Running at 4:50/km (290s/km) is IN ZONE -> inZone, gauge = 0.50.
    let inZoneEval = coach.evaluate(
        step: step, stepIndex: 0, elapsedSeconds: 70, stepElapsedSeconds: 70,
        speedMetersPerSecond: 1000.0 / 290.0, bpm: 158, powerWatts: nil, cadenceSPM: nil
    )
    let inZone = try #require(inZoneEval)
    #expect(inZone.guidance == .inZone && !inZone.shouldCue && abs(inZone.gaugePosition - 0.5) < 0.01)

    // Pacer exact-pace target (300..300 s/km) uses +/- 5 s/km tolerance so GPS noise stays in zone.
    let pacerStep = PlannedWorkoutStep(
        displayName: "5K Pacer", goalKind: .distanceMeters, goalValue: 5000,
        alertKind: .paceRangeSecondsPerKm, alertMin: 300, alertMax: 300
    )
    let pacerInRange = coach.evaluate(
        step: pacerStep, stepIndex: 1, elapsedSeconds: 100, stepElapsedSeconds: 30,
        speedMetersPerSecond: 1000.0 / 303.0, bpm: 160, powerWatts: nil, cadenceSPM: nil
    )
    let pacerOK = try #require(pacerInRange)
    #expect(pacerOK.guidance == .inZone)
    let pacerSlow = coach.evaluate(
        step: pacerStep, stepIndex: 1, elapsedSeconds: 120, stepElapsedSeconds: 50,
        speedMetersPerSecond: 1000.0 / 308.0, bpm: 160, powerWatts: nil, cadenceSPM: nil
    )
    #expect(pacerSlow?.guidance == .speedUp)

    // Fast cycling pacer (< 65 s/km) never inverts bounds or produces NaN gaugePosition.
    let fastCycleStep = PlannedWorkoutStep(
        displayName: "Fast TT", goalKind: .distanceMeters, goalValue: 10_000,
        alertKind: .paceRangeSecondsPerKm, alertMin: 50, alertMax: 50
    )
    let fastCycleEval = coach.evaluate(
        step: fastCycleStep, stepIndex: 2, elapsedSeconds: 150, stepElapsedSeconds: 30,
        speedMetersPerSecond: 1000.0 / 50.0, bpm: 170, powerWatts: nil, cadenceSPM: nil
    )
    let fastCycle = try #require(fastCycleEval)
    #expect(fastCycle.guidance == .inZone && fastCycle.gaugePosition.isFinite)

    // Spoken pace rounds consistently at :59.6 -> "5 flat" (never "4 0").
    #expect(TargetZoneCoach.spokenPace(299.6) == "5 flat")
    #expect(TargetZoneCoach.spokenPace(292.4) == "4 52")
}

@Test func cadenceEstimatorAndElevationTrackerFilterJitter() throws {
    var cadence = RollingCadenceEstimator(windowSeconds: 15)
    let c0 = cadence.record(elapsedSeconds: 0, cumulativeSteps: 0)
    #expect(c0 == nil)
    // Simulate 100 high-frequency multi-sensor callbacks (10 Hz) over 10s at 180 spm (3 steps/s).
    var lastSPM: Double?
    for tick in 1...100 {
        let t = Double(tick) * 0.1
        lastSPM = cadence.record(elapsedSeconds: t, cumulativeSteps: t * 3.0)
    }
    let spm = try #require(lastSPM)
    #expect(abs(spm - 180) < 1.0)

    // Stopping for 16s clears stale cadence (returns nil).
    var stoppedSPM: Double? = spm
    for s in 11...28 {
        stoppedSPM = cadence.record(elapsedSeconds: Double(s), cumulativeSteps: 30.0)
    }
    #expect(stoppedSPM == nil)

    // WatchRunRecord.advance never stalls time/manual transitions when activeKcal is 0/nil after prior kcal.
    let multi = TrainingSlot(
        day: BulkheadHealthCodec.dayString(from: Date()), title: "Intervals", kind: .custom,
        warmup: .init(goalKind: .timeSeconds, goalValue: 60),
        blocks: [.init(iterations: 1, work: .init(goalKind: .timeSeconds, goalValue: 60), recovery: .init(goalKind: .open))]
    )
    let multiPlan = try #require(WatchRunPlan.plan(for: multi))
    var run = WatchRunRecord(plan: multiPlan)
    let step0Done = run.advance(seconds: 60, metres: 200, activeKcal: 55)
    #expect(step0Done && run.index == 1)
    let step1Done = run.advance(seconds: 120, metres: 420, activeKcal: 0)
    #expect(step1Done && run.index == 2)
    let manualDone = run.advance(seconds: 125, metres: 430, activeKcal: 0, manual: true)
    #expect(manualDone && run.current == nil)

    var elev = ElevationGainTracker(thresholdMeters: 1.5)
    elev.record(altitudeMeters: 100, verticalAccuracyMeters: 5)
    elev.record(altitudeMeters: 100.8, verticalAccuracyMeters: 5) // jitter ignored
    elev.record(altitudeMeters: 120, verticalAccuracyMeters: 40) // poor accuracy ignored
    elev.record(altitudeMeters: 104, verticalAccuracyMeters: 6) // +4m climb counted
    elev.record(altitudeMeters: 101, verticalAccuracyMeters: 6) // descent shifts anchor
    elev.record(altitudeMeters: 103.5, verticalAccuracyMeters: 6) // +2.5m climb counted
    #expect(abs(elev.totalGainMeters - 6.5) < 0.01)
}

@Test func heartRateZoneTrackerAndSparklineTrackZoneTimeAndBoundedHistory() throws {
    var tracker = HeartRateZoneTracker()
    tracker.record(elapsedSeconds: 0, bpm: 140, zone: 2, paused: false)
    tracker.record(elapsedSeconds: 10, bpm: 144, zone: 2, paused: false)
    // Out-of-order callback must not regress anchor or double-count zone time.
    tracker.record(elapsedSeconds: 4, bpm: 130, zone: 1, paused: false)
    // Paused intervals do not add zone time or average HR.
    tracker.record(elapsedSeconds: 20, bpm: 110, zone: 1, paused: true)
    // Resuming after a 40s gap resets anchor without adding a 40s jump.
    tracker.record(elapsedSeconds: 60, bpm: 162, zone: 3, paused: false)
    tracker.record(elapsedSeconds: 65, bpm: 166, zone: 3, paused: false)

    #expect(abs(tracker.seconds(inZone: 2) - 10.0) < 0.01)
    #expect(abs(tracker.seconds(inZone: 3) - 5.0) < 0.01)
    #expect(tracker.seconds(inZone: 1) == 0)
    // Time-weighted average: 10s @ 144 bpm + 5s @ 166 bpm = 2270 / 15 = 151.333...
    let avg = try #require(tracker.averageBPM)
    #expect(abs(avg - ((144.0 * 10.0 + 166.0 * 5.0) / 15.0)) < 0.01)

    // Recovery sync aligns anchor cleanly.
    var recovered = HeartRateZoneTracker()
    recovered.synchronizeRecovered(elapsedSeconds: 500)
    recovered.record(elapsedSeconds: 504, bpm: 150, zone: 2, paused: false)
    #expect(abs(recovered.seconds(inZone: 2) - 4.0) < 0.01)

    var spark = RollingMetricSparkline(maxPoints: 6, minIntervalSeconds: 5.0)
    for t in 0..<45 {
        spark.record(elapsedSeconds: Double(t), value: Double(200 + t))
    }
    spark.record(elapsedSeconds: 50, value: .nan)
    #expect(spark.values.count == 6)
    #expect(spark.values.last == 244)
}

@Test func barbellPlateCalculatorBreaksDownMetricAndImperialLoads() throws {
    #expect(BarbellPlateCalculator.calculate(totalLoad: 20, unit: "kg") == nil)
    #expect(BarbellPlateCalculator.calculate(totalLoad: 20.01, unit: "kg") == nil)
    #expect(BarbellPlateCalculator.calculate(totalLoad: 1e20, unit: "kg") == nil)
    #expect(BarbellPlateCalculator.calculate(totalLoad: 45, unit: "lb") == nil)
    #expect(BarbellPlateCalculator.calculate(totalLoad: .nan, unit: "kg") == nil)
    #expect(BarbellPlateLoad.formatWeight(1e20) == "–")

    let metric100 = try #require(BarbellPlateCalculator.calculate(totalLoad: 100, unit: "kg"))
    #expect(metric100.perSideLoad == 40)
    #expect(metric100.perSideLabel == "40 kg / side")
    #expect(metric100.plates == [
        BarbellPlate(weight: 25, count: 1, color: .red),
        BarbellPlate(weight: 15, count: 1, color: .yellow)
    ])
    #expect(metric100.remainderPerSide == 0)

    let metric625 = try #require(BarbellPlateCalculator.calculate(totalLoad: 62.5, unit: "kg"))
    #expect(metric625.perSideLoad == 21.25)
    #expect(metric625.perSideLabel == "21.25 kg / side")
    #expect(metric625.plates == [
        BarbellPlate(weight: 20, count: 1, color: .blue),
        BarbellPlate(weight: 1.25, count: 1, color: .silver)
    ])

    let imperial150 = try #require(BarbellPlateCalculator.calculate(totalLoad: 150, unit: "lb"))
    #expect(imperial150.perSideLoad == 52.5)
    #expect(imperial150.perSideLabel == "52.5 lb / side")
    #expect(imperial150.plates == [
        BarbellPlate(weight: 45, count: 1, color: .blue),
        BarbellPlate(weight: 5, count: 1, color: .black),
        BarbellPlate(weight: 2.5, count: 1, color: .silver)
    ])
}

@Test func adjustRestActionNudgesAndEndsRestOnPhoneAndWatch() throws {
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

    var watch = WatchJournal()
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    try calendar.performLift(.init(sessionID: slot.id, revision: calendar.revision, action: .prepareWatch(watch.watchID)), now: t0)
    let offer = try #require(WatchOffer(calendar.entries[0], library: calendar.strengthLibrary))
    try watch.accept(offer)
    try watch.record(.start, at: t0)
    let target = try #require(watch.log?.next)
    try watch.record(.recordSet(target.id, SetPerformance(segments: [.init(load: 100, count: 8)])), at: t0)
    #expect(watch.log?.restUntil == t0.addingTimeInterval(90))

    try watch.record(.adjustRest(seconds: 15), at: t0.addingTimeInterval(10))
    #expect(watch.log?.restUntil == t0.addingTimeInterval(105))

    try watch.record(.adjustRest(seconds: -15), at: t0.addingTimeInterval(20))
    #expect(watch.log?.restUntil == t0.addingTimeInterval(90))

    // Out-of-range delta throws cleanly instead of silently mutating journal/revision.
    #expect(throws: Error.self) {
        try watch.record(.adjustRest(seconds: 900), at: t0.addingTimeInterval(25))
    }

    // Nudging past remaining time cleanly ends rest.
    try watch.record(.adjustRest(seconds: -120), at: t0.addingTimeInterval(30))
    #expect(watch.log?.restUntil == nil)

    // Adjusting when no rest is active throws cleanly.
    #expect(throws: Error.self) {
        try watch.record(.adjustRest(seconds: 15), at: t0.addingTimeInterval(35))
    }

    // Replays cleanly onto phone calendar.
    let batch = try #require(watch.pending)
    try calendar.receive(batch)
    #expect(calendar.entries[0].lift?.restUntil == nil)
}
