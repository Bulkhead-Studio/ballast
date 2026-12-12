// DailyScoreTests — Check the batched history calculation against independent daily snapshots.
// INVARIANT: Future activity cannot influence yesterday. Keep HRV sources distinct.
// WHY: Today, trends and journal reuse the same physiology without replaying every full dashboard.
import Foundation
import Testing
@testable import BulkheadHealth

@Test func batchedScoresMatchIndividualReadingsAcrossNights() throws {
    let reference = try #require(BulkheadHealthCodec.date(fromDayString: "2026-10-01", timeZone: .gmt))
    var days = [DailyHealthSummary]()
    var workouts = [WorkoutDeltaRecord]()
    for index in 0..<83 {
        let date = reference.addingTimeInterval(Double(index) * 86400)
        let key = BulkheadHealthCodec.dayString(from: date, timeZone: .gmt)
        let recovery = RecoverySummary(hrvSDNNMs: 46 + Double(index % 6), restingHeartRateBPM: 54 + Double(index % 4))
        days.append(.init(day: key, sleep: SleepSummary(totalHours: 6 + Double(index % 4)), recovery: recovery))
        if index.isMultiple(of: 2) {
            workouts.append(.init(externalUUID: UUID(), activityType: "running", start: date,
                end: date.addingTimeInterval(2400), durationSeconds: 2400, distanceMeters: 7000, averageHeartRateBPM: 156))
        }
    }
    let engine = BallastPhysiologyEngine(timeZone: .gmt)
    let report = engine.evaluateTrends(days: 14, dailySummaries: days.reversed(), workouts: workouts)
    #expect(report.points.count == 14)
    for point in report.points {
        let day = engine.evaluateCockpit(targetDay: point.day, dailySummaries: days, workouts: workouts)
        #expect(day.recovery?.score == point.recoveryScore)
        #expect(day.sleep?.score == point.sleepScore)
        #expect(day.strain.score == point.strainScore)
        let explanation = engine.explainRecovery(targetDay: point.day, dailySummaries: days, workouts: workouts)
        #expect(explanation == BallastPhysiologyEngine.explanation(for: day))
    }
}
