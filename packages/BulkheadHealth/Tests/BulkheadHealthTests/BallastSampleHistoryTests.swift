// BallastSampleHistoryTests — Reproduce the old mixed store in a private temporary folder.
// INVARIANT: Preserve files, edited entries and real recordings that happen to share a name.
// WHY: Exact-day queries, bounded history and score computation must agree across clients.

import Foundation
import Testing
@testable import BulkheadHealth

private func sampleRun(_ number: Int, start: Date, id: UUID? = nil) throws -> WorkoutDeltaRecord {
    let sampleID = try #require(UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", number)))
    let title: String, duration: Double, distance: Double, bpm: Double
    switch number {
    case 1: (title, duration, distance, bpm) = ("Tempo 4×1K", 2640, 8200, 164)
    case 2: (title, duration, distance, bpm) = ("Sunday 10K", 2790, 10040, 158)
    case 1006, 1012, 1018, 1024, 1030: (title, duration, distance, bpm) = ("Zone 2 Ride", 3300, 24500, 142)
    default: (title, duration, distance, bpm) = ("Aerobic 6K", 2100, 6200, 152)
    }
    return WorkoutDeltaRecord(
        externalUUID: id ?? sampleID, activityType: title == "Zone 2 Ride" ? "cycling" : "running",
        brandName: title, start: start, end: start.addingTimeInterval(duration), durationSeconds: duration,
        distanceMeters: distance, averageHeartRateBPM: bpm, sourceName: "Apple Watch"
    )
}

@Test func demoNeverEntersHistoryCountsScoresOrLimits() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let router = BallastCommandRouter(store: store)
    let start = try #require(BulkheadHealthCodec.date(fromDayString: "2026-12-10")).addingTimeInterval(27000)
    for number in [1, 2, 1003, 1006, 1009, 1012, 1015, 1018, 1021, 1024, 1027, 1030, 1033] {
        try store.saveWorkout(sampleRun(number, start: start))
    }
    try store.saveSyncStatus(SyncStatusRecord(
        lastSyncStartedAt: start, lastSyncCompletedAt: start, lastSuccessAt: start,
        workoutsSyncedCount: 2, dailyDaysSyncedCount: 35, backgroundDeliveryEnabled: true, deviceName: "Sample Dataset"
    ))
    #expect(try router.workouts().isEmpty)
    #expect(try router.cockpitSnapshot(day: "2026-12-10").strain.workoutCount == 0)
    #expect(try router.syncStatus().status == nil)
    let real = try sampleRun(1003, start: start.addingTimeInterval(-3600), id: UUID())
    try store.saveWorkout(real)
    #expect(try router.workouts(limit: 1) == [real])
    #expect(try router.cockpitSnapshot(day: "2026-12-10").strain.workoutCount == 1)
    #expect(try router.syncStatus().workoutsOnDisk == 1)
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("workouts").path).count == 14)
}

@Test func demoSummariesAndHabitsRequireSpecificEvidenceAndLeaveRealEditsVisible() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let router = BallastCommandRouter(store: store)
    let day = "2026-12-10"
    let start = try #require(BulkheadHealthCodec.date(fromDayString: day)).addingTimeInterval(27000)
    let real = DailyHealthSummary(day: "2026-12-09", updatedAt: start, sleep: SleepSummary(totalHours: 7, efficiencyPercent: 96.4))
    try store.saveDailySummary(real)
    try store.saveDailySummary(DailyHealthSummary(
        day: day, updatedAt: start, sleep: SleepSummary(totalHours: 7.3, wakeTime: start, efficiencyPercent: 96.4),
        recovery: RecoverySummary(hrvSampleContext: "native_sleep_rmssd", oxygenSaturationPercent: 98.2),
        bodyComposition: BodyCompositionSummary(measuredAt: start.addingTimeInterval(900), sourceName: "Tare"),
        nutrition: NutritionSummary(energyKcal: 2320, proteinGrams: 176, carbohydratesGrams: 235, fatGrams: 72)
    ))
    #expect(try router.dailySummaries(exactDay: day).isEmpty)
    #expect(try router.dailySummaries(days: 1) == [real])
    #expect(try router.cockpitSnapshot().day == real.day)

    let note = JournalEntry(day: "2026-12-08", tags: [JournalTagEntry(tag: "sauna"), JournalTagEntry(tag: "magnesium")],
                            note: "20m sauna + electrolytes", updatedAt: start.addingTimeInterval(-132240))
    let gram = GramSiblingDailyContext(day: "2026-12-06", alcoholPoints: 2, mealCount: 3, updatedAt: start)
    try store.saveJournalEntry(note)
    try store.saveGramSiblingContext(gram)
    #expect(try router.journalEntries().count == 2)
    try store.saveWorkout(sampleRun(1, start: start))
    #expect(try router.journalEntries().isEmpty)
    #expect(try router.journalEntries(exactDay: note.day).isEmpty)
    #expect(try router.journalEntries(exactDay: gram.day).isEmpty)

    try store.saveJournalEntry(JournalEntry(day: note.day, tags: note.tags, note: "My entry", updatedAt: start))
    try store.saveGramSiblingContext(GramSiblingDailyContext(day: gram.day, alcoholPoints: 2, mealCount: 3,
                                                           updatedAt: start.addingTimeInterval(-4 * 86400)))
    #expect(try router.journalEntries().count == 2)
    #expect(try router.journalEntries(exactDay: note.day).first?.note == "My entry")
    let updated = DailyHealthSummary(day: day, updatedAt: start, sleep: SleepSummary(totalHours: 8))
    try store.saveDailySummary(updated)
    #expect(try router.dailySummaries(exactDay: day) == [updated])
}
