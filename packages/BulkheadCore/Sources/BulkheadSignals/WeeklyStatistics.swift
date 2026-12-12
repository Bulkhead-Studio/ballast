// WeeklyStatistics.swift — Calendar week summaries, weekday residuals and robust slopes.
// INVARIANT: Manual exclusions stay in raw means but cannot contribute to weekly comparisons.
// WHY: The same daily series drives weekly summaries and trend classifications.

import Foundation

public struct WeeklyRhythmDay: Identifiable, Equatable, Sendable {
    public var id: Int { weekday }
    public let weekday: Int
    public let shortLabel: String
    public let medianOffset: Double
    public let sampleCount: Int
}

public struct PersonalWeeklyRhythm: Equatable, Sendable {
    public let days: [WeeklyRhythmDay]
    public let peakDay: WeeklyRhythmDay
    public let troughDay: WeeklyRhythmDay
    public let amplitude: Double
    public let weeksAnalyzed: Int
}

public struct WeeklyMetricAverage: Identifiable, Equatable, Sendable {
    public var id: Date { weekStart }
    public let weekStart: Date
    public let weekEnd: Date
    public let meanValue: Double
    public let dayCount: Int
    public let isCurrentWeek: Bool
    public let deltaFromPreviousWeek: Double?
    public let percentDeltaFromPreviousWeek: Double?

    public let rawMeanValue: Double
    public let spikeCount: Int
    public let dipCount: Int
    public let manualOutlierCount: Int

    public init(weekStart: Date, weekEnd: Date, meanValue: Double, dayCount: Int, isCurrentWeek: Bool,
                deltaFromPreviousWeek: Double?, percentDeltaFromPreviousWeek: Double?,
                rawMeanValue: Double? = nil, spikeCount: Int = 0, dipCount: Int = 0, manualOutlierCount: Int = 0) {
        self.weekStart = weekStart
        self.weekEnd = weekEnd
        self.meanValue = meanValue
        self.dayCount = dayCount
        self.isCurrentWeek = isCurrentWeek
        self.deltaFromPreviousWeek = deltaFromPreviousWeek
        self.percentDeltaFromPreviousWeek = percentDeltaFromPreviousWeek
        self.rawMeanValue = rawMeanValue ?? meanValue
        self.spikeCount = spikeCount
        self.dipCount = dipCount
        self.manualOutlierCount = manualOutlierCount
    }

    public var outlierCount: Int { spikeCount + dipCount + manualOutlierCount }
    public var eligibleDayCount: Int { dayCount - manualOutlierCount }
    public var hasEligibleData: Bool { eligibleDayCount > 0 }

    public func hasRobustDivergence(for metric: BodyMetric) -> Bool {
        hasEligibleData && metric.weeklyNumber(meanValue) != metric.weeklyNumber(rawMeanValue)
    }

    public var isLowConfidence: Bool {
        !isCurrentWeek && eligibleDayCount < 3
    }
}

public enum PersonalWeeklyRhythmEngine {
    public static func analyze(_ steps: [HoltStep], originWeekday: Int, config: RobustSeriesConfig,
                               calendar: Calendar) -> PersonalWeeklyRhythm? {
        guard let first = steps.first, let last = steps.last else { return nil }
        let span = last.observation.ordinal - first.observation.ordinal
        guard span >= 28 else { return nil }
        var samples = Array(repeating: [Double](), count: 7)
        for step in steps where step.manual != .outlier {
            samples[step.weekday(originWeekday) - 1].append(step.observation.rawValue - step.level)
        }
        guard samples.allSatisfy({ $0.count >= 3 }) else { return nil }
        let medians = samples.map { RobustStatistics.median($0)! }
        let center = medians.reduce(0, +) / 7
        let labels = calendar.shortWeekdaySymbols
        let days = (0..<7).map { index in
            let slot = (calendar.firstWeekday - 1 + index) % 7
            return WeeklyRhythmDay(weekday: slot + 1, shortLabel: labels[slot],
                                   medianOffset: medians[slot] - center, sampleCount: samples[slot].count)
        }
        let peak = days.max { $0.medianOffset < $1.medianOffset }!
        let trough = days.min { $0.medianOffset < $1.medianOffset }!
        let amplitude = peak.medianOffset - trough.medianOffset
        guard amplitude >= config.rhythmMinAmplitude else { return nil }
        return PersonalWeeklyRhythm(days: days, peakDay: peak, troughDay: trough,
                                    amplitude: amplitude, weeksAnalyzed: (span + 1) / 7)
    }
}

