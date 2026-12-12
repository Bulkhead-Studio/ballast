// BallastVitalsTrendTests — Synthetic histories with known one-night events and lasting shifts.
// INVARIANT: Confirmations affect future references only. Health Monitor and sleep retain raw input.
// WHY: Comparing both modes on the same dates catches inadvertent changes to unrelated scores.

import Foundation
import Testing
@testable import BulkheadHealth

private func night(
    _ offset: Int, rmssd: Double? = 60, context: String = "native_sleep_rmssd",
    sdnn: Double? = nil, rhr: Double = 52, sick: Bool = false
) -> DailyHealthSummary {
    let bed = Date(timeIntervalSinceReferenceDate: Double(offset) * 86400)
    let hours = sick ? 4.0 : 8.0
    let wake = bed.addingTimeInterval(hours * 3600)
    return DailyHealthSummary(
        day: BulkheadHealthCodec.dayString(from: bed, timeZone: .gmt), updatedAt: wake,
        sleep: SleepSummary(totalHours: hours, bedtime: bed, wakeTime: wake,
                            asleepEpochIntervals: [SleepEpochInterval(start: bed, end: wake)]),
        recovery: RecoverySummary(
            hrvSDNNMs: sdnn, hrvRMSSDMs: sick ? 20 : rmssd, hrvSampleContext: context,
            restingHeartRateBPM: sick ? 68 : rhr, respiratoryRateBPM: sick ? 18 : 14,
            oxygenSaturationPercent: sick ? 93 : 98, wristTemperatureCelsius: sick ? 37.4 : 36.4
        ),
        activity: DailyActivitySummary(steps: 8_000, activeEnergyKcal: 450)
    )
}

private let protectedEngine = BallastPhysiologyEngine(timeZone: .gmt, vitalsOutlierDiscovery: true)

@Test func acuteNightRemainsRawAndCannotSeeTheNextDay() throws {
    let standard = BallastPhysiologyEngine(timeZone: .gmt)
    let history = (0..<65).map { night($0) }
    let event = night(65, sick: true)
    let next = night(66)
    let days = history + [event]
    let run = WorkoutDeltaRecord(
        externalUUID: UUID(), activityType: "running", start: event.updatedAt,
        end: event.updatedAt.addingTimeInterval(1800), durationSeconds: 1800,
        distanceMeters: 5000, averageHeartRateBPM: 155
    )
    let later = WorkoutDeltaRecord(
        externalUUID: UUID(), activityType: "running", start: next.updatedAt,
        end: next.updatedAt.addingTimeInterval(3000), durationSeconds: 3000, distanceMeters: 10000
    )
    let raw = standard.evaluateCockpit(targetDay: event.day, dailySummaries: days, workouts: [run])
    let today = protectedEngine.evaluateCockpit(targetDay: event.day, dailySummaries: days,
                                               workouts: [run], generatedAt: event.updatedAt)
    let replay = protectedEngine.evaluateCockpit(targetDay: event.day, dailySummaries: days + [next],
                                                workouts: [run, later], generatedAt: event.updatedAt)
    #expect(today == replay)
    #expect(today.healthMonitor == raw.healthMonitor)
    #expect(today.healthMonitor.status == .alert)
    #expect(today.healthMonitor.outOfRangeCount == 5)
    #expect(today.recovery == raw.recovery)
    #expect(today.recovery?.band == .red)
    #expect(today.recovery?.drivers.first?.value == 20)
    #expect(today.sleep == raw.sleep)
    #expect(today.sleep?.totalHours == 4)
    #expect(today.strain == raw.strain)
    #expect(raw.vitalsBaselines == nil)

    let tomorrow = protectedEngine.explainRecovery(targetDay: next.day, dailySummaries: days + [next], workouts: [run])
    let baselines = try #require(tomorrow.vitalsBaselines)
    #expect(baselines.count == 5)
    #expect(baselines.allSatisfy { $0.withheldCount == 1 && $0.sampleCount == 59 })
    #expect(baselines.first { $0.metric == "hrv_native_rmssd" }?.median == 60)
    let preConfirmation = protectedEngine.evaluateTrends(days: 7, dailySummaries: days, workouts: [run])
    #expect(preConfirmation.vitals?.series.first?.markers.last?.confirmation == "pending")
    let after = protectedEngine.evaluateTrends(days: 7, dailySummaries: days + [next], workouts: [run, later], includeHealthspan: false)
    let unfiltered = standard.evaluateTrends(days: 7, dailySummaries: days + [next], workouts: [run, later])
    #expect(unfiltered.vitals == nil)
    #expect(after.healthspan == nil)
    #expect(after.sleepRegularityIndex == unfiltered.sleepRegularityIndex)
    #expect(after.latestACWR == unfiltered.latestACWR)
    #expect(after.points.first { $0.day == event.day } == preConfirmation.points.last)
    #expect(after.vitals?.series.first?.markers.last?.confirmation == "confirmedTransient")
    let summaries = try #require(after.vitals?.series.first?.summaries)
    #expect(summaries.map(\.days) == [30, 60])
    #expect(summaries.allSatisfy { $0.rawMean < 60 && $0.typicalMean == 60 && $0.typicalCount == $0.days - 1 })
}

