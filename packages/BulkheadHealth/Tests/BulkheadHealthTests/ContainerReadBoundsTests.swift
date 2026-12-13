// ContainerReadBoundsTests — Verify bounded coordinated reads, sample exclusion, and fast counts.
// INVARIANT: Date/limit short-circuiting must preserve exact parity with brute-force scans across
// UTC-12..UTC+14 timezone shifts, legacy demo fingerprints, and non-date-prefixed filenames.
// WHY: Multi-year iCloud Drive archives (~1,000+ workouts) must never stall bounded reads or syncStatus().

import BulkheadCore
import Foundation
import Testing
import WorkoutKit
@testable import BulkheadHealth

private final class ReadTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [String] = []

    func record(_ url: URL) {
        lock.withLock { paths.append(url.path) }
    }

    func reset() {
        lock.withLock { paths.removeAll() }
    }

    var count: Int {
        lock.withLock { paths.count }
    }

    func count(inSubdirectory name: String) -> Int {
        let marker = "/\(name)/"
        return lock.withLock { paths.filter { $0.contains(marker) }.count }
    }
}

private actor NoopScheduler: WatchWorkoutScheduling {
    nonisolated func isSupported() -> Bool { true }
    nonisolated var capacity: Int { 50 }
    func authorizationState() async -> WatchSchedulerAuthState { .authorized }
    func requestAuthorization() async -> WatchSchedulerAuthState { .authorized }
    func schedule(_ planned: PlannedWatchWorkout) async throws -> WorkoutPlan {
        try WorkoutPlanBuilder.buildWorkoutPlan(from: planned)
    }
    func scheduledPlans() async -> [ScheduledWatchPlanSummary] { [] }
    func remove(_ planned: PlannedWatchWorkout) async throws {}
}

private func makeWorkout(
    id: UUID = UUID(),
    activityType: String = "running",
    start: Date,
    durationSeconds: Double = 2400,
    distanceMeters: Double? = 7000,
    trainingPlanID: UUID? = nil
) -> WorkoutDeltaRecord {
    WorkoutDeltaRecord(
        externalUUID: id,
        activityType: activityType,
        brandName: "Session",
        start: start,
        end: start.addingTimeInterval(durationSeconds),
        durationSeconds: durationSeconds,
        distanceMeters: distanceMeters,
        averageHeartRateBPM: 152,
        sourceName: "Apple Watch",
        trainingPlanID: trainingPlanID
    )
}

private func makeSampleWorkout(_ number: Int, start: Date) throws -> WorkoutDeltaRecord {
    let sampleID = try #require(UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", number)))
    let title: String
    let duration: Double
    let distance: Double
    let bpm: Double
    switch number {
    case 1: (title, duration, distance, bpm) = ("Tempo 4×1K", 2640, 8200, 164)
    case 2: (title, duration, distance, bpm) = ("Sunday 10K", 2790, 10040, 158)
    case 1006, 1012, 1018, 1024, 1030: (title, duration, distance, bpm) = ("Zone 2 Ride", 3300, 24500, 142)
    default: (title, duration, distance, bpm) = ("Aerobic 6K", 2100, 6200, 152)
    }
    return WorkoutDeltaRecord(
        externalUUID: sampleID,
        activityType: title == "Zone 2 Ride" ? "cycling" : "running",
        brandName: title,
        start: start,
        end: start.addingTimeInterval(duration),
        durationSeconds: duration,
        distanceMeters: distance,
        averageHeartRateBPM: bpm,
        sourceName: "Apple Watch"
    )
}

private func makeSampleDaily(day: String, anchor: Date) -> DailyHealthSummary {
    DailyHealthSummary(
        day: day,
        updatedAt: anchor,
        sleep: SleepSummary(totalHours: 7.3, wakeTime: anchor, efficiencyPercent: 96.4),
        recovery: RecoverySummary(hrvSampleContext: "native_sleep_rmssd", oxygenSaturationPercent: 98.2),
        bodyComposition: BodyCompositionSummary(measuredAt: anchor.addingTimeInterval(900), sourceName: "Tare"),
        nutrition: NutritionSummary(energyKcal: 2320, proteinGrams: 176, carbohydratesGrams: 235, fatGrams: 72)
    )
}

