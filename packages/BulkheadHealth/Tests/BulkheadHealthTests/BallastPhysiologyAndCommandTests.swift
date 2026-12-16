import Foundation
import Testing
import BulkheadCore
@testable import BulkheadHealth
#if canImport(HealthKit)
import HealthKit
#endif

// MARK: - Test Doubles

#if canImport(HealthKit) && canImport(WorkoutKit)
private final class LookbackSpyHealthDataSource: HealthKitDataSource, @unchecked Sendable {
    private let lock = NSLock()
    private var recordedDays: [Int] = []

    func isHealthDataAvailable() -> Bool { true }
    func requestReadAuthorization() async throws {}
    func enableBackgroundObservers(onChange: @escaping @Sendable () async -> Void) async throws -> Bool {
        true
    }
    func fetchWorkoutDeltas(anchorData: Data?) async throws -> WorkoutDeltaBatch {
        WorkoutDeltaBatch(workouts: [], nextAnchorData: anchorData)
    }
    func fetchDailyHistory(days: Int, referenceDate: Date, bodyOutlierDiscovery: Bool) async throws -> DailyHealthBatch {
        lock.withLock { recordedDays.append(days) }
        return DailyHealthBatch(summaries: [], bodyTrends: .analyze(weights: [], generatedAt: referenceDate))
    }
    func requestedLookbacks() -> [Int] {
        lock.withLock { recordedDays }
    }
}
#endif

// MARK: - Sleep Deduplication & Nocturnal HRV RMSSD Tests

@Test func multiSourceSleepDeduplicatorNeverDoubleCountsOverlapsAndPrefersDetailedStages() throws {
    let utc = TimeZone(secondsFromGMT: 0)!
    let bed = try #require(BulkheadHealthCodec.date(fromDayString: "2026-12-08", timeZone: utc))
        .addingTimeInterval(23 * 3600) // 2026-12-08 23:00 UTC -> wake day 2026-12-09

    // Apple Watch writes 7.0h detailed stages; Oura simultaneously writes 7.0h overlapping asleepUnspecified + different deep/rem.
    let intervals: [RawSleepInterval] = [
        // Overlapping inBed from two devices (23:00 -> 06:30 = 7.5h total, NOT 15h)
        RawSleepInterval(start: bed, end: bed.addingTimeInterval(7.5 * 3600), stage: .inBed, sourceName: "Apple Watch", sourceBundleID: "com.apple.health.watch"),
        RawSleepInterval(start: bed, end: bed.addingTimeInterval(7.5 * 3600), stage: .inBed, sourceName: "Oura", sourceBundleID: "com.ouraring.oura"),
        // Apple Watch detailed stages: 2h deep, 2h REM, 3h core, 0.5h awake = 7.0h asleep
        RawSleepInterval(start: bed, end: bed.addingTimeInterval(2 * 3600), stage: .asleepDeep, sourceName: "Apple Watch", sourceBundleID: "com.apple.health.watch"),
        RawSleepInterval(start: bed.addingTimeInterval(2 * 3600), end: bed.addingTimeInterval(5 * 3600), stage: .asleepCore, sourceName: "Apple Watch", sourceBundleID: "com.apple.health.watch"),
        RawSleepInterval(start: bed.addingTimeInterval(5 * 3600), end: bed.addingTimeInterval(5.5 * 3600), stage: .awake, sourceName: "Apple Watch", sourceBundleID: "com.apple.health.watch"),
        RawSleepInterval(start: bed.addingTimeInterval(5.5 * 3600), end: bed.addingTimeInterval(7.5 * 3600), stage: .asleepREM, sourceName: "Apple Watch", sourceBundleID: "com.apple.health.watch"),
        // Overlapping coarse unspecified sleep from a second tracker across entire 7.5h
        RawSleepInterval(start: bed, end: bed.addingTimeInterval(7.5 * 3600), stage: .asleepUnspecified, sourceName: "Eight Sleep", sourceBundleID: "com.eightsleep.app")
    ]

    let byDay = SleepIntervalDeduplicator.aggregateByWakeDay(intervals, timeZone: utc)
    let summary = try #require(byDay["2026-12-09"])
    #expect(summary.totalHours == 7.0)
    #expect(summary.deepHours == 2.0)
    #expect(summary.coreHours == 3.0)
    #expect(summary.remHours == 2.0)
    #expect(summary.awakeHours == 0.5)
    #expect(summary.inBedHours == 7.5)
    #expect(summary.sourceCount == 3)
    #expect(summary.bedtime == bed)
    #expect(summary.wakeTime == bed.addingTimeInterval(7.5 * 3600))
    #expect(summary.efficiencyPercent == 93.3)
}

