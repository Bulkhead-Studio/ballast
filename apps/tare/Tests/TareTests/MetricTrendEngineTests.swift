// MetricTrendEngineTests.swift — Unit tests for 7-day rolling averages, multi-period deltas, 30-day projections, and window paging.
// INVARIANT: Uses strictly synthetic deterministic UTC fixtures (zero personal health records).
// WHY: Proves exact Bevel-equivalent trend math across all 5 Apple Health Body Measurements and prevents fabricated projections on short histories.

import BulkheadSignals
import Foundation
import Testing
@testable import Tare

@Suite("MetricTrendEngine")
struct MetricTrendEngineTests {
    private static var utcCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    private static let anchorDay: Date = {
        var comps = DateComponents()
        comps.year = 2026
        comps.month = 12
        comps.day = 9
        comps.hour = 8
        comps.minute = 0
        return utcCalendar.date(from: comps)!
    }()

    private func makeEntry(
        dayOffset: Int,
        hourOffset: Int = 0,
        weightKg: Double,
        bodyFatPercent: Double? = nil,
        leanMassKg: Double? = nil,
        bmi: Double? = nil,
        waistCm: Double? = nil
    ) -> HealthWeighIn {
        let cal = Self.utcCalendar
        let dayDate = cal.date(byAdding: .day, value: dayOffset, to: Self.anchorDay)!
        let date = cal.date(byAdding: .hour, value: hourOffset, to: dayDate)!
        return HealthWeighIn(
            id: UUID(),
            date: date,
            weightKg: weightKg,
            bodyFatPercent: bodyFatPercent,
            bmi: bmi,
            leanMassKg: leanMassKg,
            waistCm: waistCm,
            sourceName: "Tare",
            isOwnedByTare: true,
            capturedInBackground: false,
            ownedSampleUUIDs: [],
            externalUUID: nil
        )
    }

    @Test func scaleStripOnlyAppearsWithContent() {
        let entries = [makeEntry(dayOffset: -1, weightKg: 76.30), makeEntry(dayOffset: 0, weightKg: 76.26)]
        func summary(_ count: Int, goal: WeightGoal = .disabled) -> ScaleSummary {
            let analysis = BodyMeasurementTrendEngine.analyze(
                entries.prefix(count).map(\.measurement), metric: .weight, calendar: Self.utcCalendar
            )
            return ScaleSummary(analysis: analysis, goal: goal, version: 1)
        }
        #expect(!summary(0).showsStrip)
        #expect(!summary(1).showsStrip)
        let goal = WeightGoal(isEnabled: true, targetWeightKg: 75, startDate: entries[0].date)
        #expect(summary(1, goal: goal).hasComparison)
        #expect(!summary(1, goal: goal).hasPaceOrTrend)
        #expect(summary(2).showsStrip)
        #expect(summary(2).sparkline.count == 2)
    }

    @Test func dailyAggregationAndSevenDayRollingAverageWeightEachDayEqually() {
        let cal = Self.utcCalendar
        // Day -7 has 3 readings averaging 80.0 (must count as 1 day, not 3).
        // Day -5 has 1 reading: 79.0.
        // Day -1 has 2 readings averaging 78.0.
        // Day 0 has 1 reading: 77.0.
        // Deliberately pass unsorted entries to verify input-order independence.
        let entries = [
            makeEntry(dayOffset: 0, hourOffset: 1, weightKg: 77.0),
            makeEntry(dayOffset: -7, hourOffset: 0, weightKg: 79.6),
            makeEntry(dayOffset: -7, hourOffset: 4, weightKg: 80.4),
            makeEntry(dayOffset: -7, hourOffset: 9, weightKg: 80.0),
            makeEntry(dayOffset: -1, hourOffset: 0, weightKg: 77.5),
            makeEntry(dayOffset: -5, hourOffset: 2, weightKg: 79.0),
            makeEntry(dayOffset: -1, hourOffset: 8, weightKg: 78.5)
        ]

        let analysis = BodyMeasurementTrendEngine.analyze(entries.map(\.measurement), metric: .weight, calendar: cal)
        #expect(analysis.dailyPoints.count == 4)

        // Day -7: daily avg = 80.0 (3 samples), rolling window [-13...-7] -> [80.0] = 80.0
        #expect(analysis.dailyPoints[0].sampleCount == 3)
        #expect(abs(analysis.dailyPoints[0].rawValue - 80.0) < 1e-9)
        #expect(abs(analysis.dailyPoints[0].rollingAverage - 80.0) < 1e-9)

        // Day -5: daily avg = 79.0 (1 sample), rolling window [-11...-5] -> [80.0, 79.0] = 79.5
        #expect(analysis.dailyPoints[1].sampleCount == 1)
        #expect(abs(analysis.dailyPoints[1].rollingAverage - 79.5) < 1e-9)

        // Day -1: daily avg = 78.0 (2 samples), rolling window [-7...-1] (inclusive!) -> [80.0, 79.0, 78.0] = 79.0
        #expect(analysis.dailyPoints[2].sampleCount == 2)
        #expect(abs(analysis.dailyPoints[2].rawValue - 78.0) < 1e-9)
        #expect(abs(analysis.dailyPoints[2].rollingAverage - 79.0) < 1e-9)

        // Day 0: daily avg = 77.0, rolling window [-6...0] excludes Day -7 -> [79.0, 78.0, 77.0] = 78.0
        #expect(analysis.dailyPoints[3].sampleCount == 1)
        #expect(abs(analysis.dailyPoints[3].rollingAverage - 78.0) < 1e-9)
    }