@Test func loadWorkoutsSkipsOldFilesAndMatchesBruteForceAcrossTimezonesSamplesAndNonDateFiles() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ballast-bounds-w-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }

    let tracker = ReadTracker()
    let store = CoordinatedContainerFileStore(rootURL: root, onCoordinatedRead: { tracker.record($0) })
    let workoutsDir = root.appendingPathComponent(BulkheadContainerLayout.workoutsDirectory, isDirectory: true)
    let utc = TimeZone.gmt
    let tzMinus12 = try #require(TimeZone(secondsFromGMT: -12 * 3600))
    let tzPlus14 = try #require(TimeZone(secondsFromGMT: 14 * 3600))
    let anchorDay = try #require(BulkheadHealthCodec.date(fromDayString: "2026-12-10", timeZone: utc))

    // Seed 120 dated workouts spanning ~4 months across multiple sports.
    let activities = ["running", "cycling", "strength_training"]
    var targetMiddleID = UUID()
    for dayOffset in 0..<120 {
        let start = anchorDay.addingTimeInterval(-Double(dayOffset) * 86_400 + 8 * 3600)
        let id = UUID()
        if dayOffset == 60 { targetMiddleID = id }
        let record = makeWorkout(id: id, activityType: activities[dayOffset % activities.count], start: start)
        let name = CoordinatedContainerFileStore.workoutFilename(for: record, timeZone: utc)
        try store.writeJSON(record, to: workoutsDir.appendingPathComponent(name))
    }

    // Extreme timezone offsets:
    // 1. 2026-12-10 01:00Z saved in UTC-12 -> filename day "2026-12-09" (older filename than UTC instant).
    let tzWest = makeWorkout(activityType: "running", start: anchorDay.addingTimeInterval(3600))
    try store.writeJSON(
        tzWest,
        to: workoutsDir.appendingPathComponent(CoordinatedContainerFileStore.workoutFilename(for: tzWest, timeZone: tzMinus12))
    )
    // 2. 2026-12-09 23:00Z saved in UTC+14 -> filename day "2026-12-10" (newer filename than UTC instant).
    let tzEast = makeWorkout(activityType: "running", start: anchorDay.addingTimeInterval(-3600))
    try store.writeJSON(
        tzEast,
        to: workoutsDir.appendingPathComponent(CoordinatedContainerFileStore.workoutFilename(for: tzEast, timeZone: tzPlus14))
    )
    // 3. 2026-12-01 00:30Z saved in UTC-12 -> filename day "2026-11-30" (crosses since=2026-12-01 boundary).
    let dec1 = try #require(BulkheadHealthCodec.date(fromDayString: "2026-12-01", timeZone: utc))
    let tzBoundary = makeWorkout(activityType: "cycling", start: dec1.addingTimeInterval(1800))
    try store.writeJSON(
        tzBoundary,
        to: workoutsDir.appendingPathComponent(CoordinatedContainerFileStore.workoutFilename(for: tzBoundary, timeZone: tzMinus12))
    )

    // Place legacy demo workouts at the newest dates so limit short-circuiting must skip them accurately.
    let sampleAnchor = anchorDay.addingTimeInterval(20 * 3600)
    var sampleRunID = UUID()
    for number in [1, 2, 1003, 1006] {
        let sample = try makeSampleWorkout(number, start: sampleAnchor.addingTimeInterval(Double(number % 10) * 60))
        if number == 1 { sampleRunID = sample.externalUUID }
        let name = CoordinatedContainerFileStore.workoutFilename(for: sample, timeZone: utc)
        try store.writeJSON(sample, to: workoutsDir.appendingPathComponent(name))
    }

    // Non-date-prefixed workout files: one newest, one ancient (2022).
    let customNewest = makeWorkout(activityType: "running", start: anchorDay.addingTimeInterval(12 * 3600))
    let customOldest = makeWorkout(
        activityType: "cycling",
        start: try #require(BulkheadHealthCodec.date(fromDayString: "2022-01-15", timeZone: utc))
    )
    try store.writeJSON(customNewest, to: workoutsDir.appendingPathComponent("0000-custom-newest.json"))
    try store.writeJSON(customOldest, to: workoutsDir.appendingPathComponent("0000-custom-oldest.json"))

    // Baseline brute-force scan.
    let bruteForce = try store.loadWorkouts(since: nil, activityType: nil, limit: nil)
    #expect(bruteForce.count == 125)
    #expect(bruteForce.first == customNewest)

    // 1. Bounded `since` across UTC-12 boundary skips ~100 older files while matching brute-force exactly.
    tracker.reset()
    let sinceDec1 = try store.loadWorkouts(since: dec1, activityType: nil, limit: nil)
    let expectedSinceDec1 = bruteForce.filter { $0.start >= dec1 }
    #expect(sinceDec1 == expectedSinceDec1)
    #expect(sinceDec1.contains(tzBoundary))
    #expect(tracker.count(inSubdirectory: "workouts") < 30)

    // 2. Exact UTC midnight `since` includes UTC-12 file ("2026-12-09_*") and excludes UTC+14 file ("2026-12-10_*").
    tracker.reset()
    let sinceDec10 = try store.loadWorkouts(since: anchorDay, activityType: nil, limit: nil)
    #expect(sinceDec10 == bruteForce.filter { $0.start >= anchorDay })
    #expect(sinceDec10.contains(tzWest))
    #expect(!sinceDec10.contains(tzEast))
    #expect(tracker.count(inSubdirectory: "workouts") < 18)

    // 3. `limit: 5` ignores samples + ancient non-date file, stops early, and matches brute-force prefix(5).
    tracker.reset()
    let top5 = try store.loadWorkouts(since: nil, activityType: nil, limit: 5)
    #expect(top5 == Array(bruteForce.prefix(5)))
    #expect(tracker.count(inSubdirectory: "workouts") < 22)

    // 4. `activityType` + `limit` stops early after matching cycling workouts only.
    tracker.reset()
    let top3Rides = try store.loadWorkouts(since: nil, activityType: "cycling", limit: 3)
    #expect(top3Rides == Array(bruteForce.filter { $0.activityType == "cycling" }.prefix(3)))
    #expect(tracker.count(inSubdirectory: "workouts") < 35)

    // 5. Direct UUID lookup reads 1 file for standard dated workouts, excludes samples, and falls back to non-standard files.
    tracker.reset()
    let foundMiddle = try store.loadWorkout(matchingID: targetMiddleID)
    #expect(foundMiddle?.externalUUID == targetMiddleID)
    #expect(tracker.count(inSubdirectory: "workouts") == 1)

    tracker.reset()
    let foundCustom = try store.loadWorkout(matchingID: customOldest.externalUUID)
    #expect(foundCustom == customOldest)
    #expect(tracker.count(inSubdirectory: "workouts") <= 2)

    tracker.reset()
    #expect(try store.loadWorkout(matchingID: sampleRunID) == nil)
    #expect(tracker.count(inSubdirectory: "workouts") <= 3)

    tracker.reset()
    #expect(try store.loadWorkout(matchingID: UUID()) == nil)
    #expect(tracker.count(inSubdirectory: "workouts") <= 2)
}

