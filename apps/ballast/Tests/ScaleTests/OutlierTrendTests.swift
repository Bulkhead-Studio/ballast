// OutlierTrendTests.swift — Deterministic daily archives for both trend modes.
// INVARIANT: All measurements are synthetic. No HealthKit reads, writes, or device clocks.
// WHY: Pin symmetric damping, sparse calendar behavior, and transparent weekly centers.

import BulkheadSignals
import Foundation
import Testing
@testable import Ballast

@Suite("Outlier discovery and robust trends")
struct OutlierTrendTests {
    private let robust = TrendOutlierSettings(isEnabled: true)
    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        cal.firstWeekday = 2
        return cal
    }

    private func entry(_ day: Int, _ weight: Double, fat: Double = 20, lean: Double = 64,
                       bmi: Double = 25, waist: Double = 85) -> HealthWeighIn {
        let monday = calendar.date(from: DateComponents(year: 2026, month: 1, day: 5, hour: 8))!
        let date = calendar.date(byAdding: .day, value: day, to: monday)!
        let owned = day.isMultiple(of: 2)
        return HealthWeighIn(id: UUID(), date: date, weightKg: weight, bodyFatPercent: fat, bmi: bmi,
                             leanMassKg: lean, waistCm: waist, sourceName: owned ? "Ballast" : "External",
                             isOwnedByBallast: owned, capturedInBackground: false, ownedSampleUUIDs: [], externalUUID: nil)
    }

    private func weight(_ rows: [HealthWeighIn], settings: TrendOutlierSettings? = nil) -> MetricTrendAnalysis {
        BodyMeasurementTrendEngine.analyze(rows.map(\.measurement), metric: .weight, calendar: calendar, outlierSettings: settings ?? robust)
    }

    @Test func classicRemainsDefaultForAllFiveMetrics() throws {
        #expect(!TrendOutlierSettings.default.isEnabled)
        let rows = (0..<35).map { i in
            let bump = i == 34 ? 7.0 : 0
            return entry(i, 80 + bump, fat: 20 + bump, lean: 64 + bump, bmi: 25 + bump, waist: 85 + bump)
        }
        let defaults = BodyMeasurementTrendEngine.analyzeAll(rows.map(\.measurement), calendar: calendar)
        let disabled = TrendOutlierSettings(manualOverrides: ["2026-02-08": .outlier])
        for metric in ChartMetric.allCases {
            let analysis = try #require(defaults[metric])
            let off = BodyMeasurementTrendEngine.analyze(rows.map(\.measurement), metric: metric, calendar: calendar, outlierSettings: disabled)
            let base = try #require(metric.value(from: rows[0]))
            #expect(!analysis.isRobustMode && analysis.weeklyRhythm == nil)
            #expect(analysis.dailyPoints.allSatisfy { $0.outlier == nil })
            #expect(analysis.latestPoint?.rollingAverage == base + 1)
            #expect(analysis.weeklyAverages.first?.meanValue == base + 1)
            #expect(analysis.weeklyAverages.allSatisfy { $0.eligibleDayCount == $0.dayCount })
            #expect(analysis.dailyPoints == off.dailyPoints)
            #expect(analysis.weeklyAverages == off.weeklyAverages)
            #expect(analysis.momentum == off.momentum)
            for range in TrendWindowRange.allCases {
                #expect(analysis.window(for: range, calendar: calendar) == off.window(for: range, calendar: calendar))
            }
        }
    }

    @Test func weekendDoesNotReverseFallingTrendOrWeeklyPace() throws {
        let rows = (0..<56).map { i in entry(i, 80 - Double(i) * 0.05 + (i >= 54 ? 2 : 0)) }
        let classic = weight(rows, settings: .default)
        let analysis = weight(rows)
        let week = try #require(analysis.weeklyAverages.first)
        #expect(week.spikeCount == 2 && week.outlierCount == 2)
        #expect(week.hasRobustDivergence(for: .weight))
        #expect(week.rawMeanValue == classic.weeklyAverages.first?.meanValue)
        #expect(try #require(classic.sevenDayDelta?.delta) > 0)
        #expect(try #require(analysis.sevenDayDelta?.delta) < 0)
        #expect(try #require(classic.weeklyAverages.first?.deltaFromPreviousWeek) > 0)
        // Two high weekend readings move the median from Thursday to Tuesday.
        #expect(week.meanValue == 77.5)
        #expect(week.deltaFromPreviousWeek == -0.25)
        #expect(abs(try #require(analysis.momentum?.ratePerWeek) + 0.35) < 0.005)
        #expect(abs(try #require(analysis.momentum?.priorRatePerWeek) + 0.35) < 0.02)
        #expect(analysis.latestOutlier?.confirmation == .pending)
        let returned = weight(rows + [entry(56, 77.2)])
        for i in 54...55 {
            #expect(returned.dailyPoints[i].outlier?.confirmation == .confirmedTransient)
        }
    }

    @Test func sustainedStepsConvergeAndReverseWithoutClamping() throws {
        for sign in [-1.0, 1.0] {
            let rows = (0..<55).map { entry($0, $0 < 21 ? 80 : 80 + sign * 1.3) }
            let result = weight(rows)
            let first = result.dailyPoints[21]
            #expect(first.outlier?.kind == .sustainedShift)
            #expect(first.outlier?.confirmation == .confirmedSustained)
            #expect(first.outlier?.isFlagged == false)
            #expect((first.rollingAverage - 80) * sign > 0)
            #expect((result.dailyPoints[28].rollingAverage - 80) * sign > 1.15)
            let reversal = Array(rows.prefix(35)) + (1...7).map { entry(34 + $0, 80 + sign * (1.3 - 0.05 * Double($0))) }
            let levels = weight(reversal).dailyPoints.dropFirst(34).map(\.rollingAverage)
            #expect(abs(levels[0] - (80 + sign * 1.3)) < 0.15)
            #expect((levels[0] - 80) * sign > 1.3)
            for (prior, next) in zip(levels, levels.dropFirst()) {
                #expect((next - prior) * sign < 0)
            }
            #expect(abs(try #require(result.latestPoint).rollingAverage - (80 + sign * 1.3)) < 0.01)
        }
    }

    @Test func spikesDipsAndAlternatingSignalsAreMirrors() throws {
        let baseline = (0..<14).map { entry($0, 80) }
        let high = try #require(weight(baseline + [entry(14, 81.5)]).latestOutlier)
        let low = try #require(weight(baseline + [entry(14, 78.5)]).latestOutlier)
        #expect(high.kind == .spike && low.kind == .dip)
        #expect(high.dampingWeight == low.dampingWeight)
        #expect(abs(high.dampingWeight - 0.55 / 1.5) < 1e-9)
        func oscillation(_ amplitude: Double) -> [Double] {
            let alternating = (14..<114).map { entry($0, 80 + ($0.isMultiple(of: 2) ? amplitude : -amplitude)) }
            return weight(baseline + alternating).dailyPoints.suffix(28).map(\.rollingAverage)
        }
        let ordinary = oscillation(0.4)
        #expect(abs(ordinary.reduce(0, +) / 28 - 80) < 1e-6)
        // With both tails continuously clipped, the starting phase can leave a small offset.
        // Reversing phase must mirror every point exactly, with no preference for either tail.
        let positiveFirst = oscillation(1.5)
        let negativeFirst = oscillation(-1.5)
        for (a, b) in zip(positiveFirst, negativeFirst) {
            #expect(abs((a + b) / 2 - 80) < 1e-9)
        }
        #expect(abs(positiveFirst.reduce(0, +) / 28 - 80) < 0.01)
    }

    @Test func metricSpecificThresholdsAndCalendarGaps() throws {
        let baseline = (0..<12).map { entry($0, 80) }
        let rows = baseline + [entry(12, 81.4, fat: 18.5, lean: 65.6, bmi: 25.5, waist: 87), entry(13, 80)]
        let all = BodyMeasurementTrendEngine.analyzeAll(rows.map(\.measurement), calendar: calendar, outlierSettings: robust)
        for metric in ChartMetric.allCases {
            let analysis = try #require(all[metric])
            let info = try #require(analysis.dailyPoints[12].outlier)
            #expect(info.kind == (metric == .bodyFat ? .dip : .spike))
            #expect(info.confirmation == .confirmedTransient)
            #expect(info.dampingWeight > 0 && info.dampingWeight < 1)
            #expect(analysis.flaggedOutlierCount == 1)
        }
        let tape = [0, 7, 21, 28, 42, 49, 63].map { entry($0, 80, waist: $0 == 42 ? 89 : 85) }
        let waist = BodyMeasurementTrendEngine.analyze(tape.map(\.measurement), metric: .waist, calendar: calendar, outlierSettings: robust)
        let gap = try #require(waist.dailyPoints[4].outlier)
        #expect(gap.kind == .spike && gap.confirmation == .pending)
        #expect(abs(gap.dampingWeight - 0.9 * sqrt(14.0 / 3) / 4) < 1e-9)
        #expect(waist.weeklyRhythm == nil)
    }

    @Test func personalRhythmSeparatesExpectedMondaysFromAnExtraSpike() throws {
        let offsets = [1.0, 0.05, -0.1, -0.2, -0.65, -0.05, 0.2]
        let rows = (0..<70).map { entry($0, 80 + offsets[$0 % 7]) }
        let result = weight(rows + [entry(70, 83)])
        let rhythm = try #require(result.weeklyRhythm)
        #expect(rhythm.days.map(\.weekday) == [2, 3, 4, 5, 6, 7, 1])
        #expect(rhythm.peakDay.weekday == 2 && rhythm.troughDay.weekday == 6)
        #expect(abs(rhythm.days.map(\.medianOffset).reduce(0, +)) < 1e-9)
        #expect(rhythm.amplitude >= 0.35)
        #expect(result.dailyPoints[63].outlier?.isFlagged == false)
        #expect(result.latestOutlier?.kind == .spike)
        #expect(weight(Array(rows.prefix(28))).weeklyRhythm == nil)
        #expect(weight((0..<70).map { entry($0, 80) }).weeklyRhythm == nil)
        #expect(weight(rows.enumerated().compactMap { $0.offset % 7 == 0 ? nil : $0.element }).weeklyRhythm == nil)
    }

    @Test func localOverridesShareOneDayPreserveRawMeansAndClearToAuto() throws {
        let rows = (0..<9).map { entry($0, 80) } + [entry(9, 80.2), entry(10, 80.4), entry(11, 82)]
        let key = BodyMeasurementTrendEngine.dayKey(for: rows[11].date, calendar: calendar)
        #expect(key == "2026-01-16")
        var settings = robust
        settings.manualOverrides[key] = .outlier
        let all = BodyMeasurementTrendEngine.analyzeAll(rows.map(\.measurement), calendar: calendar, outlierSettings: settings)
        for metric in ChartMetric.allCases {
            #expect(all[metric]?.latestOutlier?.confirmation == .manualOutlier)
            #expect(all[metric]?.latestOutlier?.dampingWeight == 0)
        }
        let excluded = try #require(all[.weight])
        let week = try #require(excluded.weeklyAverages.first)
        #expect(abs(week.meanValue - 80.1) < 1e-9)
        #expect(abs(week.rawMeanValue - 80.52) < 1e-9)
        #expect(week.manualOutlierCount == 1 && week.outlierCount == 1)
        let automatic = weight(rows)
        #expect(automatic.weeklyAverages.first?.meanValue == 80.2)
        #expect(automatic.latestOutlier?.kind == .spike)
        settings.manualOverrides[key] = .normal
        let normal = weight(rows, settings: settings)
        #expect(normal.latestOutlier?.dampingWeight == 1)
        #expect(normal.latestOutlier?.confirmation == .manualNormal)
        #expect(try #require(normal.latestPoint).rollingAverage > #require(automatic.latestPoint).rollingAverage)
        settings.manualOverrides.removeAll()
        #expect(weight(rows, settings: settings) == automatic)
    }

    @Test func sparseTypicalUsesMeanOfTwoEligibleDaysAndRetainsRawValues() throws {
        let rows = [entry(0, 80), entry(1, 81), entry(2, 86)]
        var settings = robust
        settings.manualOverrides["2026-01-07"] = .outlier
        let week = try #require(weight(rows, settings: settings).weeklyAverages.first)
        #expect(week.meanValue == 80.5 && week.rawMeanValue == 247.0 / 3)
        settings.manualOverrides["2026-01-06"] = .outlier
        #expect(weight(rows, settings: settings).weeklyAverages.first?.meanValue == 80)
    }

    @Test func longRangesUseScaledTauAndRetainRealOverrideDays() throws {
        let rows = (0..<200).map { entry($0, $0 == 103 ? 82 : 80) }
        var settings = robust
        let manualKey = BodyMeasurementTrendEngine.dayKey(for: rows[111].date, calendar: calendar)
        settings.manualOverrides[manualKey] = .normal
        let analysis = weight(rows, settings: settings)
        let six = analysis.window(for: .sixMonths, calendar: calendar)
        #expect(six.isDownsampled)
        let manual = try #require(six.points.first { $0.dayKey == manualKey })
        #expect(manual.outlier?.confirmation == .manualNormal)
        #expect(manual.date == calendar.startOfDay(for: rows[111].date))
        let retained = try #require(six.points.first { $0.outlier?.isFlagged == true })
        #expect(retained.dayKey == BodyMeasurementTrendEngine.dayKey(for: rows[103].date, calendar: calendar))
        #expect(retained.rawValue == 82)
        #expect(abs(retained.rollingAverage - 80 - (1 - exp(-1.0 / 12)) * 0.55) < 1e-9)
        let paged = analysis.window(for: .threeMonths, pageOffset: 1, calendar: calendar)
        let same = try #require(paged.points.first { $0.dayKey == retained.dayKey })
        #expect(abs(same.rollingAverage - 80 - (1 - exp(-1.0 / 8)) * 0.55) < 1e-9)
    }

    @Test func manualDaysCannotPoisonInitializationOrPullTheTrend() throws {
        var settings = robust
        settings.manualOverrides["2026-01-05"] = .outlier
        settings.manualOverrides["2026-01-06"] = .outlier
        let rows = [entry(0, 100), entry(1, 98), entry(2, 80), entry(3, 80), entry(4, 80)]
        let analysis = weight(rows, settings: settings)
        #expect(analysis.dailyPoints.allSatisfy { $0.rollingAverage == 80 })
        #expect(analysis.dailyPoints[0].outlier?.dampingWeight == 0)
        let onlyExcluded = weight(Array(rows.prefix(2)), settings: settings)
        #expect(onlyExcluded.weeklyAverages.first?.rawMeanValue == 99)

        let repeated = rows + [entry(5, 78), entry(5, 80)]
        settings.manualOverrides["2026-01-10"] = .normal
        let normal = try #require(weight(repeated, settings: settings).latestPoint)
        #expect(normal.rawValue == 79 && normal.sampleCount == 2)
        #expect(abs(normal.rollingAverage - (80 - (1 - exp(-0.25)))) < 1e-9)
        #expect(normal.outlier?.nextOverride == nil)
    }

    @Test func rollingScaleCapsExtremeNoiseThenRecovers() throws {
        let noisy = (0..<28).map { entry($0, $0.isMultiple(of: 2) ? 85 : 75) }
        let noisyTail = try #require(weight(noisy).latestOutlier)
        #expect(abs(abs(noisyTail.residual) * noisyTail.dampingWeight - 1.75 * 0.65) < 1e-9)
        let quiet = (28..<90).map { entry($0, 80) }
        let recovered = try #require(weight(noisy + quiet + [entry(90, 82)]).latestOutlier)
        #expect(abs(abs(recovered.residual) * recovered.dampingWeight - 0.55) < 1e-9)
    }

    @Test func exactPairwisePaceUsesBothWindowsAndElapsedCalendarDays() throws {
        let days = (0..<56).filter { !$0.isMultiple(of: 4) }
        let rows = days.map { entry($0, 80 - 0.05 * Double($0) + sin(Double($0) / 3)) }
        let result = weight(rows)
        let pace = try #require(result.momentum)
        func expectedRate(_ window: ClosedRange<Int>) -> Double {
            let indices = days.indices.filter { window.contains(days[$0]) }
            var slopes: [Double] = []
            for i in indices {
                for j in indices where i < j {
                    let change = result.dailyPoints[j].rollingAverage - result.dailyPoints[i].rollingAverage
                    slopes.append(change * 7 / Double(days[j] - days[i]))
                }
            }
            slopes.sort()
            return (slopes[(slopes.count - 1) / 2] + slopes[slopes.count / 2]) / 2
        }
        #expect(abs(pace.ratePerWeek - expectedRate(35...55)) < 1e-9)
        #expect(abs(try #require(pace.priorRatePerWeek) - expectedRate(7...34)) < 1e-9)
    }

    @Test func localCalendarKeysAndSettingsCodable() throws {
        var local = calendar
        local.timeZone = TimeZone(secondsFromGMT: -9 * 3600)!
        #expect(BodyMeasurementTrendEngine.dayKey(for: entry(0, 80).date, calendar: local) == "2026-01-04")
        let settings = TrendOutlierSettings(isEnabled: true, manualOverrides: ["2026-01-04": .normal, "2026-01-05": .outlier])
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(TrendOutlierSettings.self, from: data) == settings)
        #expect(try JSONDecoder().decode(TrendOutlierSettings.self, from: Data("{}".utf8)) == .default)
    }

    private func excluding(_ rows: [HealthWeighIn]) -> TrendOutlierSettings {
        var settings = robust
        for row in rows {
            settings.manualOverrides[BodyMeasurementTrendEngine.dayKey(for: row.date, calendar: calendar)] = .outlier
        }
        return settings
    }

    @Test func civilKeysIgnoreLeapMonthsAndErasAndPreserveDST() throws {
        for (identifier, first, last) in [(Calendar.Identifier.chinese, "2025-06-25", "2025-07-25"),
                                          (.japanese, "1995-07-25", "2025-07-25")] {
            var local = Calendar(identifier: identifier)
            local.timeZone = calendar.timeZone
            for key in [first, last] {
                let date = try Date("\(key)T12:00:00Z", strategy: .iso8601)
                #expect(BodyMeasurementTrendEngine.dayKey(for: date, calendar: local) == key)
            }
        }
        var ny = calendar
        ny.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        for (day, next, hours) in [("2025-03-09", "2025-03-10", 23), ("2025-11-02", "2025-11-03", 25)] {
            let start = ny.startOfDay(for: try Date("\(day)T12:00:00Z", strategy: .iso8601))
            let end = ny.startOfDay(for: try Date("\(next)T12:00:00Z", strategy: .iso8601))
            #expect(end.timeIntervalSince(start) == Double(hours * 3600))
            #expect(BodyMeasurementTrendEngine.dayOrdinal(of: end, relativeTo: start) == 1)
            #expect(BodyMeasurementTrendEngine.dayKey(for: end.addingTimeInterval(-1), calendar: ny) == day)
            #expect(BodyMeasurementTrendEngine.dayKey(for: end, calendar: ny) == next)
        }
    }

    @Test func confirmationUsesFirstThreeEligibleDaysWithinFiveDays() {
        let base = (0..<14).map { entry($0, 80) } + [entry(14, 81.5)]
        let ignored = [entry(15, 80), entry(16, 80)]
        let high = (17...19).map { entry($0, 81.5) }
        let settings = excluding(ignored)
        #expect(weight(base + ignored, settings: settings).dailyPoints[14].outlier?.confirmation == .pending)
        #expect(weight(base + ignored + high, settings: settings).dailyPoints[14].outlier?.confirmation == .confirmedSustained)
        #expect(weight(base + high, settings: excluding(high)).dailyPoints[14].outlier?.confirmation == .pending)
        #expect(weight(base + ignored + [entry(20, 80)], settings: settings).dailyPoints[14].outlier?.confirmation == .pending)
    }

    @Test func excludedReadingEightyDaysLaterCannotCompleteCutOrMoveETA() throws {
        let rows = (0...20).map { entry($0, 80 - 0.15 * Double($0)) }
        let goal = WeightGoal(isEnabled: true, targetWeightKg: 77, startDate: rows[0].date, phasePreference: .cutting)
        let before = try #require(WeightGoalEngine.evaluate(goal: goal, analysis: weight(rows), calendar: calendar))
        let eta = try #require(before.estimatedCompletionDate)
        #expect(abs(before.currentTrendKg - 77.26) < 0.01)

        let excluded = entry(100, 90)
        let analysis = weight(rows + [excluded], settings: excluding([excluded]))
        let after = try #require(WeightGoalEngine.evaluate(goal: goal, analysis: analysis, calendar: calendar))
        #expect(!after.isGoalReached)
        #expect(after.currentTrendKg == before.currentTrendKg)
        #expect(after.estimatedCompletionDate == eta)
        #expect(analysis.latestEligiblePoint == analysis.dailyPoints[20])
        #expect(analysis.latestPoint?.rawValue == 90)
        #expect(analysis.latestPoint?.rollingAverage == before.currentTrendKg)
        #expect(analysis.anchorPoint(near: excluded.date, calendar: calendar) == analysis.dailyPoints[20])
    }

    @Test func manualDaysDoNotSplitGapsOrMutateVelocity() throws {
        let base = (0...10).map { entry($0, 80 + 0.05 * Double($0)) }
        let middle = [entry(13, 89), entry(30, 79), entry(109, 70)]
        let tail = [entry(110, 84), entry(111, 83)]
        let expected = weight(base + tail)
        let actual = weight(base + middle + tail, settings: excluding(middle))
        #expect(Array(actual.dailyPoints.suffix(2)) == Array(expected.dailyPoints.suffix(2)))
        let held = actual.dailyPoints[10]
        #expect(actual.dailyPoints[11...13].allSatisfy { $0.rollingAverage == held.rollingAverage })
        #expect(actual.anchorPoint(near: middle[0].date, calendar: calendar) == held)
        #expect(actual.anchorPoint(near: middle[1].date, calendar: calendar) == actual.dailyPoints[14])
    }

    @Test func eligibleDaysControlAllRatesAndWeeklyComparison() throws {
        let rows = (0..<21).map { entry($0, 80 + Double($0)) }
        for eligible in [0, 1] {
            let result = weight(rows, settings: excluding(Array(rows.dropFirst(eligible))))
            #expect(result.weeklyAverages.map(\.eligibleDayCount) == [0, 0, eligible])
            #expect(result.weeklyAverages.first?.hasEligibleData == false)
            #expect(result.weeklyAverages.allSatisfy { $0.meanValue.isFinite })
            #expect(result.momentum == nil)
            #expect(result.projected30DayValue == nil)
            #expect(result.periods.allSatisfy { $0.delta == nil })
            #expect(result.window(for: .all, calendar: calendar).windowDelta == nil)
            #expect(result.weeklyAverages.map(\.rawMeanValue) == [97, 90, 83])
        }
        let missingMiddle = weight(rows, settings: excluding(Array(rows[7..<14])))
        #expect(missingMiddle.weeklyAverages.allSatisfy { $0.deltaFromPreviousWeek == nil && $0.percentDeltaFromPreviousWeek == nil })
        for count in [3, 4, 6] {
            #expect(weight(rows, settings: excluding(Array(rows.dropLast(count)))).momentum == nil)
        }
        let sparse = weight(rows, settings: excluding(rows.enumerated().compactMap { [0, 3, 7, 10].contains($0.offset) ? nil : $0.element }))
        #expect(sparse.momentum?.sampleDays == 4)
        #expect(sparse.momentum?.spanDays == 10)
    }

    @Test func aDistantEligiblePairCannotSupplyARecentRateOrGoal() {
        let rows = (0...14).map { entry($0, 80 + Double($0) / 10) }
        let result = weight(rows, settings: excluding(Array(rows.suffix(7))))
        #expect(result.sevenDayDelta?.delta == nil)
        #expect(result.projected30DayValue == nil)
        let none = weight(rows, settings: excluding(rows))
        let goal = WeightGoal(isEnabled: true, targetWeightKg: 75, startDate: rows[0].date)
        #expect(none.latestEligiblePoint == nil)
        #expect(WeightGoalEngine.evaluate(goal: goal, analysis: none, calendar: calendar) == nil)
        #expect(none.latestOutlier?.confirmation == .manualOutlier)
    }

    @Test func weekOverWeekRequiresAdjacentCalendarWeeks() throws {
        for settings in [robust, .default] {
            let week = try #require(weight([entry(0, 80), entry(100, 90)], settings: settings).weeklyAverages.first)
            #expect(week.deltaFromPreviousWeek == nil)
            #expect(week.percentDeltaFromPreviousWeek == nil)
        }
    }

    @Test func weekdayAdjustmentCannotCreateOppositeTail() throws {
        for sign in [1.0, -1.0] {
            let rows = (0..<70).map { entry($0, 79.9 + sign * ($0.isMultiple(of: 7) ? 1.1 : 0)) }
            let normal = weight(rows + [entry(70, 79.9 - sign * 0.1)])
            let monday = try #require(normal.weeklyRhythm?.days.first)
            let info = try #require(normal.latestOutlier)
            #expect(sign * monday.medianOffset > 0.75)
            #expect(sign * info.residual < 0 && abs(info.residual) < 0.25)
            #expect(!info.isFlagged)
            let extra = try #require(weight(rows + [entry(70, 79.9 + sign * 3)]).latestOutlier)
            #expect(extra.isFlagged && extra.dampingWeight < 1)
        }
    }

    @Test func downsamplingKeepsEndpointsAndBoundsManualDays() throws {
        let rows = (0..<620).map { entry($0, 80 + Double($0) * 0.01) }
        for settings in [robust, .default, excluding(rows)] {
            let result = weight(rows, settings: settings)
            for range in [TrendWindowRange.all, .sixMonths, .oneYear, .goal] {
                let window = result.window(for: range, calendar: calendar)
                #expect(window.isDownsampled && window.points.count <= 75)
                let first = try #require(window.points.first)
                let last = try #require(window.points.last)
                #expect(first.date == window.startDate && last.date == window.endDate)
                #expect(last.rawValue == rows.last?.weightKg)
                if let delta = window.windowDelta {
                    #expect(last.rollingAverage - first.rollingAverage == delta)
                }
            }
        }
    }

    @Test func strongestExtraMarksSurviveTheTwelvePointLimit() {
        let rows = (0..<181).map { entry($0, $0.isMultiple(of: 3) ? 80 + Double($0) / 10 : 80) }
        let flagged = rows.enumerated().compactMap { $0.offset.isMultiple(of: 3) ? $0.element : nil }
        let result = weight(rows, settings: excluding(flagged))
        let points = result.window(for: .sixMonths, calendar: calendar).points
        let extras = points.dropFirst().dropLast().filter { $0.outlier?.isManual == true }
        #expect(extras.count == 12)
        #expect(extras.map(\.rawValue) == flagged.dropLast().suffix(12).map(\.weightKg))
    }

    @Test func weeklyDivergenceMatchesVisibleNumbers() throws {
        let rows = [entry(0, 25), entry(1, 25), entry(2, 25.02)]
        let week = try #require(weight(rows).weeklyAverages.first)
        #expect(!week.hasRobustDivergence(for: .bmi))
        #expect(week.hasRobustDivergence(for: .weight))
        #expect(ChartMetric.bmi.weeklyNumber(week.rawMeanValue) == "25.0")
        #expect(ChartMetric.weight.weeklyNumber(week.rawMeanValue) == "25.01")
        let close = try #require(weight([entry(0, 25.004), entry(1, 25.004), entry(2, 25.010)]).weeklyAverages.first)
        #expect(close.hasRobustDivergence(for: .weight))
    }

    @Test func scrubSelectsNearestIncludingTiesAndBounds() {
        let rows = [entry(0, 80), entry(3, 81), entry(10, 82)]
        let window = weight(rows).window(for: .all, calendar: calendar)
        let start = window.startDate
        for (hour, index) in [(-5, 0), (36, 0), (37, 1), (72, 1), (156, 1), (157, 2), (250, 2)] {
            #expect(window.nearestPoint(to: start.addingTimeInterval(Double(hour * 3600))) == window.points[index])
        }
        #expect(weight([]).window(for: .all).nearestPoint(to: start) == nil)
    }

    @Test func nonFiniteReadingsNeverEnterAggregates() {
        let good = (0..<14).map { entry($0, 80) }
        let bad = [Double.nan, .infinity, -.infinity].enumerated().map { i, x in
            entry(i * 10, x, fat: x, lean: x, bmi: x, waist: x)
        }
        for settings in [robust, .default] {
            let clean = BodyMeasurementTrendEngine.analyzeAll(good.map(\.measurement), calendar: calendar, outlierSettings: settings)
            let mixed = BodyMeasurementTrendEngine.analyzeAll((good + bad).map(\.measurement), calendar: calendar, outlierSettings: settings)
            #expect(clean == mixed)
        }
    }

    @Test @MainActor func rapidSettingsEditsPublishOneConsistentSnapshot() async throws {
        let name = "OutlierTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let engine = ScaleEngine(defaults: defaults)
        defer { engine.stop() }
        func load(_ count: Int) async {
            let rows = (0..<count).reversed().map { entry($0, 80, fat: 16, lean: 65, bmi: 24, waist: 82) }
            await engine.applyArchiveSnapshot(entries: rows, summary: .empty, monthKeys: [], monthLabels: [:])
        }
        await load(35)
        let initial = engine.outlierSettings
        let version = engine.archiveVersion
        let date = try #require(engine.latestWeighIn?.date)
        engine.setRobustTrendsEnabled(!initial.isEnabled)
        #expect(engine.outlierSettings == initial)
        #expect(engine.trendAnalysis(for: .weight).outlierSettings == initial)
        engine.clearAllOutlierOverrides()
        engine.setRobustTrendsEnabled(true)
        engine.setOutlierOverride(.normal, for: date)
        engine.setOutlierOverride(.outlier, for: date)
        let expected = TrendOutlierSettings(isEnabled: true, manualOverrides: [BodyMeasurementTrendEngine.dayKey(for: date): .outlier])
        #expect(engine.health.loadOutlierSettings() == expected)
        #expect(engine.archiveVersion == version)
        #expect(engine.outlierSettings == initial)
        await engine.trendRefresh?.value
        #expect(engine.archiveVersion == version + 1)
        #expect(engine.outlierSettings == expected)
        for metric in ChartMetric.allCases {
            let analysis = engine.trendAnalysis(for: metric)
            #expect(analysis.outlierSettings == expected)
            #expect(analysis.latestOutlier?.confirmation == .manualOutlier)
        }
        engine.clearAllOutlierOverrides()
        await engine.trendRefresh?.value
        #expect(engine.outlierSettings == robust)
        #expect(engine.archiveVersion == version + 2)
        #expect(engine.trendAnalysis(for: .weight).latestOutlier?.isManual == false)

        // A pending recomputation on the old archive must not replace newly loaded rows.
        engine.setRobustTrendsEnabled(false)
        let obsolete = engine.trendRefresh
        await load(12)
        await obsolete?.value
        #expect(engine.weighIns.count == 12)
        #expect(engine.trendAnalysis(for: .weight).dailyPoints.count == 12)
        #expect(engine.outlierSettings == .default)
        #expect(engine.trendAnalysis(for: .weight).outlierSettings == .default)
    }

    @Test @MainActor func duplicateHistoryKeysPreferLatestStatusForEveryRow() throws {
        let rows = [entry(0, 80), entry(0, 85)]
        let original = try #require(weight(rows).latestPoint)
        let override = try #require(weight(rows, settings: excluding(rows)).latestPoint)
        let prepared = ScaleHistorySheet.rows(for: rows, points: [original, override], calendar: calendar)
        #expect(prepared.map(\.item) == rows)
        #expect(prepared.allSatisfy { $0.info?.confirmation == .manualOutlier })
        #expect(ScaleHistorySheet.rows(for: rows, points: []).allSatisfy { $0.info == nil })
    }

    @Test func pillRequiresFreshSnapshotAndActualDamping() throws {
        let row = entry(0, 80)
        let pill = try #require(OutlierPillSnapshot(analysis: weight([row]), version: 1, calendar: calendar))
        #expect(pill.expires == row.date.addingTimeInterval(1800))
        #expect(pill.midnight == calendar.startOfDay(for: entry(1, 80).date))
        #expect(pill.isCurrent(version: 1, latestSyncedAt: row.date))
        #expect(!pill.isCurrent(version: 1, latestSyncedAt: row.date.addingTimeInterval(120)))
        #expect(!pill.isCurrent(version: 2, latestSyncedAt: nil))
        for (pull, expected) in [(1.0, "vs trend"), (0.99, "vs trend"), (0.98, "· Damped")] {
            let info = PointOutlierInfo(kind: .spike, confirmation: .pending, residual: 1.2, dampingWeight: pull)
            #expect(info.pillStatus.hasSuffix(expected))
        }
        let manual = PointOutlierInfo(kind: .dip, confirmation: .manualOutlier, residual: -1, dampingWeight: 1)
        #expect(manual.pillStatus == "Marked outlier · Damped")
    }
}