    @Test func reproducesBevelThirtyDayTrendAndProjectionExactMath() {
        let cal = Self.utcCalendar
        // Linear trajectory decreasing at exactly 0.04 kg/day (-1.2 kg per 30 days).
        // For daily values w(d) = 77.88 - 0.04 * d (where d <= 0 is dayOffset),
        // the 7-day trailing average at d = 0 is mean(77.88 + 0.04 * k for k=0...6) = 77.88 + 0.04 * 3 = 78.00 kg!
        // And 30 days earlier at d = -30, the 7-day rolling average is 78.00 + 1.20 = 79.20 kg!
        let entries: [HealthWeighIn] = (-96...0).map { offset in
            let w = 77.88 - 0.04 * Double(offset)
            return makeEntry(dayOffset: offset, weightKg: w)
        }

        let analysis = BodyMeasurementTrendEngine.analyze(entries.map(\.measurement), metric: .weight, calendar: cal)
        #expect(analysis.latestPoint != nil)
        #expect(abs((analysis.latestPoint?.rollingAverage ?? 0) - 78.0) < 1e-6)
        #expect(analysis.overallDirection == .decreasing)

        let p30 = analysis.periods.first { $0.periodDays == 30 }
        #expect(p30 != nil)
        #expect(abs((p30?.delta ?? 0) - (-1.2)) < 1e-6)
        #expect(p30?.direction == .decreasing)
        #expect(p30?.actualSpanDays == 30)
        #expect((p30?.sparklinePoints.count ?? 0) == 31)

        // 78.0 + (-1.2 / 30) * 30 = 76.8 kg!
        #expect(analysis.projected30DayValue != nil)
        #expect(abs((analysis.projected30DayValue ?? 0) - 76.8) < 1e-6)
        #expect(ChartMetric.weight.formattedValue(analysis.latestPoint!.rollingAverage) == "78.0 kg")
        #expect(ChartMetric.weight.formattedValue(analysis.projected30DayValue!) == "76.8 kg")
        #expect(ChartMetric.weight.formattedSignedDelta(p30!.delta!) == "-1.2 kg")
    }