public enum TheilSenEstimator {
    /// Median of all pairwise slopes on a short, chronologically ordered window.
    public static func slope(_ samples: [(ordinal: Int, value: Double)]) -> Double? {
        var slopes: [Double] = []
        for i in samples.indices {
            for j in (i + 1)..<samples.count {
                let elapsed = samples[j].ordinal - samples[i].ordinal
                guard elapsed > 0 else { continue }
                slopes.append((samples[j].value - samples[i].value) / Double(elapsed))
            }
        }
        return RobustStatistics.median(slopes)
    }
}

public enum WeeklyCenterAggregator {
    /// Supply one point per measured day in ascending order, with ordinals relative to the first day.
    /// Returns newest weeks first. Classified series use eligible medians, otherwise arithmetic means.
    public static func computeWeeklyAverages(
        dailyPoints: [MetricTrendPoint],
        dayOrdinals: [Int],
        calendar: Calendar
    ) -> [WeeklyMetricAverage] {
        guard dailyPoints.count == dayOrdinals.count, dayOrdinals.first == 0,
              let first = dailyPoints.first,
              let firstInterval = calendar.dateInterval(of: .weekOfYear, for: first.date) else {
            return []
        }

        let anchorWeekStart = calendar.startOfDay(for: firstInterval.start)
        let startOffsetInWeek = BodyMeasurementTrendEngine.dayOrdinal(of: first.date, relativeTo: anchorWeekStart)
        let latestWeekIndex = (dayOrdinals[dayOrdinals.count - 1] + startOffsetInWeek) / 7

        // Because dayOrdinals is strictly ascending, weekIdx is monotonically non-decreasing: aggregate inline without hashing or sorting.
        var buckets: [(weekIdx: Int, sum: Double, count: Int, start: Int)] = []
        buckets.reserveCapacity(min(dailyPoints.count, 160))

        for i in 0..<dailyPoints.count {
            let weekIdx = (dayOrdinals[i] + startOffsetInWeek) / 7
            let val = dailyPoints[i].rawValue
            if !buckets.isEmpty && buckets[buckets.count - 1].weekIdx == weekIdx {
                buckets[buckets.count - 1].sum += val
                buckets[buckets.count - 1].count += 1
            } else {
                buckets.append((weekIdx, val, 1, i))
            }
        }

        // Only resolve Calendar dates for the displayed trailing <= 12 weeks.
        let endIdx = buckets.count - 1
        let startIdx = max(0, buckets.count - BodyMeasurementTrendEngine.maxWeeklyAveragesCount)
        var result: [WeeklyMetricAverage] = []
        result.reserveCapacity(endIdx - startIdx + 1)

        func summary(_ index: Int) -> (center: Double?, spikes: Int, dips: Int, manual: Int) {
            let bucket = buckets[index]
            let mean = bucket.sum / Double(bucket.count)
            guard first.outlier != nil else { return (mean, 0, 0, 0) }
            let days = dailyPoints[bucket.start..<(bucket.start + bucket.count)]
            let kept = days.filter(\.isEligible)
            guard !kept.isEmpty else { return (nil, 0, 0, days.count) }
            let effective = kept.map(\.rawValue)
            let center = RobustStatistics.median(effective)
            return (center, kept.count { $0.outlier?.kind == .spike }, kept.count { $0.outlier?.kind == .dip },
                    days.count - kept.count)
        }

        var current = summary(endIdx)
        for bIdx in stride(from: endIdx, through: startIdx, by: -1) {
            let b = buckets[bIdx]
            let previous = bIdx > 0 ? summary(bIdx - 1) : nil
            let adjacent = bIdx > 0 && buckets[bIdx - 1].weekIdx == b.weekIdx - 1
            let prevMean = adjacent ? previous?.center : nil
            let delta = prevMean.flatMap { prior in current.center.map { $0 - prior } }
            let pctDelta = prevMean.flatMap { prior in prior > 1e-6 ? delta.map { $0 / prior * 100 } : nil }

            let weekStart = calendar.startOfDay(
                for: calendar.date(byAdding: .day, value: b.weekIdx * 7, to: anchorWeekStart) ?? anchorWeekStart
            )
            let weekEnd = calendar.date(byAdding: .day, value: 6, to: weekStart) ?? weekStart

            result.append(WeeklyMetricAverage(
                weekStart: weekStart,
                weekEnd: weekEnd,
                meanValue: current.center ?? 0,
                dayCount: b.count,
                isCurrentWeek: b.weekIdx == latestWeekIndex,
                deltaFromPreviousWeek: delta,
                percentDeltaFromPreviousWeek: pctDelta,
                rawMeanValue: b.sum / Double(b.count),
                spikeCount: current.spikes,
                dipCount: current.dips,
                manualOutlierCount: current.manual
            ))
            if let previous { current = previous }
        }

        return result
    }
}