@Test func nocturnalHRVCalculatorComputesExactRMSSDAndRejectsGapsAndEctopicSpikes() {
    // Alternating RR intervals: 1.00s, 1.05s, 1.00s, 1.05s ... -> every adjacent |ΔRR| = 50 ms -> exact RMSSD = 50.0 ms.
    var beats: [HeartbeatMark] = []
    var t: TimeInterval = 0
    beats.append(HeartbeatMark(timeIntervalSinceStart: t))
    let rrs: [Double] = [1.00, 1.05, 1.00, 1.05, 1.00, 1.05, 1.00, 1.05, 1.00, 1.05]
    for rr in rrs {
        t += rr
        beats.append(HeartbeatMark(timeIntervalSinceStart: t))
    }
    let cleanRMSSD = NocturnalHRVCalculator.computeRMSSD(beats: beats)
    #expect(cleanRMSSD == 50.0)

    // Inject an ectopic spike (+45% jump) and a gapped beat; RMSSD must remain cleanly ~50 ms, not explode.
    t += 1.50
    beats.append(HeartbeatMark(timeIntervalSinceStart: t, precededByGap: false))
    t += 1.00
    beats.append(HeartbeatMark(timeIntervalSinceStart: t, precededByGap: true))
    let filteredRMSSD = NocturnalHRVCalculator.computeRMSSD(beats: beats)
    #expect(filteredRMSSD == 50.0)

    // Sleep-window selection prefers sleep RMSSD and keeps sleep SDNN separate from daytime SDNN.
    let utc = TimeZone(secondsFromGMT: 0)!
    let dayStart = BulkheadHealthCodec.date(fromDayString: "2026-12-09", timeZone: utc)!
    let sleepWindow = (bedtime: dayStart.addingTimeInterval(-3600), wakeTime: dayStart.addingTimeInterval(7 * 3600))
    let selection = NocturnalHRVCalculator.selectNocturnalHRV(
        dayStart: dayStart,
        sleepWindow: sleepWindow,
        sleepSeriesRMSSDs: [58.0, 62.0, 60.0],
        sdnnSamples: [
            TimedHRVReading(date: dayStart.addingTimeInterval(2 * 3600), valueMs: 74.0),
            TimedHRVReading(date: dayStart.addingTimeInterval(15 * 3600), valueMs: 28.0) // daytime stress dip ignored
        ],
        timeZone: utc
    )
    #expect(selection.rmssdMs == 60.0)
    #expect(selection.sdnnMs == 74.0)
    #expect(selection.context == "sleep_rmssd")
}

@Test func circularMidnightBedtimeMathHandlesEveningToAfterMidnightWrap() throws {
    let utc = TimeZone(secondsFromGMT: 0)!
    let base = try #require(BulkheadHealthCodec.date(fromDayString: "2026-12-09", timeZone: utc))
    let evening2340 = base.addingTimeInterval(-20 * 60) // 23:40 -> -20 min
    let early0010 = base.addingTimeInterval(10 * 60)    // 00:10 -> +10 min
    let delta = abs(
        BallastPhysiologyEngine.signedMinutesFromMidnight(evening2340, timeZone: utc)
            - BallastPhysiologyEngine.signedMinutesFromMidnight(early0010, timeZone: utc)
    )
    #expect(delta == 30.0)
}

// MARK: - 60-Day Initial Backfill Seam Test

#if canImport(HealthKit) && canImport(WorkoutKit)
@Test func syncEngineTriggers60DayBackfillWhenHistoryThinThenSwitchesToIncremental() async throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ballast-backfill-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let store = CoordinatedContainerFileStore(rootURL: tempDir)
    let spy = LookbackSpyHealthDataSource()
    let engine = HealthDeltaSyncEngine(
        dataSource: spy,
        containerStore: store,
        anchorStore: InMemoryAnchorStore()
    )

    // 1. Empty container (< 30 days) on foreground sync -> requests 60-day initial backfill.
    _ = await engine.syncNow(dailyLookbackDays: nil, preferBackgroundWebhook: false)
    #expect(spy.requestedLookbacks() == [60])

    // 2. Background wake always stays lightweight (3 days) even on thin history.
    _ = await engine.syncNow(dailyLookbackDays: nil, preferBackgroundWebhook: true)
    #expect(spy.requestedLookbacks() == [60, 3])

    // 3. Populate 35 days -> foreground sync switches to incremental 7-day window.
    let utc = TimeZone(secondsFromGMT: 0)!
    let start = BulkheadHealthCodec.date(fromDayString: "2026-11-01", timeZone: utc)!
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = utc
    for i in 0..<35 {
        let d = cal.date(byAdding: .day, value: i, to: start)!
        try store.saveDailySummary(DailyHealthSummary(day: BulkheadHealthCodec.dayString(from: d, timeZone: utc)))
    }
    _ = await engine.syncNow(dailyLookbackDays: nil, preferBackgroundWebhook: false)
    #expect(spy.requestedLookbacks() == [60, 3, 7])

    // A new access grant requests a full import even when many empty days were already saved.
    let connection = try await engine.connect()
    #expect(connection.status.backgroundDeliveryEnabled)
    #expect(connection.status.lastError == nil)
    #expect(spy.requestedLookbacks().dropFirst(3).first == 60)
}
#endif

// MARK: - Recovery, Cycle-Aware Health Monitor, Strain, Energy Bank & Journal Tests