@Test func loadDaysAndJournalSkipOldFilesWithSamplesAndAlternateFilenames() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ballast-bounds-d-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }

    let tracker = ReadTracker()
    let store = CoordinatedContainerFileStore(rootURL: root, onCoordinatedRead: { tracker.record($0) })
    let utc = TimeZone.gmt
    let endDate = try #require(BulkheadHealthCodec.date(fromDayString: "2026-12-10", timeZone: utc))

    for offset in 0..<60 {
        let date = endDate.addingTimeInterval(-Double(offset) * 86_400)
        let day = BulkheadHealthCodec.dayString(from: date, timeZone: utc)
        try store.saveDailySummary(DailyHealthSummary(day: day, updatedAt: date, sleep: SleepSummary(totalHours: 7.5)))
    }
    // Add two newer legacy sample summaries + a non-date file with a real day.
    let sampleAnchor = endDate.addingTimeInterval(2 * 86_400 + 27_000)
    try store.saveDailySummary(makeSampleDaily(day: "2026-12-11", anchor: sampleAnchor))
    try store.saveDailySummary(makeSampleDaily(day: "2026-12-12", anchor: sampleAnchor))
    let altDaily = DailyHealthSummary(day: "2026-12-13", updatedAt: sampleAnchor, sleep: SleepSummary(totalHours: 8.1))
    try store.writeJSON(
        altDaily,
        to: root.appendingPathComponent(BulkheadContainerLayout.dailyMetricsDirectory).appendingPathComponent("0000-alternate.json")
    )

    let allDailies = try store.loadDailySummaries(days: nil, exactDay: nil)
    #expect(allDailies.count == 61)

    tracker.reset()
    let recent5 = try store.loadDailySummaries(days: 5, exactDay: nil)
    #expect(recent5 == Array(allDailies.prefix(5)))
    #expect(recent5.first == altDaily)
    #expect(tracker.count(inSubdirectory: "daily") <= 8)

    tracker.reset()
    let throughNov15 = try store.loadDailySummaries(days: 10, throughDay: "2026-11-15")
    #expect(throughNov15 == Array(allDailies.filter { $0.day <= "2026-11-15" }.prefix(10)))
    #expect(tracker.count(inSubdirectory: "daily") <= 12)

    // Journal entries with marker sample run + sample journal days + non-date file.
    let markerStart = endDate.addingTimeInterval(27_000)
    let markerRun = try makeSampleWorkout(1, start: markerStart)
    try store.writeJSON(
        markerRun,
        to: root.appendingPathComponent(BulkheadContainerLayout.workoutsDirectory)
            .appendingPathComponent(CoordinatedContainerFileStore.workoutFilename(for: markerRun, timeZone: utc))
    )
    for offset in 0..<40 {
        let date = endDate.addingTimeInterval(-Double(offset) * 86_400)
        let day = BulkheadHealthCodec.dayString(from: date, timeZone: utc)
        if offset == 2 || offset == 6 {
            try store.saveJournalEntry(JournalEntry(
                day: day,
                tags: [JournalTagEntry(tag: "sauna"), JournalTagEntry(tag: "magnesium")],
                note: "20m sauna + electrolytes",
                updatedAt: date
            ))
        } else {
            try store.saveJournalEntry(JournalEntry(day: day, tags: [JournalTagEntry(tag: "electrolytes")], updatedAt: date))
        }
    }
    let altJournal = JournalEntry(day: "2026-12-11", tags: [JournalTagEntry(tag: "travel")], updatedAt: markerStart)
    try store.writeJSON(
        altJournal,
        to: root.appendingPathComponent(BulkheadContainerLayout.journalDirectory).appendingPathComponent("0000-custom.json")
    )

    let allJournal = try store.loadJournalEntries(days: nil, exactDay: nil)
    #expect(allJournal.count == 39)

    tracker.reset()
    let recent5Journal = try store.loadJournalEntries(days: 5, exactDay: nil)
    #expect(recent5Journal == Array(allJournal.prefix(5)))
    #expect(tracker.count(inSubdirectory: "journal") <= 8)
}

