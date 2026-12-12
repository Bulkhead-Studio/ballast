// BulkheadSignalsTests.swift — Cross-client regression fixtures for the public API.
// INVARIANT: Golden values come from the unmodified d8c0d6b engine on synthetic data.
// WHY: A second reader must reproduce Tare's results with identical units and calendar.

import BulkheadSignals
import Foundation
import Testing

struct BulkheadSignalsTests {
    private typealias Engine = BodyMeasurementTrendEngine
    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        cal.firstWeekday = 2
        return cal
    }

    private func date(_ day: Int) -> Date {
        let monday = calendar.date(from: DateComponents(year: 2026, month: 1, day: 5, hour: 8))!
        return monday.addingTimeInterval(Double(day * 86400))
    }

    private func analyze(_ days: [Int], excluding: Set<Int> = [], value: (Int) -> Double) -> MetricTrendAnalysis {
        var settings = TrendOutlierSettings(isEnabled: true)
        for day in excluding {
            settings.manualOverrides[Engine.dayKey(for: date(day), calendar: calendar)] = .outlier
        }
        let rows = days.map { BodyMeasurement(date: date($0), weightKg: value($0)) }
        return Engine.analyze(rows, metric: .weight, calendar: calendar, outlierSettings: settings)
    }

    @Test func waveTwoPublicClient() throws {
        let weights = (0..<35).map { day in
            NormalizedBodySample(uuid: UUID(), startDate: date(day), value: day.isMultiple(of: 7) ? 81 : 80,
                                 sourceName: "scale", sourceBundleID: "scale")
        }
        let archive = BodyArchiveJoin.join(weights: weights, calendar: calendar)
        let analysis = BodyMeasurementTrendEngine.analyze(archive.records.map(\.measurement), metric: .weight,
                                                           calendar: calendar, outlierSettings: .init(isEnabled: true))
        let config = RobustSeriesConfig(floor: 0.24, cap: 0.65, huber: 0.55, flag: 0.80, rhythm: 0.35, velocity: 0.20)
        let observations = weights.enumerated().map { SeriesObservation(ordinal: $0.offset, rawValue: $0.element.value) }
        let steps = DampedHuberHoltFilter.filter(observations, config: config)
        #expect(steps.map(\.level) == analysis.dailyPoints.map(\.rollingAverage))
        let rhythm = try #require(PersonalWeeklyRhythmEngine.analyze(steps, originWeekday: 2, config: config,
                                                                     calendar: calendar))
        #expect(rhythm.peakDay.weekday == 2)
        #expect(analysis.weeklyRhythm == rhythm)
        let flags = OutlierClassifier.classify(steps, originWeekday: 2, rhythm: rhythm, config: config)
        #expect(flags == analysis.dailyPoints.compactMap(\.outlier))
        let weeks = WeeklyCenterAggregator.computeWeeklyAverages(dailyPoints: analysis.dailyPoints,
                                                                 dayOrdinals: analysis.dayOrdinals, calendar: calendar)
        #expect(weeks == analysis.weeklyAverages)
        #expect(weeks.count == 5)
        #expect(weeks.first?.meanValue == RobustStatistics.median(weights.prefix(7).map(\.value)))
        #expect(weeks.first?.rawMeanValue == 561.0 / 7)
        #expect(TheilSenEstimator.slope(observations.map { ($0.ordinal, $0.rawValue) }) == 0)
    }

    @Test func goldenWeekendAcrossMetrics() throws {
        let rows = (0..<56).map { i in
            let change = -Double(i) * 0.05 + (i >= 54 ? 2.0 : 0)
            return BodyMeasurement(date: date(i), weightKg: 80 + change, bodyFatPercent: 20 + change,
                                   bmi: 25 + change, leanMassKg: 64 + change, waistCm: 85 + change)
        }
        // Latest level, 7-day delta, weekly rate, projection, weekly center, 6-month level.
        let golden: [(Bool, BodyMetric, [Double])] = [
            (false, .weight, [77.97142857142856, 0.22142857142856087, -0.28111236589497585, 77.04285714285713, 77.97142857142856, 77.94047619047619]),
            (false, .bodyFat, [17.971428571428557, 0.22142857142856798, -0.28111236589498034, 17.042857142857113, 17.97142857142857, 17.94047619047619]),
            (false, .leanMass, [61.971428571428575, 0.22142857142857508, -0.28111236589497435, 61.04285714285715, 61.971428571428575, 61.94047619047618]),
            (false, .bmi, [22.97142857142857, 0.22142857142857153, -0.28111236589497446, 22.04285714285714, 22.97142857142857, 22.940476190476165]),
            (false, .waist, [82.97142857142856, 0.22142857142856087, -0.28111236589497585, 82.04285714285713, 82.97142857142856, 82.94047619047619]),
            (true, .weight, [77.65214766590204, -0.034803644579199045, -0.35001459815801655, 76.46833430984348, 77.5, 77.72460948099888]),
            (true, .bodyFat, [17.67596758759492, -0.010983722886315661, -0.35001459815800623, 16.515974153229262, 17.5, 17.7246094809989]),
            (true, .leanMass, [61.628327744209194, -0.0586235662720469, -0.35001459815802205, 60.42069446645781, 61.5, 61.72460948099889]),
            (true, .bmi, [22.528142708303097, -0.1588086021781372, -0.35001459815800623, 21.22032439464562, 22.5, 22.65316338622394]),
            (true, .waist, [82.81888711775206, 0.13193580727082121, -0.35001459815801655, 81.80181321354353, 82.5, 82.74184687629896]),
        ]
        for enabled in [false, true] {
            let settings = TrendOutlierSettings(isEnabled: enabled)
            let all = Engine.analyzeAll(rows, calendar: calendar, outlierSettings: settings)
            #expect(all.count == 5)
            for (mode, metric, expected) in golden where mode == enabled {
                let a = try #require(all[metric])
                #expect(a == Engine.analyze(rows, metric: metric, calendar: calendar, outlierSettings: settings))
                let actual = [a.latestPoint?.rollingAverage, a.sevenDayDelta?.delta, a.momentum?.ratePerWeek,
                              a.projected30DayValue, a.weeklyAverages.first?.meanValue,
                              a.window(for: .sixMonths, calendar: calendar).points.last?.rollingAverage]
                for (number, reference) in zip(actual, expected) {
                    #expect(abs(try #require(number) - reference) < 1e-12)
                }
            }
        }
    }

    @Test func symmetricWeekendAndSustainedReversal() throws {
        for sign in [-1.0, 1.0] {
            let weekend = analyze(Array(0...56)) { 80 + ((54...55).contains($0) ? sign * 2 : 0) }
            for point in weekend.dailyPoints[54...55] {
                #expect(point.outlier?.confirmation == .confirmedTransient)
                #expect(point.outlier?.kind == (sign > 0 ? .spike : .dip))
            }
            let first = try #require(weekend.dailyPoints[54].outlier)
            #expect(first.dampingWeight == 0.55 / 2)
            let step = analyze(Array(0...41)) { i in
                i < 21 ? 80 : 80 + sign * (1.3 - 0.05 * Double(max(0, i - 34)))
            }
            #expect(step.dailyPoints[21].outlier?.confirmation == .confirmedSustained)
            let levels = step.dailyPoints[34...].map { ($0.rollingAverage - 80) * sign }
            #expect(levels[0] > 1.3)
            #expect(zip(levels, levels.dropFirst()).allSatisfy { $0 > $1 })
        }
    }

    @Test func confirmationNeedsThreeEligibleDaysWithinFive() {
        let days = Array(0...20)
        for (ignored, expected) in [(Set([15, 16]), OutlierConfirmation.confirmedSustained),
                                    (Set([15, 16, 17]), .pending)] {
            let a = analyze(days, excluding: ignored) { $0 < 14 || ignored.contains($0) ? 80 : 82 }
            #expect(a.dailyPoints[14].outlier?.confirmation == expected)
        }
    }

    @Test func exclusionsHoldLevelAndPreserveElapsedTime() {
        let days = Array(0...20)
        let empty = analyze(days, excluding: Set(days)) { 80 + Double($0) }
        #expect(empty.latestEligiblePoint == nil)
        #expect(empty.anchorPoint(near: date(20), calendar: calendar) == nil)
        #expect(empty.momentum == nil && empty.projected30DayValue == nil)
        #expect(empty.weeklyAverages.allSatisfy { !$0.hasEligibleData })
        #expect(empty.weeklyAverages.map(\.rawMeanValue) == [97, 90, 83])
        func value(_ i: Int) -> Double { i == 100 ? 90 : 80 - Double(i) * 0.15 }
        let held = analyze(days + [100], excluding: [100], value: value)
        let before = analyze(days, value: value)
        #expect(held.latestPoint?.rollingAverage == before.latestPoint?.rollingAverage)
        #expect(held.anchorPoint(near: date(100), calendar: calendar) == before.latestPoint)
        #expect(held.latestEligiblePoint == before.latestPoint)
        #expect(held.sevenDayDelta?.delta == nil)
        let continued = analyze(days + [100, 101], excluding: [100], value: value)
        #expect(continued.latestPoint == analyze(days + [101], value: value).latestPoint)
    }

    @Test func civilDayIgnoresLeapMonthsAndErasAndTracksDST() throws {
        for identifier in [Calendar.Identifier.chinese, .japanese] {
            var cal = Calendar(identifier: identifier)
            cal.timeZone = TimeZone(secondsFromGMT: -9 * 3600)!
            for key in ["2025-06-25", "2025-07-25", "1995-07-25"] {
                let day = try Date("\(key)T12:00:00Z", strategy: .iso8601)
                #expect(Engine.dayKey(for: day, calendar: cal) == key)
            }
            #expect(Engine.dayKey(for: date(0), calendar: cal) == "2026-01-04")
        }
        var ny = calendar
        ny.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        for (key, hours) in [("2025-03-09", 23), ("2025-11-02", 25)] {
            let start = ny.startOfDay(for: try Date("\(key)T12:00:00Z", strategy: .iso8601))
            let end = start.addingTimeInterval(Double(hours * 3600))
            let rows = [start, end.addingTimeInterval(-1), end].map { BodyMeasurement(date: $0, weightKg: 80) }
            let a = Engine.analyze(rows, metric: .weight, calendar: ny)
            #expect(a.dayOrdinals == [0, 1])
            #expect(a.dailyPoints.map(\.sampleCount) == [2, 1])
        }
    }

    @Test func weekComparisonAndPrecision() throws {
        let a = analyze([0, 14, 21, 22, 23, 24], excluding: [24]) { $0 == 24 ? 29 : $0 == 23 ? 25.02 : 25 }
        let week = try #require(a.weeklyAverages.first)
        #expect(week.meanValue == 25 && week.rawMeanValue == 26.005)
        #expect(week.deltaFromPreviousWeek == 0)
        #expect(a.weeklyAverages[1].deltaFromPreviousWeek == nil)
        let subtle = try #require(analyze([0, 1, 2]) { $0 == 2 ? 25.02 : 25 }.weeklyAverages.first)
        #expect(subtle.hasRobustDivergence(for: .weight))
        #expect(!subtle.hasRobustDivergence(for: .bmi))
    }

    @Test func rhythmOnlyShrinksSameSignAndRequiresCoverage() throws {
        for sign in [-1.0, 1.0] {
            func value(_ i: Int) -> Double { 79.9 + sign * (i.isMultiple(of: 7) ? 1.1 : 0) }
            let a = analyze(Array(0...70)) { $0 == 70 ? 79.9 - sign * 0.1 : value($0) }
            let rhythm = try #require(a.weeklyRhythm)
            #expect(rhythm.days.map(\.weekday) == [2, 3, 4, 5, 6, 7, 1])
            #expect(abs(rhythm.days.map(\.medianOffset).reduce(0, +)) < 1e-9)
            #expect(a.dailyPoints[63].outlier?.isFlagged == false)
            #expect(a.latestOutlier?.isFlagged == false)
            #expect(analyze(Array(0..<28), value: value).weeklyRhythm == nil)
            #expect(analyze((0..<70).filter { $0 % 7 != 1 || $0 < 14 }, value: value).weeklyRhythm == nil)
        }
        #expect(analyze(Array(0..<70)) { _ in 80 }.weeklyRhythm == nil)
    }

    @Test func endpointsAndStrongestTwelveAdditionalMarkers() {
        let marked = Set(stride(from: 0, through: 180, by: 3))
        let a = analyze(Array(0...180), excluding: marked) { marked.contains($0) ? 80 + Double($0) / 10 : 80 }
        let points = a.window(for: .sixMonths, calendar: calendar).points
        #expect(points.first?.date == a.dailyPoints.first?.date)
        #expect(points.last?.date == a.dailyPoints.last?.date)
        let extras = points.dropFirst().dropLast().filter { $0.outlier?.isManual == true }
        #expect(extras.map(\.rawValue) == marked.sorted().dropLast().suffix(12).map { 80 + Double($0) / 10 })
    }

    @Test func statisticsAndSettings() throws {
        #expect(RobustStatistics.median([4, 1, 9, 6]) == 5)
        #expect(RobustStatistics.mad([1, 2, 3, 4, 100]) == 1)
        #expect(RobustStatistics.percentile([9, 1, 5], 0.25) == 3)
        #expect(RobustStatistics.percentile([], 0.5) == nil)
        #expect(RobustStatistics.percentile([1], .nan) == nil)
        #expect(try JSONDecoder().decode(TrendOutlierSettings.self, from: Data("{}".utf8)) == .default)
        #expect(!TrendOutlierSettings.default.isEnabled)
    }

    @Test func simultaneousExactWaistsStayWithTheirRespectiveWeights() {
        func sample(_ link: String, _ value: Double) -> NormalizedBodySample {
            NormalizedBodySample(uuid: UUID(), startDate: date(0), value: value,
                                 sourceName: "scale", sourceBundleID: "scale", externalUUID: link)
        }
        let weights = [sample("a", 77), sample("b", 79)]
        let tapes = [sample("a", 83), sample("b", 84)]
        for waists in [tapes, tapes.reversed()] {
            let joined = BodyArchiveJoin.join(weights: weights, waists: waists, calendar: calendar)
            #expect(joined.records.count == 2)
            #expect(joined.totalWaistRecords == 1)
            for record in joined.records {
                #expect(record.waist == tapes.first { $0.externalUUID == record.weight.externalUUID })
            }
        }
    }

    @Test func timestampTiesAreIndependentOfInputOrder() {
        func sample(_ suffix: String, _ value: Double) -> NormalizedBodySample {
            let uuid = UUID(uuidString: "00000000-0000-0000-0000-00000000000\(suffix)")!
            return NormalizedBodySample(uuid: uuid, startDate: date(0), value: value,
                                        sourceName: "scale", sourceBundleID: "scale")
        }
        let weights = [sample("1", 77), sample("2", 79)]
        let waists = [sample("3", 83), sample("4", 84)]
        let fats = [sample("5", 18), sample("6", 19)]
        let a = BodyArchiveJoin.join(weights: weights, fats: fats, waists: waists, calendar: calendar)
        let b = BodyArchiveJoin.join(weights: weights.reversed(), fats: fats.reversed(),
                                     waists: waists.reversed(), calendar: calendar)
        #expect(a.records == b.records)
        #expect(a.totalWaistRecords == 1)
        #expect(a.records.map(\.weight) == weights)
        #expect(a.records.first?.waist == waists[0])
        #expect(a.records.last?.waist == nil)
        #expect(a.records.first?.bodyFat == fats[0])
    }

    @Test func joinPreservesIdentityAndDailyAveraging() throws {
        func sample(_ seconds: Double, _ value: Double, _ source: String = "scale",
                    external: String? = nil) -> NormalizedBodySample {
            NormalizedBodySample(uuid: UUID(), startDate: date(0).addingTimeInterval(seconds), value: value,
                                 sourceName: source, sourceBundleID: source, externalUUID: external)
        }
        let weights = [sample(0, 82, external: "a"), sample(3600, 78)]
        let fats = [sample(1, 12), sample(86400, 20, "other", external: "a"),
                    sample(3600, 13, "other"), sample(3664.9, 19)]
        let bmis = [sample(-65, 22), sample(3665, 23)]
        let leans = [sample(10, 70), sample(-10, 68)]
        let waists = [sample(7200, 84), sample(7200.5, 85), sample(87000, 82, external: "a"),
                      sample(180000, 88)]
        let joined = BodyArchiveJoin.join(weights: weights, fats: fats, bmis: bmis, leans: leans,
                                          waists: waists, calendar: calendar)
        let reversed = BodyArchiveJoin.join(weights: weights.reversed(), fats: fats.reversed(),
                                            bmis: bmis.reversed(), leans: leans.reversed(),
                                            waists: waists.reversed(), calendar: calendar)
        #expect(joined.records == reversed.records)
        #expect(joined.totalWaistRecords == 3)
        #expect(joined.records.map(\.weight) == weights.reversed())
        #expect(joined.records.map(\.bodyFat) == [fats[3], fats[1]])
        #expect(joined.records.map(\.waist) == [waists[1], waists[2]])
        #expect(joined.records.allSatisfy { $0.bmi == nil })
        #expect(joined.records.last?.leanMass == leans[1])
        let all = Engine.analyzeAll(joined.records.map(\.measurement), calendar: calendar)
        #expect(all[.weight]?.latestPoint?.rawValue == 80)
        #expect(all[.weight]?.latestPoint?.sampleCount == 2)
        #expect(all[.bodyFat]?.latestPoint?.rawValue == 19.5)
    }
}