private func buildBaselineHistory(
    days: Int,
    endingDay: String = "2026-12-09",
    timeZone: TimeZone = TimeZone(secondsFromGMT: 0)!
) -> [DailyHealthSummary] {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = timeZone
    let endDate = BulkheadHealthCodec.date(fromDayString: endingDay, timeZone: timeZone)!
    var list: [DailyHealthSummary] = []

    for offset in stride(from: days - 1, through: 0, by: -1) {
        let date = cal.date(byAdding: .day, value: -offset, to: endDate)!
        let dayStr = BulkheadHealthCodec.dayString(from: date, timeZone: timeZone)
        let bed = date.addingTimeInterval(-30 * 60) // 23:30
        let wake = bed.addingTimeInterval(7.6 * 3600)
        list.append(DailyHealthSummary(
            day: dayStr,
            updatedAt: wake,
            sleep: SleepSummary(
                totalHours: 7.4,
                deepHours: 1.5,
                remHours: 1.6,
                coreHours: 4.3,
                awakeHours: 0.2,
                inBedHours: 7.6,
                bedtime: bed,
                wakeTime: wake,
                efficiencyPercent: 97.4,
                sourceCount: 1
            ),
            recovery: RecoverySummary(
                hrvSDNNMs: 62.0 + Double((offset % 3) - 1) * 3.0,
                hrvRMSSDMs: 56.0 + Double((offset % 3) - 1) * 3.0,
                hrvSampleContext: "sleep_rmssd",
                restingHeartRateBPM: 52.0 + Double(offset % 2),
                vo2Max: 49.0,
                respiratoryRateBPM: 14.0,
                oxygenSaturationPercent: 98.0,
                wristTemperatureCelsius: 36.40,
                daytimeAverageHeartRateBPM: 72.0
            ),
            activity: DailyActivitySummary(
                steps: 9500,
                activeEnergyKcal: 620,
                exerciseMinutes: 45
            ),
            bodyComposition: BodyCompositionSummary(weightKg: 75.5, bodyFatPercent: 15.0, sourceName: "Tare"),
            nutrition: NutritionSummary(energyKcal: 2300, proteinGrams: 170)
        ))
    }
    return list
}

@Test func recoveryHealthMonitorRespectsCyclePhaseAndFlagsRealMultiVitalAlerts() throws {
    let utc = TimeZone(secondsFromGMT: 0)!
    let engine = BallastPhysiologyEngine(sleepGoalHours: 7.5, maxHeartRateBPM: 190, timeZone: utc)
    var history = buildBaselineHistory(days: 35, endingDay: "2026-12-09", timeZone: utc)

    // 1. Peak green day: higher nocturnal RMSSD, lower RHR, solid sleep.
    let todayBase = history.removeLast()
    let peakDay = DailyHealthSummary(
        day: todayBase.day,
        updatedAt: todayBase.updatedAt,
        sleep: todayBase.sleep,
        recovery: RecoverySummary(
            hrvSDNNMs: 78,
            hrvRMSSDMs: 72,
            hrvSampleContext: "sleep_rmssd",
            restingHeartRateBPM: 47,
            vo2Max: 50.5,
            respiratoryRateBPM: 13.8,
            oxygenSaturationPercent: 98.5,
            wristTemperatureCelsius: 36.38,
            daytimeAverageHeartRateBPM: 68
        ),
        activity: todayBase.activity,
        bodyComposition: todayBase.bodyComposition,
        nutrition: todayBase.nutrition
    )

    let runStart = BulkheadHealthCodec.date(fromDayString: "2026-12-09", timeZone: utc)!.addingTimeInterval(9 * 3600)
    let hardRun = WorkoutDeltaRecord(
        externalUUID: UUID(),
        activityType: "running",
        brandName: "10K Threshold",
        start: runStart,
        end: runStart.addingTimeInterval(2700),
        durationSeconds: 2700,
        distanceMeters: 10_000,
        activeEnergyKcal: 680,
        averageHeartRateBPM: 168,
        effortScore: 8,
        runningPowerAvgWatts: 315
    )

    let peakCockpit = engine.evaluateCockpit(
        targetDay: "2026-12-09",
        dailySummaries: history + [peakDay],
        workouts: [hardRun]
    )
    let peakRec = try #require(peakCockpit.recovery)
    #expect(peakRec.band == .green)
    #expect(peakRec.score >= 80)
    #expect(peakRec.hrvMetricUsed == "rmssd")
    #expect(peakRec.confidence == .calibrated)
    #expect(peakCockpit.healthMonitor.status == .nominal)
    #expect(peakCockpit.strain.score >= 50)
    #expect(peakCockpit.strain.whoopScale >= 10.0)
    #expect(peakCockpit.energyBank.currentLevel < peakCockpit.energyBank.morningStartLevel)
    #expect(peakCockpit.personalRecords.contains { $0.category == "fastest_10k_pace" })
    #expect(!String(decoding: try JSONEncoder().encode(peakCockpit), as: UTF8.self).contains("paceIndex"))

    // 2. Luteal cycle shift (+0.50°C wrist temp + slight RHR rise) -> cycleExpected, NOT false illness alert!
    let lutealDay = DailyHealthSummary(
        day: todayBase.day,
        updatedAt: todayBase.updatedAt,
        sleep: todayBase.sleep,
        recovery: RecoverySummary(
            hrvSDNNMs: 60,
            hrvRMSSDMs: 55,
            hrvSampleContext: "sleep_rmssd",
            restingHeartRateBPM: 55.5,
            respiratoryRateBPM: 14.2,
            oxygenSaturationPercent: 98.0,
            wristTemperatureCelsius: 36.90,
            cyclePhaseHint: "luteal"
        )
    )
    let lutealCockpit = engine.evaluateCockpit(
        targetDay: "2026-12-09",
        dailySummaries: history + [lutealDay],
        workouts: []
    )
    #expect(lutealCockpit.healthMonitor.status == .nominal)
    #expect(lutealCockpit.healthMonitor.checks.contains { $0.metric == "wrist_temperature" && $0.status == .cycleExpected })

    // 3. True multi-vital illness signature (non-luteal +0.75°C temp + elevated resp + depressed HRV + high RHR) -> alert & capped readiness.
    let sickDay = DailyHealthSummary(
        day: todayBase.day,
        updatedAt: todayBase.updatedAt,
        sleep: todayBase.sleep,
        recovery: RecoverySummary(
            hrvSDNNMs: 32,
            hrvRMSSDMs: 28,
            hrvSampleContext: "sleep_rmssd",
            restingHeartRateBPM: 64,
            respiratoryRateBPM: 18.2,
            oxygenSaturationPercent: 94.0,
            wristTemperatureCelsius: 37.15
        )
    )
    let sickCockpit = engine.evaluateCockpit(
        targetDay: "2026-12-09",
        dailySummaries: history + [sickDay],
        workouts: []
    )
    #expect(sickCockpit.healthMonitor.status == .alert)
    #expect(sickCockpit.healthMonitor.outOfRangeCount >= 3)
    #expect((sickCockpit.recovery?.score ?? 100) <= 35)
    #expect(sickCockpit.recovery?.band == .red)
}