@Test func syncStatusAndRouterAndCoordinatorBoundReadsAccurately() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ballast-bounds-r-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }

    let tracker = ReadTracker()
    let store = CoordinatedContainerFileStore(rootURL: root, onCoordinatedRead: { tracker.record($0) })
    let utc = TimeZone.gmt
    let router = BallastCommandRouter(store: store, timeZone: utc)
    let anchorDay = try #require(BulkheadHealthCodec.date(fromDayString: "2026-12-10", timeZone: utc))

    // Seed 180 days of workouts and 120 days of daily summaries + 30 journal entries (clean archive first).
    for offset in 0..<180 {
        let date = anchorDay.addingTimeInterval(-Double(offset) * 86_400 + 8 * 3600)
        let record = makeWorkout(activityType: offset.isMultiple(of: 2) ? "running" : "cycling", start: date)
        let name = CoordinatedContainerFileStore.workoutFilename(for: record, timeZone: utc)
        try store.writeJSON(
            record,
            to: root.appendingPathComponent(BulkheadContainerLayout.workoutsDirectory).appendingPathComponent(name)
        )
    }
    for offset in 0..<120 {
        let date = anchorDay.addingTimeInterval(-Double(offset) * 86_400)
        let day = BulkheadHealthCodec.dayString(from: date, timeZone: utc)
        try store.saveDailySummary(DailyHealthSummary(
            day: day,
            updatedAt: date,
            sleep: SleepSummary(totalHours: 7.4),
            recovery: RecoverySummary(hrvRMSSDMs: 62, hrvSampleContext: "native_sleep_rmssd", restingHeartRateBPM: 51)
        ))
    }
    for offset in 0..<30 {
        let date = anchorDay.addingTimeInterval(-Double(offset) * 86_400)
        let day = BulkheadHealthCodec.dayString(from: date, timeZone: utc)
        try store.saveJournalEntry(JournalEntry(day: day, tags: [JournalTagEntry(tag: "reading")], updatedAt: date))
    }

    // 1. Clean archive syncStatus() does zero workout/daily/journal file coordinations.
    tracker.reset()
    let cleanStatus = try router.syncStatus()
    #expect(cleanStatus.workoutsOnDisk == 180)
    #expect(cleanStatus.dailyDaysOnDisk == 120)
    #expect(cleanStatus.journalDaysOnDisk == 30)
    #expect(tracker.count(inSubdirectory: "workouts") == 0)
    #expect(tracker.count(inSubdirectory: "daily") == 0)
    #expect(tracker.count(inSubdirectory: "journal") == 0)

    // 2. explainRecovery matches brute-force engine identically while skipping older workouts.
    let bruteWorkouts = try store.loadWorkouts(since: nil, activityType: nil, limit: nil)
    let bruteDailies = try store.loadDailySummaries(days: nil, exactDay: nil)
    let engine = BallastPhysiologyEngine(timeZone: utc)
    let bruteExplanation = engine.explainRecovery(targetDay: "2026-12-10", dailySummaries: bruteDailies, workouts: bruteWorkouts)

    tracker.reset()
    let boundedExplanation = try router.explainRecovery(day: "2026-12-10", referenceDate: anchorDay)
    #expect(boundedExplanation == bruteExplanation)
    #expect(tracker.count(inSubdirectory: "workouts") < 105)
    #expect(tracker.count(inSubdirectory: "daily") <= 90)

    // 3. todayData skips older workouts beyond the 90-day physiology window.
    tracker.reset()
    let today = try router.todayData(referenceDate: anchorDay)
    #expect(today.recent.count == 25)
    #expect(today.recent == Array(bruteWorkouts.prefix(25)))
    #expect(tracker.count(inSubdirectory: "workouts") < 105)

    // 4. TrainingCoordinator skips historical archive for upcoming slots and reads zero workouts when none need auto-linking.
    let coordinator = WorkoutInboxProcessor(store: store, scheduler: NoopScheduler(), deviceID: UUID())
    let upcoming = TrainingSlot(day: "2026-12-12", time: "08:00", title: "Easy Run", activity: "running")
    try await coordinator.save([.put(upcoming)], baseRevision: 0, now: anchorDay)
    tracker.reset()
    _ = try await coordinator.processInbox(now: anchorDay)
    // 60-day safety margin around active slots/programs skips >110 of 180 older historical workouts.
    #expect(tracker.count(inSubdirectory: "workouts") < 70)

    try await coordinator.save([.cancel(upcoming.id)], baseRevision: try router.trainingCalendar().revision, now: anchorDay)
    tracker.reset()
    _ = try await coordinator.processInbox(now: anchorDay)
    #expect(tracker.count(inSubdirectory: "workouts") == 0)

    // 5. Adding legacy demo files keeps syncStatus counts exact without decoding all 180 real workouts.
    let markerStart = anchorDay.addingTimeInterval(27_000)
    for number in [1, 2, 1003, 1006] {
        let sample = try makeSampleWorkout(number, start: markerStart)
        let name = CoordinatedContainerFileStore.workoutFilename(for: sample, timeZone: utc)
        try store.writeJSON(
            sample,
            to: root.appendingPathComponent(BulkheadContainerLayout.workoutsDirectory).appendingPathComponent(name)
        )
    }
    try store.saveDailySummary(makeSampleDaily(day: "2026-12-11", anchor: markerStart))
    try store.saveJournalEntry(JournalEntry(
        day: "2026-12-08",
        tags: [JournalTagEntry(tag: "sauna"), JournalTagEntry(tag: "magnesium")],
        note: "20m sauna + electrolytes",
        updatedAt: markerStart
    ))

    tracker.reset()
    #expect(try store.countWorkouts() == 180)
    #expect(tracker.count(inSubdirectory: "workouts") == 4)

    tracker.reset()
    let mixedStatus = try router.syncStatus()
    #expect(mixedStatus.workoutsOnDisk == 180)
    #expect(mixedStatus.dailyDaysOnDisk == 120)
    #expect(mixedStatus.journalDaysOnDisk == 29)
    // 4 sample workout candidates + 1 marker check triggered by the matching sample journal entry.
    #expect(tracker.count(inSubdirectory: "workouts") <= 6)
    #expect(tracker.count(inSubdirectory: "daily") <= 46)
    #expect(tracker.count(inSubdirectory: "journal") <= 5)
}