    @Test func multiPeriodDeltasAndSparklinesAcrossAllFiveMetricsAndSparseWaist() {
        let cal = Self.utcCalendar
        // 96 days of multi-metric data, with sparse Waist recorded every 10 days (days -90, -80, ..., -10, 0).
        let entries: [HealthWeighIn] = (-96...0).map { offset in
            let t = Double(offset + 96) / 96.0 // 0.0 -> 1.0 over 96 days
            let weight = 82.0 - 4.0 * t        // decreasing
            let fat = 18.0 - 2.4 * t           // decreasing
            let lean = 64.0 + 1.6 * t          // increasing
            let bmi = 25.4 - 1.2 * t           // decreasing
            let waist: Double? = (abs(offset) % 10 == 0 && offset >= -90) ? (86.0 - 3.0 * t) : nil
            return makeEntry(
                dayOffset: offset,
                weightKg: weight,
                bodyFatPercent: fat,
                leanMassKg: lean,
                bmi: bmi,
                waistCm: waist
            )
        }

        let weightAnalysis = BodyMeasurementTrendEngine.analyze(entries.map(\.measurement), metric: .weight, calendar: cal)
        let fatAnalysis = BodyMeasurementTrendEngine.analyze(entries.map(\.measurement), metric: .bodyFat, calendar: cal)
        let leanAnalysis = BodyMeasurementTrendEngine.analyze(entries.map(\.measurement), metric: .leanMass, calendar: cal)
        let bmiAnalysis = BodyMeasurementTrendEngine.analyze(entries.map(\.measurement), metric: .bmi, calendar: cal)
        let waistAnalysis = BodyMeasurementTrendEngine.analyze(entries.map(\.measurement), metric: .waist, calendar: cal)

        // Every dense metric computes all 5 standard periods and non-empty sparklines.
        for analysis in [weightAnalysis, fatAnalysis, leanAnalysis, bmiAnalysis] {
            #expect(analysis.periods.map(\.periodDays) == [3, 7, 14, 30, 90])
            #expect(analysis.periods.allSatisfy { $0.delta != nil && $0.direction != nil && $0.sparklinePoints.count >= 2 })
            #expect(analysis.projected30DayValue != nil)
        }

        #expect(weightAnalysis.overallDirection == .decreasing)
        #expect(fatAnalysis.overallDirection == .decreasing)
        #expect(leanAnalysis.overallDirection == .increasing)
        #expect(bmiAnalysis.overallDirection == .decreasing)

        // Sparse Waist (10 points across 90 days) still computes all 5 periods and projection cleanly.
        #expect(waistAnalysis.dailyPoints.count == 10)
        #expect(waistAnalysis.periods.allSatisfy { $0.delta != nil && ($0.delta ?? 0) < 0 && $0.sparklinePoints.count >= 2 })
        #expect(waistAnalysis.projected30DayValue != nil)
        #expect((waistAnalysis.projected30DayValue ?? 100) < (waistAnalysis.latestPoint?.rollingAverage ?? 0))
    }

    @Test func shortHistoryNeverFabricatesLongDeltasOrProjections() {
        let cal = Self.utcCalendar

        // Empty input.
        let empty = BodyMeasurementTrendEngine.analyze([], metric: .weight, calendar: cal)
        #expect(empty.dailyPoints.isEmpty)
        #expect(empty.latestPoint == nil)
        #expect(empty.projected30DayValue == nil)
        #expect(empty.overallDirection == .steady)
        #expect(empty.periods.allSatisfy { $0.delta == nil && $0.sparklinePoints.isEmpty })

        // Single day -> no deltas, no projection.
        let single = BodyMeasurementTrendEngine.analyze([makeEntry(dayOffset: 0, weightKg: 75.0)].map(\.measurement), metric: .weight, calendar: cal)
        #expect(single.dailyPoints.count == 1)
        #expect(single.projected30DayValue == nil)
        #expect(single.periods.allSatisfy { $0.delta == nil })

        // 5-day span (days -5...0): 3-day and 7-day fallback (>=4d) exist, 14/30/90-day are nil, projection is nil (<6d).
        let fiveDays: [HealthWeighIn] = (-5...0).map { makeEntry(dayOffset: $0, weightKg: 78.0 - 0.1 * Double($0 + 5)) }
        let shortAnalysis = BodyMeasurementTrendEngine.analyze(fiveDays.map(\.measurement), metric: .weight, calendar: cal)
        #expect(shortAnalysis.projected30DayValue == nil)
        #expect(shortAnalysis.periods.first { $0.periodDays == 3 }?.delta != nil)
        #expect(shortAnalysis.periods.first { $0.periodDays == 7 }?.delta != nil)
        #expect(shortAnalysis.periods.first { $0.periodDays == 14 }?.delta == nil)
        #expect(shortAnalysis.periods.first { $0.periodDays == 30 }?.delta == nil)
        #expect(shortAnalysis.periods.first { $0.periodDays == 90 }?.delta == nil)

        // 7-day span (days -7...0): falls back to 7-day period for projection; 30/90-day remain nil.
        let sevenDays: [HealthWeighIn] = (-7...0).map { makeEntry(dayOffset: $0, weightKg: 78.0 - 0.1 * Double($0 + 7)) }
        let weekAnalysis = BodyMeasurementTrendEngine.analyze(sevenDays.map(\.measurement), metric: .weight, calendar: cal)
        #expect(weekAnalysis.projected30DayValue != nil)
        #expect(weekAnalysis.periods.first { $0.periodDays == 30 }?.delta == nil)
        #expect(weekAnalysis.periods.first { $0.periodDays == 90 }?.delta == nil)

        // 14-day span (days -14...0): falls back to 14-day period for projection; 30/90-day remain nil.
        let fourteenDays: [HealthWeighIn] = (-14...0).map { makeEntry(dayOffset: $0, weightKg: 78.0 - 0.05 * Double($0 + 14)) }
        let twoWeekAnalysis = BodyMeasurementTrendEngine.analyze(fourteenDays.map(\.measurement), metric: .weight, calendar: cal)
        #expect(twoWeekAnalysis.projected30DayValue != nil)
        #expect(twoWeekAnalysis.periods.first { $0.periodDays == 30 }?.delta == nil)

        // Extreme synthetic glitch drop clamps projection to physiological floor (>= 20 kg) instead of negative weight.
        let glitch = [
            makeEntry(dayOffset: -7, weightKg: 100.0),
            makeEntry(dayOffset: 0, weightKg: 25.0)
        ]
        let glitchAnalysis = BodyMeasurementTrendEngine.analyze(glitch.map(\.measurement), metric: .weight, calendar: cal)
        #expect(glitchAnalysis.projected30DayValue == ChartMetric.weight.physiologicalBounds.lowerBound)
    }