@Test func cyclePhaseInferenceGroupsMultiDayMenstrualEpisodesCorrectly() throws {
    #if canImport(HealthKit)
    let utc = TimeZone(secondsFromGMT: 0)!
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = utc
    let day1 = try #require(BulkheadHealthCodec.date(fromDayString: "2026-11-20", timeZone: utc))
    let flowDays = (0..<5).compactMap { cal.date(byAdding: .day, value: $0, to: day1) }
    // Day 17 after Day 1 onset (Dec 6) is only 12 days after Day 5, so grouping from episode onset is essential.
    let day17 = cal.date(byAdding: .day, value: 16, to: day1)!
    #expect(LiveHealthKitDataSource.inferCyclePhaseHint(forDayStart: day17, menstrualDayStarts: flowDays, calendar: cal) == "luteal")
    #expect(LiveHealthKitDataSource.inferCyclePhaseHint(forDayStart: day1, menstrualDayStarts: flowDays, calendar: cal) == "menstrual")
    #endif
}

@Test func journalImpactMatrixDetectsNegativeRecoveryImpactAndMergesReadOnlyGramContext() throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ballast-journal-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let utc = TimeZone(secondsFromGMT: 0)!
    let store = CoordinatedContainerFileStore(rootURL: tempDir)
    var history = buildBaselineHistory(days: 30, endingDay: "2026-12-09", timeZone: utc)

    // Inject 5 alcohol nights via read-only Gram sibling context and depress next-day HRV/RHR.
    let alcoholDays: Set<Int> = [10, 14, 18, 22, 26]
    for idx in alcoholDays {
        let day = history[idx].day
        try store.saveGramSiblingContext(GramSiblingDailyContext(day: day, alcoholPoints: 2.0, mealCount: 3))

        let next = history[idx + 1]
        history[idx + 1] = DailyHealthSummary(
            day: next.day,
            updatedAt: next.updatedAt,
            sleep: next.sleep,
            recovery: RecoverySummary(
                hrvSDNNMs: 36,
                hrvRMSSDMs: 32,
                hrvSampleContext: "sleep_rmssd",
                restingHeartRateBPM: 60,
                respiratoryRateBPM: 14.5,
                oxygenSaturationPercent: 98.0,
                wristTemperatureCelsius: 36.45
            )
        )
    }
    for s in history { try store.saveDailySummary(s) }

    let router = BallastCommandRouter(store: store, timeZone: utc)
    let impacts = try router.journalImpacts(days: 60, minSamplesPerGroup: 3)
    let alcoholImpact = try #require(impacts.first { $0.tag == "alcohol" })
    #expect(alcoholImpact.withTagDays == 5)
    #expect((alcoholImpact.nextDayRecoveryDelta ?? 0) < -15.0)
    #expect((alcoholImpact.nextDayHRVPercentDelta ?? 0) < -20.0)
}