@Test func syntheticThousandWorkoutArchiveBenchmark() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ballast-bench-1k-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }

    let tracker = ReadTracker()
    let store = CoordinatedContainerFileStore(rootURL: root, onCoordinatedRead: { tracker.record($0) })
    let router = BallastCommandRouter(store: store, timeZone: .gmt)
    let workoutsDir = root.appendingPathComponent(BulkheadContainerLayout.workoutsDirectory, isDirectory: true)
    try FileManager.default.createDirectory(at: workoutsDir, withIntermediateDirectories: true)

    let encoder = BulkheadHealthCodec.makeEncoder()
    let now = try #require(BulkheadHealthCodec.date(fromDayString: "2026-12-13", timeZone: .gmt)).addingTimeInterval(9 * 3600)
    var targetMiddleID = UUID()

    // Seed 1,000 workouts spanning ~4 years (one every ~1.4 days from 2023 to 2026).
    for idx in 0..<1_000 {
        let start = now.addingTimeInterval(-Double(idx) * 34 * 3600)
        let id = UUID()
        if idx == 500 { targetMiddleID = id }
        let record = makeWorkout(id: id, activityType: idx.isMultiple(of: 3) ? "cycling" : "running", start: start)
        let filename = CoordinatedContainerFileStore.workoutFilename(for: record, timeZone: .gmt)
        let data = try encoder.encode(record)
        try data.write(to: workoutsDir.appendingPathComponent(filename))
    }

    let clock = ContinuousClock()
    let since14d = now.addingTimeInterval(-14 * 86_400)

    // Bounded query: loadWorkouts(since: 14d, limit: 10)
    tracker.reset()
    let boundedStart = clock.now
    let bounded = try store.loadWorkouts(since: since14d, activityType: nil, limit: 10)
    let boundedElapsed = boundedStart.duration(to: clock.now)
    let boundedReads = tracker.count(inSubdirectory: "workouts")

    #expect(bounded.count == 10)
    #expect(boundedReads <= 16)
    #expect(boundedElapsed < .seconds(2))

    // Direct lookup by UUID
    tracker.reset()
    let lookupStart = clock.now
    let found = try store.loadWorkout(matchingID: targetMiddleID)
    let lookupElapsed = lookupStart.duration(to: clock.now)
    #expect(found?.externalUUID == targetMiddleID)
    #expect(tracker.count(inSubdirectory: "workouts") == 1)
    #expect(lookupElapsed < .seconds(1))

    // Fast syncStatus count
    tracker.reset()
    let statusStart = clock.now
    let status = try router.syncStatus()
    let statusElapsed = statusStart.duration(to: clock.now)
    #expect(status.workoutsOnDisk == 1_000)
    #expect(tracker.count(inSubdirectory: "workouts") == 0)
    #expect(statusElapsed < .seconds(1))

    // Full archive baseline for exact parity check
    tracker.reset()
    let fullStart = clock.now
    let all = try store.loadWorkouts(since: nil, activityType: nil, limit: nil)
    let fullElapsed = fullStart.duration(to: clock.now)
    #expect(all.count == 1_000)
    #expect(tracker.count(inSubdirectory: "workouts") == 1_000)
    #expect(bounded == Array(all.filter { $0.start >= since14d }.prefix(10)))
    #expect(fullElapsed >= .zero)
}