@Test func sustainedShiftsReturnToCalibrationOnlyAfterConfirmation() throws {
    let history = (0..<30).map { night($0) }
    let shift = (30..<35).map { night($0, rhr: 65) }
    let days = history + shift
    func references(for day: String) throws -> [VitalsBaseline] {
        let result = protectedEngine.explainRecovery(targetDay: day, dailySummaries: days, workouts: [])
        return try #require(result.vitalsBaselines)
    }
    let pending = try references(for: shift[1].day)
    #expect(pending.first { $0.metric == "resting_heart_rate" }?.withheldCount == 1)
    #expect(pending.first { $0.metric == "hrv_native_rmssd" }?.withheldCount == 0)
    #expect(pending.first { $0.metric == "hrv_native_rmssd" }?.sampleCount == 31)
    let before = try references(for: shift[3].day)
    let confirmed = try references(for: shift[4].day)
    #expect(before.first { $0.metric == "resting_heart_rate" }?.sampleCount == 30)
    #expect(confirmed.first { $0.metric == "resting_heart_rate" }?.sampleCount == 31)
    let trends = protectedEngine.evaluateTrends(days: 7, dailySummaries: days, workouts: [])
    let markers = trends.vitals?.series.first { $0.metric == "resting_heart_rate" }?.markers
    #expect(markers?.first?.confirmation == "confirmedSustained")
}

@Test func sparseHRVSourcesUseIndependentCivilDayWindows() throws {
    let old = (0..<20).map { night($0) }
    let native = (70..<75).map { night($0, rmssd: 50) }
    let derived = (75..<80).map { night($0, rmssd: 95, context: "sleep_rmssd") }
    let sdnn = (80..<85).map { night($0, rmssd: nil, context: "sleep_sdnn", sdnn: 130) }
    let last = night(85, rmssd: 53, sdnn: 135)
    let all = old + native + derived + sdnn + [last]
    let result = protectedEngine.explainRecovery(targetDay: last.day, dailySummaries: all, workouts: [])
    let references = try #require(result.vitalsBaselines?.filter { $0.metric.hasPrefix("hrv_") })
    #expect(references.map(\.sampleCount) == [5, 5, 5])
    #expect(references.map(\.median) == [50, 95, 130])
    #expect(result.drivers.first?.baseline == 50)
    #expect(result.drivers.first?.value == 53)
    let trends = protectedEngine.evaluateTrends(days: 16, dailySummaries: all, workouts: [])
    #expect(trends.points[0].hrvSeries == "hrv_native_rmssd")
    #expect(trends.points[5].hrvSeries == "hrv_rmssd")
    #expect(trends.points[10].hrvSeries == "hrv_sdnn")
    #expect(trends.points[15].hrvMs == 53)
}

@Test func weeklyRhythmIncludesEvenClassifiedDipsAndRequiresWeekdayCoverage() throws {
    // 2001-01-01 is Monday. Add a gentle drift and large Sunday dips.
    let days = (0..<60).map { i in
        night(i, rmssd: 68 + Double(i) * 0.1 - (i % 7 == 6 ? 25 : 0))
    }
    let trends = protectedEngine.evaluateTrends(days: 7, dailySummaries: days, workouts: [])
    let hrv = try #require(trends.vitals?.series.first)
    let rhythm = try #require(hrv.rhythm)
    #expect(rhythm.troughOffset < -10)
    #expect(rhythm.weeksAnalyzed == 8)
    #expect(hrv.markers.contains { $0.kind == "dip" })
    let sparse = days.enumerated().filter { $0.offset % 7 != 6 }.map(\.element)
    let missing = protectedEngine.evaluateTrends(days: 7, dailySummaries: sparse, workouts: [])
    #expect(missing.vitals?.series.first?.rhythm == nil)
}