@Test func upgradingConfigPreservesPreferencesAndLeavesRetiredInboxUntouched() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let config = root.appendingPathComponent(BulkheadContainerLayout.configDirectory)
        .appendingPathComponent(BulkheadContainerLayout.configFilename)
    let id = UUID()
    let meal = root.appendingPathComponent("inbox/dietary-entries/\(id.uuidString.lowercased()).json")
    for file in [config, meal] {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    }
    let original = Data(#"{"id":"\#(id)","dateString":"2026-12-09","label":"Lunch","status":"pending","energyKcal":680}"#.utf8)
    try original.write(to: meal)
    try Data(#"{"scopes":{"rawMacroMCPWrite":true,"journal":false},"allowRawMacroWriteAlongsideGram":true}"#.utf8)
        .write(to: config)

    let router = BallastCommandRouter(store: CoordinatedContainerFileStore(rootURL: root))
    let updated = try router.updateConfig(BallastConfigPatch(sleepGoalHours: 8))
    #expect(!updated.scopes.journal)
    let points = PlannedGramMeal(id: id, dateString: "2026-12-09", proteinPoints: 1, label: "Lunch")
    try router.store.saveGramMeal(points)
    #expect(try router.store.loadGramMeals(status: nil) == [points])
    let status = try router.syncStatus()
    #expect(status.config.sleepGoalHours == 8)
    #expect(status.pendingGramMealsOnDisk == 1)
    let encoded = String(decoding: try BulkheadHealthCodec.makeEncoder().encode(status), as: UTF8.self)
    #expect(!encoded.contains("rawMacroMCPWrite"))
    #expect(!encoded.contains("allowRawMacroWriteAlongsideGram"))
    #expect(!encoded.contains("pendingDietaryEntriesOnDisk"))
    #expect(try Data(contentsOf: meal) == original)
}

@Test func oldNutritionActivityDecodesAlongsideRefreshWithoutRestoringOldToolNames() throws {
    let data = Data(#"["log_dietary_macros","cancel_dietary_macros","log_gram_meal","cancel_gram_meal","set_gram_targets","request_ballast_sync"]"#.utf8)
    let actions = try BulkheadHealthCodec.makeDecoder().decode([AgentActivity.Action].self, from: data)
    #expect(actions == [.meal, .cancelMeal, .meal, .cancelMeal, .targets, .refresh])
    #expect(AgentActivity.Action(rawValue: "log_dietary_macros") == nil)
    #expect(AgentActivity.Action(rawValue: "cancel_dietary_macros") == nil)
}

// MARK: - Slice 3: iOS 27 Native RMSSD, Sleep Episode Clustering, Phillips SRI, Edwards Zones & EWMA ACWR

@Test func nativeRMSSDTakesPriorityOverHeartbeatSeriesAndNeverMixesSDNN() {
    let utc = TimeZone(secondsFromGMT: 0)!
    let dayStart = BulkheadHealthCodec.date(fromDayString: "2026-12-10", timeZone: utc)!
    let bed = dayStart.addingTimeInterval(-3600)   // 23:00
    let wake = dayStart.addingTimeInterval(7 * 3600) // 07:00

    let selection = NocturnalHRVCalculator.selectNocturnalHRV(
        dayStart: dayStart,
        sleepWindow: (bed, wake),
        nativeRMSSDSamples: [
            TimedHRVReading(date: dayStart.addingTimeInterval(2 * 3600), valueMs: 64.0),
            TimedHRVReading(date: dayStart.addingTimeInterval(4 * 3600), valueMs: 68.0),
            TimedHRVReading(date: dayStart.addingTimeInterval(14 * 3600), valueMs: 25.0) // daytime excluded
        ],
        sleepSeriesRMSSDs: [52.0, 54.0],
        sdnnSamples: [
            TimedHRVReading(date: dayStart.addingTimeInterval(3 * 3600), valueMs: 74.0)
        ],
        timeZone: utc
    )

    #expect(selection.rmssdMs == 66.0)
    #expect(selection.sdnnMs == 74.0)
    #expect(selection.context == "native_sleep_rmssd")
}

@Test func sleepEpisodeClusteringSeparatesPrimaryNightFromDaytimeNapsAndHandlesShiftWork() throws {
    let utc = TimeZone(secondsFromGMT: 0)!
    let dayStart = BulkheadHealthCodec.date(fromDayString: "2026-12-10", timeZone: utc)!

    // Primary night: 23:00 (Dec 9) -> 06:30 (Dec 10) with a brief 20-min awake gap (< 45m, stays same episode).
    let night1Start = dayStart.addingTimeInterval(-3600)
    let night1Mid = dayStart.addingTimeInterval(2 * 3600)
    let night2Start = dayStart.addingTimeInterval(2 * 3600 + 20 * 60)
    let night2End = dayStart.addingTimeInterval(6.5 * 3600)

    // Afternoon nap: 14:00 -> 14:45 (45 min, gap > 45m from primary night -> counted as nap, not primary night).
    let napStart = dayStart.addingTimeInterval(14 * 3600)
    let napEnd = dayStart.addingTimeInterval(14.75 * 3600)

    // Night-shift day (Dec 11): sleeps 09:00 -> 16:30 (7.5h, wakes past 16:00 -> still captured via >= 3h shift fallback).
    let shiftDayStart = BulkheadHealthCodec.date(fromDayString: "2026-12-11", timeZone: utc)!
    let shiftStart = shiftDayStart.addingTimeInterval(9 * 3600)
    let shiftEnd = shiftDayStart.addingTimeInterval(16.5 * 3600)

    let intervals: [RawSleepInterval] = [
        RawSleepInterval(start: night1Start, end: night1Mid, stage: .asleepDeep, sourceName: "Apple Watch", sourceBundleID: "com.apple.health"),
        RawSleepInterval(start: night1Mid, end: night2Start, stage: .awake, sourceName: "Apple Watch", sourceBundleID: "com.apple.health"),
        RawSleepInterval(start: night2Start, end: night2End, stage: .asleepCore, sourceName: "Apple Watch", sourceBundleID: "com.apple.health"),
        RawSleepInterval(start: napStart, end: napEnd, stage: .asleepCore, sourceName: "Apple Watch", sourceBundleID: "com.apple.health"),
        RawSleepInterval(start: shiftStart, end: shiftEnd, stage: .asleepCore, sourceName: "Apple Watch", sourceBundleID: "com.apple.health")
    ]

    let grouped = SleepIntervalDeduplicator.aggregateByWakeDay(intervals, timeZone: utc)
    let dec10 = try #require(grouped["2026-12-10"])
    #expect(abs(dec10.totalHours - 7.17) < 0.05)
    #expect(dec10.napCount == 1)
    #expect(abs((dec10.napHours ?? 0) - 0.75) < 0.02)
    #expect(dec10.wakeTime == night2End)
    #expect((dec10.asleepEpochIntervals?.count ?? 0) == 3)

    let dec11 = try #require(grouped["2026-12-11"])
    #expect(abs(dec11.totalHours - 7.5) < 0.02)
    #expect(dec11.napCount == nil)
}

@Test func phillipsSRIScores100ForIdenticalSchedulesAndDropsOnIrregularBedtimes() throws {
    let utc = TimeZone(secondsFromGMT: 0)!
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = utc
    let baseDay = BulkheadHealthCodec.date(fromDayString: "2026-12-01", timeZone: utc)!

    // 1. Identical schedule every night (23:00 -> 07:00) over 10 days -> SRI == 100.0
    var steady: [DailyHealthSummary] = []
    var erratic: [DailyHealthSummary] = []
    for offset in 0..<10 {
        let dayStart = calendar.date(byAdding: .day, value: offset, to: baseDay)!
        let dayStr = BulkheadHealthCodec.dayString(from: dayStart, timeZone: utc)

        let steadyBed = dayStart.addingTimeInterval(-3600)
        let steadyWake = dayStart.addingTimeInterval(7 * 3600)
        steady.append(DailyHealthSummary(
            day: dayStr,
            sleep: SleepSummary(
                totalHours: 8.0,
                bedtime: steadyBed,
                wakeTime: steadyWake,
                asleepEpochIntervals: [SleepEpochInterval(start: steadyBed, end: steadyWake)]
            )
        ))

        let shiftHours: Double = offset % 2 == 0 ? 0.0 : 4.0
        let errBed = dayStart.addingTimeInterval((-1.0 + shiftHours) * 3600)
        let errWake = dayStart.addingTimeInterval((7.0 + shiftHours) * 3600)
        erratic.append(DailyHealthSummary(
            day: dayStr,
            sleep: SleepSummary(
                totalHours: 8.0,
                bedtime: errBed,
                wakeTime: errWake,
                asleepEpochIntervals: [SleepEpochInterval(start: errBed, end: errWake)]
            )
        ))
    }

    let steadySRI = try #require(SleepRegularityCalculator.computePhillipsSRI(summaries: steady, windowDays: 14, timeZone: utc))
    let erraticSRI = try #require(SleepRegularityCalculator.computePhillipsSRI(summaries: erratic, windowDays: 14, timeZone: utc))
    #expect(steadySRI == 100.0)
    #expect(erraticSRI < 60.0)
}

@Test func edwardsZoneTRIMPAndEWMAACWRThrottleTargetStrainOnWorkloadSpike() throws {
    let utc = TimeZone(secondsFromGMT: 0)!
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = utc

    let history = buildBaselineHistory(days: 28, endingDay: "2026-12-28", timeZone: utc)
    // Days 1..23: steady light Zone 2 rides (~30m Z2).
    // Days 24..28: sudden 5-day high-intensity Zone 4/5 block -> drives EWMA ACWR > 1.40!
    var workouts: [WorkoutDeltaRecord] = []
    for (idx, summary) in history.enumerated() {
        let dayStart = BulkheadHealthCodec.date(fromDayString: summary.day, timeZone: utc)!
        let start = dayStart.addingTimeInterval(8 * 3600)
        if idx < 23 {
            workouts.append(WorkoutDeltaRecord(
                externalUUID: UUID(),
                activityType: "cycling",
                start: start,
                end: start.addingTimeInterval(1800),
                durationSeconds: 1800,
                heartRateZones: [
                    WorkoutHeartRateZoneDuration(zoneIndex: 1, durationSeconds: 600),
                    WorkoutHeartRateZoneDuration(zoneIndex: 2, durationSeconds: 1200)
                ]
            ))
        } else {
            workouts.append(WorkoutDeltaRecord(
                externalUUID: UUID(),
                activityType: "running",
                start: start,
                end: start.addingTimeInterval(4500),
                durationSeconds: 4500,
                effortScore: 9,
                effortSource: "user_rated",
                heartRateZones: [
                    WorkoutHeartRateZoneDuration(zoneIndex: 3, durationSeconds: 900),
                    WorkoutHeartRateZoneDuration(zoneIndex: 4, durationSeconds: 2400),
                    WorkoutHeartRateZoneDuration(zoneIndex: 5, durationSeconds: 1200)
                ]
            ))
        }
    }

    let engine = BallastPhysiologyEngine(sleepGoalHours: 7.5, maxHeartRateBPM: 190, timeZone: utc)
    let cockpit = engine.evaluateCockpit(
        targetDay: "2026-12-28",
        dailySummaries: history,
        workouts: workouts
    )

    let acwr = try #require(cockpit.strain.acwr)
    #expect(acwr.calibratedDays >= 14)
    #expect(acwr.ratio > 1.40)
    #expect(acwr.status == .overreaching || acwr.status == .spike)
    // Even with normal/green baseline recovery, ACWR > 1.40 must throttle Target Strain to Restore (<= 35 / 7.4).
    #expect(cockpit.strain.targetRange.maxScore <= 35)
    #expect(cockpit.strain.targetRange.guidance.contains("ACWR"))
    // Edwards TRIMP from 75m of Z3-Z5 must register strong high-output Strain.
    #expect(cockpit.strain.cardiovascularLoad > 180.0)
}

@Test func medicationsSnapshotBreathingDisturbancesHypertensionAndLimitedAccessRoundTrip() throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ballast-slice3-router-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let utc = TimeZone(secondsFromGMT: 0)!
    let store = CoordinatedContainerFileStore(rootURL: tempDir)
    let now = BulkheadHealthCodec.date(fromDayString: "2026-12-10", timeZone: utc)!.addingTimeInterval(10 * 3600)

    try store.saveSyncStatus(SyncStatusRecord(
        lastSuccessAt: now,
        earliestAuthorizedSampleDate: now.addingTimeInterval(-10 * 86400),
        limitedAccessTruncatedDays: 10
    ))
    try store.saveMedicationsSnapshot(MedicationsSnapshot(
        updatedAt: now,
        medications: [
            MedicationRecord(displayName: "Magnesium Glycinate", nickname: "Evening Mag", generalForm: "capsule", isArchived: false, hasSchedule: true),
            MedicationRecord(displayName: "Old Antibiotic", isArchived: true, hasSchedule: false)
        ],
        recentDoses: [
            MedicationDoseRecord(medicationName: "Evening Mag", loggedAt: now.addingTimeInterval(-3600), scheduleType: "scheduled", status: "taken", doseQuantity: 400, scheduledDoseQuantity: 400, unit: "mg")
        ]
    ))
    try store.saveDailySummary(DailyHealthSummary(
        day: "2026-12-10",
        updatedAt: now,
        sleep: SleepSummary(totalHours: 7.2, deepHours: 1.4, remHours: 1.6, coreHours: 4.2, breathingDisturbancesValue: 12.4, breathingDisturbancesElevated: true),
        recovery: RecoverySummary(hrvRMSSDMs: 60, restingHeartRateBPM: 52, hypertensionEventDetected: true)
    ))

    let router = BallastCommandRouter(store: store, timeZone: utc)
    let medsActive = try router.medications(includeArchived: false, doseDays: 30, now: now)
    #expect(medsActive.medications.count == 1)
    #expect(medsActive.medications[0].displayName == "Magnesium Glycinate")
    #expect(medsActive.recentDoses.count == 1)

    let medsAll = try router.medications(includeArchived: true, doseDays: 30, now: now)
    #expect(medsAll.medications.count == 2)

    let cockpit = try router.cockpitSnapshot(day: "2026-12-10", referenceDate: now)
    #expect(cockpit.limitedAccessWarning?.contains("10d") == true)
    #expect(cockpit.healthMonitor.status == .alert)
    #expect(cockpit.healthMonitor.checks.contains { $0.metric == "sleeping_breathing_disturbances" && $0.status == .elevated })
    #expect(cockpit.healthMonitor.checks.contains { $0.metric == "hypertension_event" && $0.status == .elevated })
    #expect(!cockpit.healthMonitor.headline.contains("sleeping_breathing_disturbances"))
}

@Test func sleepStagesActivityAndEnrichedTrendPointsPopulateAndDecodeLegacyJSON() throws {
    let utc = TimeZone(secondsFromGMT: 0)!
    let bed = BulkheadHealthCodec.parseISO8601("2026-12-09T23:15:00Z")!
    let wake = BulkheadHealthCodec.parseISO8601("2026-12-10T07:05:00Z")!
    let summary = DailyHealthSummary(
        day: "2026-12-10",
        updatedAt: wake,
        sleep: SleepSummary(
            totalHours: 7.5,
            deepHours: 1.5,
            remHours: 1.8,
            coreHours: 4.2,
            awakeHours: 0.3,
            inBedHours: 7.8,
            bedtime: bed,
            wakeTime: wake,
            efficiencyPercent: 96.0
        ),
        recovery: RecoverySummary(
            hrvSDNNMs: 65,
            hrvRMSSDMs: 62,
            restingHeartRateBPM: 51,
            vo2Max: 49.5,
            respiratoryRateBPM: 14.2,
            oxygenSaturationPercent: 98.4,
            wristTemperatureCelsius: 36.4,
            daytimeAverageHeartRateBPM: 68
        ),
        activity: DailyActivitySummary(steps: 9840.0, activeEnergyKcal: 620, exerciseMinutes: 48),
        bodyComposition: BodyCompositionSummary(weightKg: 78.4),
        nutrition: NutritionSummary(energyKcal: 2250)
    )

    let engine = BallastPhysiologyEngine(sleepGoalHours: 7.5, timeZone: utc)
    let cockpit = engine.evaluateCockpit(targetDay: "2026-12-10", dailySummaries: [summary], workouts: [])
    #expect(cockpit.sleep?.deepHours == 1.5)
    #expect(cockpit.sleep?.remHours == 1.8)
    #expect(cockpit.sleep?.coreHours == 4.2)
    #expect(cockpit.sleep?.awakeHours == 0.3)
    #expect(cockpit.sleep?.bedtime == bed)
    #expect(cockpit.sleep?.wakeTime == wake)
    #expect(cockpit.activity?.steps == 9840.0)

    let trends = engine.evaluateTrends(days: 7, dailySummaries: [summary], workouts: [])
    let pt = try #require(trends.points.first)
    #expect(pt.respiratoryRateBPM == 14.2)
    #expect(pt.oxygenSaturationPercent == 98.4)
    #expect(pt.wristTemperatureCelsius == 36.4)
    #expect(pt.vo2Max == 49.5)
    #expect(pt.deepHours == 1.5)
    #expect(pt.remHours == 1.8)
    #expect(pt.steps == 9840)
    #expect(pt.exerciseMinutes == 48)
    #expect(pt.whoopStrain != nil)
    #expect(pt.stressScore != nil)
    #expect(pt.energyLevel != nil)
    #expect(pt.bedtimeMinutesFromMidnight == -45.0)

    // Backwards-compatible decoding of legacy SleepAssessment & DailyTrendPoint JSON without new optional keys.
    let legacySleepJSON = Data(#"{"score":84,"totalHours":7.5,"targetNeedHours":7.5,"sleepDebtHours":0,"formulaVersion":"ballast.sleep.v2"}"#.utf8)
    let decodedSleep = try BulkheadHealthCodec.makeDecoder().decode(SleepAssessment.self, from: legacySleepJSON)
    #expect(decodedSleep.score == 84)
    #expect(decodedSleep.deepHours == nil)
    #expect(decodedSleep.bedtime == nil)

    let legacyPointJSON = Data(#"{"day":"2026-12-10","strainScore":42}"#.utf8)
    let decodedPoint = try BulkheadHealthCodec.makeDecoder().decode(DailyTrendPoint.self, from: legacyPointJSON)
    #expect(decodedPoint.day == "2026-12-10")
    #expect(decodedPoint.strainScore == 42)
    #expect(decodedPoint.whoopStrain == nil)
    #expect(decodedPoint.respiratoryRateBPM == nil)

    // AgentGrant forwarding preserves new cockpit activity and enriched trend fields while still redacting gated scopes.
    #expect(cockpit.bodyComposition?.weightKg == 78.4)
    #expect(cockpit.nutrition?.energyKcal == 2250)
    #expect(pt.weightKg == 78.4)
    #expect(pt.energyKcal == 2250)

    let recoveryOnly = AgentGrant(agentID: "test", capabilities: [.recoveryRead])
    let narrowedCockpit = recoveryOnly.cockpit(cockpit)
    #expect(narrowedCockpit.activity?.steps == 9840.0)
    #expect(narrowedCockpit.bodyComposition == nil)
    #expect(narrowedCockpit.nutrition == nil)

    let narrowedTrends = recoveryOnly.trends(trends)
    let narrowedPoint = try #require(narrowedTrends.points.first)
    #expect(narrowedPoint.respiratoryRateBPM == 14.2)
    #expect(narrowedPoint.oxygenSaturationPercent == 98.4)
    #expect(narrowedPoint.wristTemperatureCelsius == 36.4)
    #expect(narrowedPoint.vo2Max == 49.5)
    #expect(narrowedPoint.deepHours == 1.5)
    #expect(narrowedPoint.remHours == 1.8)
    #expect(narrowedPoint.steps == 9840)
    #expect(narrowedPoint.exerciseMinutes == 48)
    #expect(narrowedPoint.whoopStrain == pt.whoopStrain)
    #expect(narrowedPoint.stressScore == pt.stressScore)
    #expect(narrowedPoint.energyLevel == pt.energyLevel)
    #expect(narrowedPoint.bedtimeMinutesFromMidnight == -45.0)
    #expect(narrowedPoint.weightKg == nil)
    #expect(narrowedPoint.energyKcal == nil)
}

@Test func oldZoneCeilingIsIgnoredAndExplicitSettingsSurviveUpgrade() throws {
    let stale = Data(#"{"watchConfiguredMaxHeartRateBPM":171,"limitedAccessTruncatedDays":12}"#.utf8)
    let status = try JSONDecoder().decode(SyncStatusRecord.self, from: stale)
    #expect(status.limitedAccessTruncatedDays == 12)
    let encoded = try JSONEncoder().encode(status)
    #expect(!String(decoding: encoded, as: UTF8.self).contains("watchConfiguredMaxHeartRateBPM"))
    let configured = BallastConfig(sleepGoalHours: 8.25, maxHeartRateBPM: 183)
    let updated = try JSONDecoder().decode(BallastConfig.self, from: JSONEncoder().encode(configured))
    #expect(updated.maxHeartRateBPM == 183)
    let reset = updated.applying(.init(resetMaxHeartRate: true))
    #expect(reset.maxHeartRateBPM == nil && reset.sleepGoalHours == 8.25)
}