@Test func reviewFixesClampLimitsHandleDistantPastCorruptFilesSparseDailiesAndDuplicateUUIDs() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ballast-review-fixes-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }

    let store = CoordinatedContainerFileStore(rootURL: root)
    let router = BallastCommandRouter(store: store, timeZone: .gmt)
    let workoutsDir = root.appendingPathComponent(BulkheadContainerLayout.workoutsDirectory, isDirectory: true)
    let dailyDir = root.appendingPathComponent(BulkheadContainerLayout.dailyMetricsDirectory, isDirectory: true)
    try FileManager.default.createDirectory(at: workoutsDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: dailyDir, withIntermediateDirectories: true)

    let encoder = BulkheadHealthCodec.makeEncoder()
    let now = try #require(BulkheadHealthCodec.date(fromDayString: "2026-12-13", timeZone: .gmt)).addingTimeInterval(9 * 3600)

    // 1. Duplicate-UUID workout across shifted day filenames -> newest-dated file wins.
    let dupID = UUID()
    let olderDup = makeWorkout(id: dupID, activityType: "running", start: now.addingTimeInterval(-48 * 3600))
    let newerDup = makeWorkout(id: dupID, activityType: "cycling", start: now.addingTimeInterval(-24 * 3600))
    try encoder.encode(olderDup).write(to: workoutsDir.appendingPathComponent("2026-12-11_\(dupID.uuidString.lowercased()).json"))
    try encoder.encode(newerDup).write(to: workoutsDir.appendingPathComponent("2026-12-12_\(dupID.uuidString.lowercased()).json"))

    let matched = try store.loadWorkout(matchingID: dupID)
    #expect(matched?.activityType == "cycling")

    // 2. Date.distantPast must not wrap into BCE and drop records; Int.max limit/days must not over-allocate or crash.
    let allViaDistantPast = try store.loadWorkouts(since: .distantPast, activityType: nil, limit: Int.max)
    #expect(allViaDistantPast.count == 2)
    let allDailiesMax = try store.loadDailySummaries(days: Int.max, exactDay: nil)
    #expect(allDailiesMax.isEmpty)

    // 3. 1-byte corrupt JSON ("{") must not inflate fast counts.
    try Data("{".utf8).write(to: workoutsDir.appendingPathComponent("2026-12-13_\(UUID().uuidString.lowercased()).json"))
    try Data("{".utf8).write(to: dailyDir.appendingPathComponent("2026-12-13.json"))
    #expect(try store.countWorkouts() == 2)
    #expect(try store.countDailySummaries() == 0)

    // 4. Sparse dailies (3 days) still preserve the full 90-day workout lookback window in todayData/trends.
    for offset in 0..<3 {
        let day = BulkheadHealthCodec.dayString(from: now.addingTimeInterval(-Double(offset) * 86_400), timeZone: .gmt)
        try store.saveDailySummary(DailyHealthSummary(day: day, recovery: .init(hrvSDNNMs: 68, restingHeartRateBPM: 52)))
    }
    let oldRun = makeWorkout(id: UUID(), activityType: "running", start: now.addingTimeInterval(-45 * 86_400))
    try store.saveWorkout(oldRun)
    let today = try router.todayData(day: "2026-12-13", referenceDate: now)
    #expect(today.recent.contains { $0.externalUUID == oldRun.externalUUID })
}