    @Test func directionClassificationRespectsPerMetricDeadbandsAndFormatting() {
        #expect(ChartMetric.weight.noiseDeadband == 0.15)
        #expect(ChartMetric.leanMass.noiseDeadband == 0.15)
        #expect(ChartMetric.bodyFat.noiseDeadband == 0.2)
        #expect(ChartMetric.bmi.noiseDeadband == 0.1)
        #expect(ChartMetric.waist.noiseDeadband == 0.3)

        #expect(TrendDirection.classify(delta: -0.15, deadband: ChartMetric.weight.noiseDeadband) == .decreasing)
        #expect(TrendDirection.classify(delta: -0.14, deadband: ChartMetric.weight.noiseDeadband) == .steady)
        #expect(TrendDirection.classify(delta: 0.14, deadband: ChartMetric.weight.noiseDeadband) == .steady)
        #expect(TrendDirection.classify(delta: 0.15, deadband: ChartMetric.weight.noiseDeadband) == .increasing)

        #expect(TrendDirection.classify(delta: 0.19, deadband: ChartMetric.bodyFat.noiseDeadband) == .steady)
        #expect(TrendDirection.classify(delta: 0.20, deadband: ChartMetric.bodyFat.noiseDeadband) == .increasing)

        #expect(TrendDirection.classify(delta: -0.09, deadband: ChartMetric.bmi.noiseDeadband) == .steady)
        #expect(TrendDirection.classify(delta: -0.10, deadband: ChartMetric.bmi.noiseDeadband) == .decreasing)

        #expect(TrendDirection.classify(delta: 0.29, deadband: ChartMetric.waist.noiseDeadband) == .steady)
        #expect(TrendDirection.classify(delta: -0.30, deadband: ChartMetric.waist.noiseDeadband) == .decreasing)

        // Formatting covers units, signs, and -0.0 normalization.
        #expect(ChartMetric.weight.formattedValue(77.94) == "77.9 kg")
        #expect(ChartMetric.weight.formattedSignedDelta(-0.02) == "0.0 kg")
        #expect(ChartMetric.weight.formattedSignedDelta(0.42) == "+0.4 kg")
        #expect(ChartMetric.bodyFat.formattedValue(15.4) == "15.4%")
        #expect(ChartMetric.bodyFat.formattedSignedDelta(0.4) == "+0.4%")
        #expect(ChartMetric.bmi.formattedValue(23.4) == "23.4")
        #expect(ChartMetric.bmi.formattedSignedDelta(-0.2) == "-0.2")
        #expect(ChartMetric.waist.formattedValue(81.5) == "81.5 cm")
        #expect(ChartMetric.waist.formattedSignedDelta(-0.6) == "-0.6 cm")

        // Flat plateau with small daily noise stays .steady; recent 7d reversal overrides earlier 30d drift.
        let cal = Self.utcCalendar
        let plateauEntries: [HealthWeighIn] = (-35...0).map { offset in
            let jitter = (offset % 2 == 0) ? 0.04 : -0.04
            return makeEntry(dayOffset: offset, weightKg: 78.0 + jitter)
        }
        let plateau = BodyMeasurementTrendEngine.analyze(plateauEntries.map(\.measurement), metric: .weight, calendar: cal)
        #expect(plateau.overallDirection == .steady)

        let reversalEntries: [HealthWeighIn] = (-36...0).map { offset in
            let w: Double
            if offset <= -7 {
                // Gradual decline from 80.0 down to 78.0
                w = 78.0 - Double(offset + 7) * 0.06
            } else {
                // Recent 7-day uptick up to 79.0
                w = 78.0 + Double(offset + 7) * 0.16
            }
            return makeEntry(dayOffset: offset, weightKg: w)
        }
        let reversal = BodyMeasurementTrendEngine.analyze(reversalEntries.map(\.measurement), metric: .weight, calendar: cal)
        #expect(reversal.overallDirection == .increasing)
    }

