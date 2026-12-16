// StepHistoryTests — Verify the readings and comparisons shown by the activity dashboard.
// INVARIANT: Step access follows training and recovery only. No access is requested by the dashboard.
// WHY: Steps can legitimately be zero or absent, and calendar days need not contain 24 hours.

import Foundation
import HealthKit
import Testing
@testable import BulkheadHealth

@Test func stepHistoryHonorsFeatureSelectionAndReadOnlyDelivery() async throws {
    let steps = HKQuantityType(.stepCount)
    for recovery in [false, true] {
        for running in [false, true] {
            for strength in [false, true] {
                for nutrition in BallastFeatures.Nutrition.allCases {
                    let features = BallastFeatures(recovery: recovery, strength: strength, running: running,
                                                   scale: true, nutrition: nutrition)
                    let read = BallastHealthKitPermissions.readTypes(for: features)
                    #expect(read.contains(steps) == (recovery || running || strength))
                }
            }
        }
    }
    let listeners = BallastHealthKitPermissions.observedSampleTypes().filter { $0.type == steps }
    #expect(listeners.count == 1 && listeners.first?.frequency == .hourly)
    #expect(!BallastHealthKitPermissions.phase2StrengthWriteTypes().contains(steps))
    let disabled = LiveHealthKitDataSource()
    let result = try await disabled.fetchStepHistory()
    #expect(result.today == nil && result.window(days: 365).loggedDays == 0)
}

@Test func stepHistoryKeepsZerosAndReplacesReadingsOnRefresh() throws {
    let start = try #require(BulkheadHealthCodec.date(fromDayString: "2026-10-10", timeZone: .gmt))
    let now = start.addingTimeInterval(3600)
    let totals: [Date: Int] = [
        start.addingTimeInterval(-4 * 86400): -1,
        start.addingTimeInterval(-3 * 86400): Int.max,
        start.addingTimeInterval(-2 * 86400): 0,
        start: 20,
        now: 100,
        now.addingTimeInterval(60): 110
    ]
    let original = StepHistory(now: now, dailyTotals: totals, timeZone: .gmt)
    let week = original.window(days: 7)
    #expect(week.days.map(\.steps) == [nil, nil, nil, nil, 0, nil, 100])
    #expect(original.today == 100 && week.total == 100 && week.average == 50)
    #expect(week.loggedDays == 2 && week.best?.date == start)
    #expect(week.change == nil && week.comparedDays == 0)
    let zero = StepHistory(now: now, dailyTotals: [start: 0], timeZone: .gmt)
    #expect(zero.today == 0 && zero.window(days: 1).average == 0)
    let cleared = StepHistory(now: now, timeZone: .gmt).window(days: 30)
    #expect(cleared.days.count == 30 && cleared.loggedDays == 0)
    #expect(cleared.total == nil && cleared.average == nil && cleared.best == nil)
}

@Test func stepHistoryUsesPairedCompleteDaysAcrossWindows() throws {
    let now = try #require(BulkheadHealthCodec.date(fromDayString: "2026-12-15", timeZone: .gmt))
    func day(_ offset: Int) -> Date { now.addingTimeInterval(Double(offset) * 86400) }
    for length in [7, 30, 90] {
        let history = StepHistory(now: now, dailyTotals: [
            day(1 - 2 * length): 500,
            day(1 - length): 1000,
            day(-1 - length): 900,
            day(-1): 0,
            day(-3): 11000,
            day(-4 - length): 22000,
            day(-length): 18000,
            now: 25
        ], timeZone: .gmt)
        let window = history.window(days: length)
        #expect(window.days.count == length && window.days.first?.date == day(1 - length))
        #expect(window.total == 12025 && window.loggedDays == 4)
        #expect(window.best?.date == day(-3))
        // The +500 and −900 differences are the only completed pairs.
        #expect(window.change == -200 && window.comparedDays == 2)
    }
    let full = StepHistory(now: now, dailyTotals: [day(-365): 8000, day(-364): 2000], timeZone: .gmt)
    #expect(full.window(days: 365).total == 2000)
    #expect(full.window(days: 365).change == nil)
    #expect(full.window(days: Int.max).days.count == 365)
    #expect(full.window(days: 0).days.count == 1)
}

@Test func stepHistoryFollowsLocalDayBoundariesAcrossClockChanges() throws {
    let zone = try #require(TimeZone(identifier: "America/New_York"))
    for (day, hours) in [("2026-03-09", 23), ("2026-11-02", 25)] {
        let start = try #require(BulkheadHealthCodec.date(fromDayString: day, timeZone: zone))
        let history = StepHistory(now: start.addingTimeInterval(60), dailyTotals: [
            start.addingTimeInterval(-1): 7600, start: 12
        ], timeZone: zone)
        #expect(history.days.count == 365 && Set(history.days.map(\.id)).count == 365)
        let pair = history.window(days: 2).days
        #expect(pair.map(\.steps) == [7600, 12])
        #expect(pair.map(\.isToday) == [false, true])
        #expect(pair[1].date.timeIntervalSince(pair[0].date) == Double(hours * 3600))
    }
}

@Test func rollingStepsRequireSevenRecordedFinishedDaysAndRestartAfterGaps() throws {
    let now = try #require(BulkheadHealthCodec.date(fromDayString: "2026-11-01", timeZone: .gmt))
    let totals = Dictionary(uniqueKeysWithValues: (0...15).filter { $0 != 8 }.map {
        (now.addingTimeInterval(Double(-$0 * 86400)), $0 * 100)
    })
    let graph = StepHistory(now: now, dailyTotals: totals, timeZone: .gmt).window(days: 30).rollingWeek
    #expect(graph.map(\.average) == [1_200, 400])
    #expect(graph.first?.segment != graph.last?.segment)
    #expect(graph.last?.id == now.addingTimeInterval(-86400))
}