    @Test func windowPagingAndAllTimeDownsamplingWorkCleanly() {
        let cal = Self.utcCalendar
        // 75 daily entries across days -74...0 -> supports 3 pages of 30D (offsets 0, 1, 2).
        let mediumEntries: [HealthWeighIn] = (-74...0).map { offset in
            makeEntry(dayOffset: offset, weightKg: 78.0 + Double(offset) * 0.02)
        }
        let medium = BodyMeasurementTrendEngine.analyze(mediumEntries.map(\.measurement), metric: .weight, calendar: cal)

        let page0 = medium.window(for: .thirtyDays, pageOffset: 0, calendar: cal)
        #expect(page0.points.count == 31) // inclusive [latest - 30, latest]
        #expect(!page0.canPageForward)
        #expect(page0.canPageBackward)
        #expect(!page0.isDownsampled)

        let page1 = medium.window(for: .thirtyDays, pageOffset: 1, calendar: cal)
        #expect(page1.points.count == 31) // inclusive [latest - 60, latest - 30]
        #expect(page1.canPageForward)
        #expect(page1.canPageBackward)
        #expect(page1.endDate == page0.startDate)

        let page2 = medium.window(for: .thirtyDays, pageOffset: 2, calendar: cal)
        #expect(page2.points.count == 15) // days -74...-60
        #expect(page2.canPageForward)
        #expect(!page2.canPageBackward)

        // 3M fits all 75 days on page 0 -> cannot page backward or forward.
        let quarter0 = medium.window(for: .threeMonths, pageOffset: 0, calendar: cal)
        #expect(quarter0.points.count == 75)
        #expect(!quarter0.canPageBackward)
        #expect(!quarter0.canPageForward)
        #expect(!quarter0.isDownsampled)

        // Multi-year archive (600 days, every 2 days -> 301 daily points): All downsamples monthly, 30D/3M stay daily!
        let longEntries: [HealthWeighIn] = stride(from: -600, through: 0, by: 2).map { offset in
            makeEntry(dayOffset: offset, weightKg: 80.0 - Double(offset + 600) * 0.005)
        }
        let longAnalysis = BodyMeasurementTrendEngine.analyze(longEntries.map(\.measurement), metric: .weight, calendar: cal)

        let allWindow = longAnalysis.window(for: .all, pageOffset: 0, calendar: cal)
        #expect(allWindow.isDownsampled)
        #expect(!allWindow.canPageBackward)
        #expect(!allWindow.canPageForward)
        #expect(allWindow.points.count >= 18 && allWindow.points.count <= 22)

        let recentMonth = longAnalysis.window(for: .thirtyDays, pageOffset: 0, calendar: cal)
        #expect(!recentMonth.isDownsampled)
        #expect(recentMonth.points.count == 16) // every 2 days over 30 days inclusive

        let recentQuarter = longAnalysis.window(for: .threeMonths, pageOffset: 0, calendar: cal)
        #expect(!recentQuarter.isDownsampled)
        #expect(recentQuarter.points.count == 46)
    }

    @Test func staleHistoricalAnchorDoesNotFabricateRecentPeriodDelta() {
        let cal = Self.utcCalendar
        // One stale entry 2 years ago plus two recent entries (yesterday & today).
        // None of 3d/7d/14d/30d/90d should reach back 730 days and pretend a 2-year shift happened in 3 days!
        let entries = [
            makeEntry(dayOffset: -730, weightKg: 95.0),
            makeEntry(dayOffset: -1, weightKg: 78.2),
            makeEntry(dayOffset: 0, weightKg: 78.0)
        ]
        let analysis = BodyMeasurementTrendEngine.analyze(entries.map(\.measurement), metric: .weight, calendar: cal)
        #expect(analysis.periods.allSatisfy { $0.delta == nil && $0.direction == nil })
        #expect(analysis.projected30DayValue == nil)
    }
}
