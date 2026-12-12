// BodyMeasurementTrendEngine.swift — Daily aggregation, windows, momentum and projections.
// INVARIANT: Tare 0.6.3 units, tuning and calendar behavior apply to every reader.
// WHY: Identical normalized archives must produce identical results in every app.

import Foundation

public struct BodyMeasurement: Equatable, Sendable {
    public let date: Date
    public let weightKg: Double
    public let bodyFatPercent: Double?
    public let bmi: Double?
    public let leanMassKg: Double?
    public let waistCm: Double?

    public init(date: Date, weightKg: Double, bodyFatPercent: Double? = nil, bmi: Double? = nil,
                leanMassKg: Double? = nil, waistCm: Double? = nil) {
        self.date = date
        self.weightKg = weightKg
        self.bodyFatPercent = bodyFatPercent
        self.bmi = bmi
        self.leanMassKg = leanMassKg
        self.waistCm = waistCm
    }
}

public enum BodyMetric: String, CaseIterable, Identifiable, Sendable {
    case weight
    case bodyFat
    case leanMass
    case bmi
    case waist

    public var id: String { rawValue }

    public var precision: Int { 1 }
    public var weeklyPrecision: Int { self == .weight ? 2 : precision }

    public var noiseDeadband: Double {
        switch self {
        case .weight: return 0.15
        case .leanMass: return 0.15
        case .bodyFat: return 0.2
        case .bmi: return 0.1
        case .waist: return 0.3
        }
    }

    // Each row uses the native units of its metric (percentage points for body fat).
    public var tuning: RobustSeriesConfig {
        switch self {
        case .weight:
            .init(floor: 0.24, cap: 0.65, huber: 0.55, flag: 0.80, rhythm: 0.35, velocity: 0.20)
        case .bodyFat:
            .init(floor: 0.25, cap: 0.80, huber: 0.60, flag: 0.90, rhythm: 0.40, velocity: 0.25)
        case .leanMass:
            .init(floor: 0.22, cap: 0.60, huber: 0.50, flag: 0.75, rhythm: 0.35, velocity: 0.18)
        case .bmi:
            .init(floor: 0.08, cap: 0.22, huber: 0.18, flag: 0.27, rhythm: 0.12, velocity: 0.07)
        case .waist:
            .init(floor: 0.40, cap: 1.20, huber: 0.90, flag: 1.40, rhythm: 0.60, velocity: 0.30)
        }
    }

    public var physiologicalBounds: ClosedRange<Double> {
        switch self {
        case .weight: return 20.0...300.0
        case .bodyFat: return 3.0...65.0
        case .leanMass: return 15.0...200.0
        case .bmi: return 10.0...80.0
        case .waist: return 30.0...220.0
        }
    }

    public func value(from entry: BodyMeasurement) -> Double? {
        switch self {
        case .weight: return entry.weightKg
        case .bodyFat: return entry.bodyFatPercent
        case .leanMass: return entry.leanMassKg
        case .bmi: return entry.bmi
        case .waist: return entry.waistCm
        }
    }

    public func weeklyNumber(_ value: Double) -> String {
        String(format: "%.*f", weeklyPrecision, self == .weight ? value : normalizedForDisplay(value))
    }

    public func normalizedForDisplay(_ value: Double) -> Double {
        let factor = pow(10.0, Double(precision))
        let rounded = (value * factor).rounded() / factor
        return rounded == 0 ? 0.0 : rounded
    }
}

public enum TrendWindowRange: String, CaseIterable, Identifiable, Sendable {
    case goal = "Goal"
    case thirtyDays = "30D"
    case threeMonths = "3M"
    case sixMonths = "6M"
    case oneYear = "1Y"
    case all = "All"

    public var id: String { rawValue }

    public static var standardCases: [TrendWindowRange] {
        [.thirtyDays, .threeMonths, .sixMonths, .oneYear, .all]
    }

    public static func visibleCases(hasGoal: Bool) -> [TrendWindowRange] {
        hasGoal ? [.goal, .thirtyDays, .threeMonths, .sixMonths, .oneYear, .all] : standardCases
    }

    public var windowDays: Int? {
        switch self {
        case .thirtyDays: return 30
        case .threeMonths: return 90
        case .sixMonths: return 180
        case .oneYear: return 365
        case .all, .goal: return nil
        }
    }

    public func smoothingDays(forSpanDays spanDays: Int) -> Int {
        switch self {
        case .thirtyDays: return 7
        case .threeMonths: return 14
        case .sixMonths: return 21
        case .oneYear, .all: return 30
        case .goal:
            if spanDays <= 45 { return 7 }
            if spanDays <= 120 { return 14 }
            if spanDays <= 240 { return 21 }
            return 30
        }
    }
}

public enum TrendDirection: String, Equatable, Sendable {
    case decreasing
    case increasing
    case steady

    public static func classify(delta: Double, deadband: Double) -> TrendDirection {
        if delta <= -deadband { return .decreasing }
        if delta >= deadband { return .increasing }
        return .steady
    }
}

public struct MetricTrendPoint: Identifiable, Equatable, Sendable {
    public let id: Date
    public let date: Date
    public let rawValue: Double
    public let rollingAverage: Double
    public let sampleCount: Int
    public let dayKey: String
    public let outlier: PointOutlierInfo?
    public var isEligible: Bool { outlier?.confirmation != .manualOutlier }

    public init(id: Date, date: Date, rawValue: Double, rollingAverage: Double, sampleCount: Int,
                dayKey: String = "", outlier: PointOutlierInfo? = nil) {
        self.id = id
        self.date = date
        self.rawValue = rawValue
        self.rollingAverage = rollingAverage
        self.sampleCount = sampleCount
        self.dayKey = dayKey
        self.outlier = outlier
    }
}

public struct TrendPeriodDelta: Identifiable, Equatable, Sendable {
    public var id: Int { periodDays }
    public let periodDays: Int
    public let label: String
    public let delta: Double?
    public let direction: TrendDirection?
    public let actualSpanDays: Int?
    public let weeklyRate: Double?
    public let percentDelta: Double?
    public let sparklinePoints: [MetricTrendPoint]
}

public enum MomentumState: String, Equatable, Sendable {
    case accelerating
    case steadyPace
    case slowing
    case plateau
    case reversing
}

public struct MetricMomentum: Equatable, Sendable {
    public let ratePerWeek: Double
    public let percentPerWeek: Double?
    public let priorRatePerWeek: Double?
    public let state: MomentumState
    public let spanDays: Int
    public let sampleDays: Int
}

public struct MetricTrendWindow: Equatable, Sendable {
    public let range: TrendWindowRange
    public let pageOffset: Int
    public let startDate: Date
    public let endDate: Date
    public let smoothingDays: Int
    public let points: [MetricTrendPoint]
    public let windowDelta: Double?
    public let windowDirection: TrendDirection
    public let windowRatePerWeek: Double?
    public let canPageBackward: Bool
    public let canPageForward: Bool
    public let isDownsampled: Bool

    /// Display dates are strictly increasing. Preserve the earlier reading on ties.
    public func nearestPoint(to date: Date) -> MetricTrendPoint? {
        var lo = 0
        var hi = points.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if points[mid].date < date { lo = mid + 1 } else { hi = mid }
        }
        guard lo > 0 else { return points.first }
        guard lo < points.count else { return points.last }
        let left = points[lo - 1], right = points[lo]
        return date.timeIntervalSince(left.date) <= right.date.timeIntervalSince(date) ? left : right
    }
}

public struct MetricTrendAnalysis: Equatable, Sendable {
    public let metric: BodyMetric
    public let dailyPoints: [MetricTrendPoint]
    public let latestPoint: MetricTrendPoint?
    public let latestRawDate: Date?
    public let overallDirection: TrendDirection
    public let periods: [TrendPeriodDelta]
    public let projected30DayValue: Double?
    public let weeklyAverages: [WeeklyMetricAverage]
    public let momentum: MetricMomentum?
    /// DST-exact calendar-day offsets from `dailyPoints[0].date`, enabling O(log N) slicing and O(W) rolling windows with zero inner-loop Calendar allocations.
    public let dayOrdinals: [Int]
    public let isRobustMode: Bool
    public let weeklyRhythm: PersonalWeeklyRhythm?
    public let outlierSettings: TrendOutlierSettings
    public let eligibleDayCount: Int
    public let latestEligiblePoint: MetricTrendPoint?
    public var latestOutlier: PointOutlierInfo? { latestPoint?.outlier }
    public var flaggedOutlierCount: Int { dailyPoints.count { $0.outlier?.isFlagged == true } }

    init(
        metric: BodyMetric,
        dailyPoints: [MetricTrendPoint],
        latestPoint: MetricTrendPoint?,
        latestRawDate: Date?,
        overallDirection: TrendDirection,
        periods: [TrendPeriodDelta],
        projected30DayValue: Double?,
        weeklyAverages: [WeeklyMetricAverage],
        momentum: MetricMomentum?,
        dayOrdinals: [Int]? = nil,
        isRobustMode: Bool = false,
        weeklyRhythm: PersonalWeeklyRhythm? = nil,
        outlierSettings: TrendOutlierSettings = .default
    ) {
        self.metric = metric
        self.dailyPoints = dailyPoints
        self.eligibleDayCount = isRobustMode ? dailyPoints.count(where: \.isEligible) : dailyPoints.count
        self.latestPoint = latestPoint
        self.latestEligiblePoint = isRobustMode ? dailyPoints.last(where: \.isEligible) : latestPoint
        self.latestRawDate = latestRawDate
        self.overallDirection = overallDirection
        self.periods = periods
        self.projected30DayValue = projected30DayValue
        self.weeklyAverages = weeklyAverages
        self.momentum = momentum
        self.isRobustMode = isRobustMode
        self.weeklyRhythm = weeklyRhythm
        self.outlierSettings = outlierSettings
        if let dayOrdinals, dayOrdinals.count == dailyPoints.count {
            self.dayOrdinals = dayOrdinals
        } else if let origin = dailyPoints.first?.date {
            self.dayOrdinals = dailyPoints.map { BodyMeasurementTrendEngine.dayOrdinal(of: $0.date, relativeTo: origin) }
        } else {
            self.dayOrdinals = []
        }
    }

    public var sevenDayDelta: TrendPeriodDelta? {
        periods.first { $0.periodDays == 7 }
    }

    public var thirtyDayDelta: TrendPeriodDelta? {
        periods.first { $0.periodDays == 30 }
    }

    public var primaryBadgePeriod: TrendPeriodDelta? {
        for days in [7, 3, 14, 30, 90] {
            if let match = periods.first(where: { $0.periodDays == days && $0.delta != nil }) {
                return match
            }
        }
        return nil
    }

    public func canPageForward(for range: TrendWindowRange, pageOffset: Int) -> Bool {
        range != .all && range != .goal && pageOffset > 0
    }

    public func canPageBackward(
        for range: TrendWindowRange,
        pageOffset: Int,
        goalStartDate: Date? = nil,
        calendar: Calendar = .current
    ) -> Bool {
        window(for: range, pageOffset: pageOffset, goalStartDate: goalStartDate, calendar: calendar).canPageBackward
    }

    public func windowedPoints(
        for range: TrendWindowRange,
        pageOffset: Int = 0,
        goalStartDate: Date? = nil,
        calendar: Calendar = .current
    ) -> [MetricTrendPoint] {
        window(for: range, pageOffset: pageOffset, goalStartDate: goalStartDate, calendar: calendar).points
    }

    public func window(
        for range: TrendWindowRange,
        pageOffset: Int = 0,
        goalStartDate: Date? = nil,
        calendar: Calendar = .current
    ) -> MetricTrendWindow {
        guard let first = dailyPoints.first, let latest = dailyPoints.last, !dayOrdinals.isEmpty else {
            return MetricTrendWindow(
                range: range,
                pageOffset: 0,
                startDate: .distantPast,
                endDate: .distantPast,
                smoothingDays: 7,
                points: [],
                windowDelta: nil,
                windowDirection: .steady,
                windowRatePerWeek: nil,
                canPageBackward: false,
                canPageForward: false,
                isDownsampled: false
            )
        }

        let origin = first.date
        let latestOrd = dayOrdinals[dayOrdinals.count - 1]

        if range == .goal {
            let startDay = calendar.startOfDay(for: goalStartDate ?? origin)
            let startOrd = BodyMeasurementTrendEngine.dayOrdinal(of: startDay, relativeTo: origin)
            let spanDays = max(1, latestOrd - startOrd)
            let smoothDays = range.smoothingDays(forSpanDays: spanDays)
            let startIdx = BodyMeasurementTrendEngine.lowerBound(dayOrdinals, target: startOrd)
            let sliced = startIdx < dailyPoints.count
                ? smoothedSlice(from: startIdx, through: dailyPoints.count - 1, windowDays: smoothDays)
                : []
            let stats = windowSummary(for: sliced, origin: origin)
            let finalPoints: [MetricTrendPoint]
            let isDownsampled: Bool
            if spanDays > 180 && sliced.count > 60 {
                finalPoints = Self.downsamplePoints(sliced, mode: spanDays > 540 ? .monthly : .weekly, calendar: calendar)
                isDownsampled = true
            } else {
                finalPoints = sliced
                isDownsampled = false
            }
            return MetricTrendWindow(
                range: .goal,
                pageOffset: 0,
                startDate: startDay,
                endDate: latest.date,
                smoothingDays: smoothDays,
                points: finalPoints,
                windowDelta: stats.delta,
                windowDirection: stats.direction,
                windowRatePerWeek: stats.ratePerWeek,
                canPageBackward: false,
                canPageForward: false,
                isDownsampled: isDownsampled
            )
        }

        guard let windowDays = range.windowDays else {
            let totalSpanDays = max(1, latestOrd)
            let smoothDays = range.smoothingDays(forSpanDays: totalSpanDays)
            let smoothedAll = smoothedSlice(from: 0, through: dailyPoints.count - 1, windowDays: smoothDays)
            let stats = windowSummary(for: smoothedAll, origin: origin)
            if totalSpanDays > 180 && smoothedAll.count > 60 {
                let useMonthly = totalSpanDays > 540
                let bucketed = Self.downsamplePoints(smoothedAll, mode: useMonthly ? .monthly : .weekly, calendar: calendar)
                return MetricTrendWindow(
                    range: .all,
                    pageOffset: 0,
                    startDate: first.date,
                    endDate: latest.date,
                    smoothingDays: smoothDays,
                    points: bucketed,
                    windowDelta: stats.delta,
                    windowDirection: stats.direction,
                    windowRatePerWeek: stats.ratePerWeek,
                    canPageBackward: false,
                    canPageForward: false,
                    isDownsampled: true
                )
            }
            return MetricTrendWindow(
                range: .all,
                pageOffset: 0,
                startDate: first.date,
                endDate: latest.date,
                smoothingDays: smoothDays,
                points: smoothedAll,
                windowDelta: stats.delta,
                windowDirection: stats.direction,
                windowRatePerWeek: stats.ratePerWeek,
                canPageBackward: false,
                canPageForward: false,
                isDownsampled: false
            )
        }

        let safeOffset = max(0, pageOffset)
        let rawEnd = calendar.date(byAdding: .day, value: -(safeOffset * windowDays), to: latest.date) ?? latest.date
        let endDate = calendar.startOfDay(for: rawEnd)
        let rawStart = calendar.date(byAdding: .day, value: -windowDays, to: endDate) ?? endDate
        let startDate = calendar.startOfDay(for: rawStart)

        let endOrd = latestOrd - safeOffset * windowDays
        let startOrd = endOrd - windowDays
        let startIdx = BodyMeasurementTrendEngine.lowerBound(dayOrdinals, target: startOrd)
        let endIdx = BodyMeasurementTrendEngine.upperBound(dayOrdinals, target: endOrd) - 1

        let smoothDays = range.smoothingDays(forSpanDays: windowDays)
        let sliced: [MetricTrendPoint]
        if startIdx <= endIdx && startIdx < dailyPoints.count {
            sliced = smoothedSlice(from: startIdx, through: endIdx, windowDays: smoothDays)
        } else {
            sliced = []
        }

        let stats = windowSummary(for: sliced, origin: origin)

        // For dense 6M/1Y views (> 90 points), downsample to 3-day (6M) or weekly (1Y) buckets (~50–60 pts)
        // so Swift Charts lays out and scrubs at 120 Hz while windowDelta/direction stay exact from daily endpoints.
        let finalPoints: [MetricTrendPoint]
        let isDownsampled: Bool
        if range == .oneYear && sliced.count > 90 {
            finalPoints = Self.downsamplePoints(sliced, mode: .weekly, calendar: calendar)
            isDownsampled = true
        } else if range == .sixMonths && sliced.count > 75 {
            finalPoints = Self.downsamplePoints(sliced, mode: .threeDay, calendar: calendar)
            isDownsampled = true
        } else {
            finalPoints = sliced
            isDownsampled = false
        }

        return MetricTrendWindow(
            range: range,
            pageOffset: safeOffset,
            startDate: startDate,
            endDate: endDate,
            smoothingDays: smoothDays,
            points: finalPoints,
            windowDelta: stats.delta,
            windowDirection: stats.direction,
            windowRatePerWeek: stats.ratePerWeek,
            canPageBackward: 0 < startOrd,
            canPageForward: safeOffset > 0,
            isDownsampled: isDownsampled
        )
    }

    public func direction(for windowPoints: [MetricTrendPoint]) -> TrendDirection {
        guard let first = windowPoints.first, let last = windowPoints.last, first.date < last.date,
              !isRobustMode || windowPoints.lazy.filter(\.isEligible).prefix(2).count == 2 else {
            return .steady
        }
        return TrendDirection.classify(delta: last.rollingAverage - first.rollingAverage, deadband: metric.noiseDeadband)
    }

    /// Lookup skips manually excluded days and prefers on/before within `maxLookbackDays`,
    /// else first eligible point on/after `date`, else `latestEligiblePoint`.
    public func anchorPoint(
        near date: Date,
        maxLookbackDays: Int = 14,
        calendar: Calendar = .current
    ) -> MetricTrendPoint? {
        guard let latest = latestEligiblePoint, let origin = dailyPoints.first?.date else {
            return nil
        }
        let targetDay = calendar.startOfDay(for: date)
        let targetOrd = BodyMeasurementTrendEngine.dayOrdinal(of: targetDay, relativeTo: origin)

        let split = BodyMeasurementTrendEngine.upperBound(dayOrdinals, target: targetOrd)
        for i in (0..<split).reversed() {
            if targetOrd - dayOrdinals[i] > maxLookbackDays { break }
            if !isRobustMode || dailyPoints[i].isEligible { return dailyPoints[i] }
        }
        return dailyPoints[split...].first { !isRobustMode || $0.isEligible } ?? latest
    }

    private func windowSummary(
        for points: [MetricTrendPoint],
        origin: Date
    ) -> (delta: Double?, direction: TrendDirection, ratePerWeek: Double?) {
        guard let first = points.first, let last = points.last, first.date < last.date,
              !isRobustMode || points.lazy.filter(\.isEligible).prefix(2).count == 2 else {
            return (nil, .steady, nil)
        }
        let delta = last.rollingAverage - first.rollingAverage
        let dir = TrendDirection.classify(delta: delta, deadband: metric.noiseDeadband)
        let firstOrd = BodyMeasurementTrendEngine.dayOrdinal(of: first.date, relativeTo: origin)
        let lastOrd = BodyMeasurementTrendEngine.dayOrdinal(of: last.date, relativeTo: origin)
        let spanDays = max(1, lastOrd - firstOrd)
        let ratePerWeek = spanDays >= 3 ? (delta / Double(spanDays)) * 7.0 : nil
        return (delta, dir, ratePerWeek)
    }

    /// Classic windows use a sliding sum. Robust windows warm the level and velocity from the archive origin.
    private func smoothedSlice(
        from sliceStart: Int,
        through sliceEnd: Int,
        windowDays: Int
    ) -> [MetricTrendPoint] {
        guard sliceStart <= sliceEnd, sliceStart >= 0, sliceEnd < dailyPoints.count else { return [] }
        if windowDays == 7 || eligibleDayCount == 0 {
            return Array(dailyPoints[sliceStart...sliceEnd])
        }
        if isRobustMode {
            // Warm from the same origin on every page. Classification remains consistent across ranges.
            let smoothed = BodyMeasurementTrendEngine.holt(
                dailyPoints, ordinals: dayOrdinals, metric: metric, settings: outlierSettings,
                through: sliceEnd, tau: Double(windowDays) * (4.0 / 7.0)
            )
            return BodyMeasurementTrendEngine.renderedPoints(dailyPoints, steps: smoothed, from: sliceStart)
        }
        let lookback = max(0, windowDays - 1)
        let firstNeededLeft = BodyMeasurementTrendEngine.lowerBound(dayOrdinals, target: dayOrdinals[sliceStart] - lookback)

        var left = firstNeededLeft
        var runningSum = 0.0
        for idx in firstNeededLeft..<sliceStart {
            runningSum += dailyPoints[idx].rawValue
        }

        var result: [MetricTrendPoint] = []
        result.reserveCapacity(sliceEnd - sliceStart + 1)

        for right in sliceStart...sliceEnd {
            let current = dailyPoints[right]
            runningSum += current.rawValue
            let minOrd = dayOrdinals[right] - lookback
            while left < right && dayOrdinals[left] < minOrd {
                runningSum -= dailyPoints[left].rawValue
                left += 1
            }
            let rolling = runningSum / Double(right - left + 1)
            result.append(MetricTrendPoint(
                id: current.id,
                date: current.date,
                rawValue: current.rawValue,
                rollingAverage: rolling,
                sampleCount: current.sampleCount
            ))
        }
        return result
    }

    private enum DownsampleMode {
        case threeDay
        case weekly
        case monthly
    }

    /// Streaming O(W) 3-day, weekly, or monthly bucket downsampler without dictionary sorting overhead.
    private static func downsamplePoints(
        _ points: [MetricTrendPoint],
        mode: DownsampleMode,
        calendar: Calendar
    ) -> [MetricTrendPoint] {
        guard let first = points.first else { return [] }

        var buckets: [(keyDate: Date, startIndex: Int, endIndex: Int)] = []
        buckets.reserveCapacity(mode == .monthly ? 36 : 64)

        switch mode {
        case .monthly:
            var currentKey = -1
            for (idx, pt) in points.enumerated() {
                let comps = calendar.dateComponents([.year, .month], from: pt.date)
                let key = (comps.year ?? 0) * 12 + (comps.month ?? 0)
                if key == currentKey, !buckets.isEmpty {
                    buckets[buckets.count - 1].endIndex = idx
                } else {
                    currentKey = key
                    buckets.append((pt.date, idx, idx))
                }
            }
        case .weekly:
            let anchorWeekStart = calendar.dateInterval(of: .weekOfYear, for: first.date)
                .map { calendar.startOfDay(for: $0.start) } ?? first.date
            let startOffset = BodyMeasurementTrendEngine.dayOrdinal(of: first.date, relativeTo: anchorWeekStart)
            var currentWeek = -1
            for (idx, pt) in points.enumerated() {
                let ord = BodyMeasurementTrendEngine.dayOrdinal(of: pt.date, relativeTo: first.date)
                let week = (ord + startOffset) / 7
                if week == currentWeek, !buckets.isEmpty {
                    buckets[buckets.count - 1].endIndex = idx
                } else {
                    currentWeek = week
                    buckets.append((pt.date, idx, idx))
                }
            }
        case .threeDay:
            var currentBucket = -1
            for (idx, pt) in points.enumerated() {
                let ord = BodyMeasurementTrendEngine.dayOrdinal(of: pt.date, relativeTo: first.date)
                let b = ord / 3
                if b == currentBucket, !buckets.isEmpty {
                    buckets[buckets.count - 1].endIndex = idx
                } else {
                    currentBucket = b
                    buckets.append((pt.date, idx, idx))
                }
            }
        }

        let lastBucketIdx = buckets.count - 1
        if first.outlier != nil {
            // Actions must point to real days. Keep the strongest extra marks with bounded storage.
            var selected = Set<Int>()
            for (index, bucket) in buckets.enumerated() {
                if index == 0 { selected.insert(0) }
                else if index == lastBucketIdx { selected.insert(bucket.endIndex) }
                else { selected.insert((bucket.startIndex + bucket.endIndex + 1) / 2) }
            }
            selected.insert(points.count - 1)
            var extras: [(index: Int, magnitude: Double)] = []
            for i in points.indices where !selected.contains(i) {
                guard let info = points[i].outlier, info.isFlagged || info.isManual else { continue }
                let magnitude = abs(info.residual)
                let slot = extras.firstIndex { magnitude > $0.magnitude } ?? extras.count
                if slot >= 12 { continue }
                extras.insert((i, magnitude), at: slot)
                if extras.count > 12 { extras.removeLast() }
            }
            selected.formUnion(extras.map(\.index))
            return points.indices.compactMap { selected.contains($0) ? points[$0] : nil }
        }

        var result: [MetricTrendPoint] = []
        result.reserveCapacity(buckets.count)
        for (bIdx, bucket) in buckets.enumerated() {
            if bIdx == 0 || bIdx == lastBucketIdx {
                result.append(points[bIdx == 0 ? 0 : bucket.endIndex])
                continue
            }
            let count = bucket.endIndex - bucket.startIndex + 1
            var sumRaw = 0.0
            var sumRolling = 0.0
            var totalSamples = 0
            for i in bucket.startIndex...bucket.endIndex {
                let pt = points[i]
                sumRaw += pt.rawValue
                sumRolling += pt.rollingAverage
                totalSamples += pt.sampleCount
            }
            let denom = Double(count)
            let displayDate = points[bucket.startIndex + count / 2].date
            result.append(MetricTrendPoint(
                id: bucket.keyDate,
                date: displayDate,
                rawValue: sumRaw / denom,
                rollingAverage: sumRolling / denom,
                sampleCount: totalSamples
            ))
        }
        return result
    }
}

public enum BodyMeasurementTrendEngine {
    public static let standardPeriods = [3, 7, 14, 30, 90]
    public static let maxWeeklyAveragesCount = 12

    /// Exact integer calendar-day offset between two local start-of-day dates (DST-invariant for shifts < ±12h).
    @inline(__always)
    public static func dayOrdinal(of dayStart: Date, relativeTo origin: Date) -> Int {
        Int((dayStart.timeIntervalSince(origin) / 86_400.0).rounded())
    }

    /// First index in sorted ascending `values` with `values[idx] >= target`.
    @inline(__always)
    static func lowerBound(_ values: [Int], target: Int) -> Int {
        var lo = 0
        var hi = values.count
        while lo < hi {
            let mid = (lo + hi) >> 1
            if values[mid] < target {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return lo
    }

    /// First index in sorted ascending `values` with `values[idx] > target`.
    @inline(__always)
    static func upperBound(_ values: [Int], target: Int) -> Int {
        var lo = 0
        var hi = values.count
        while lo < hi {
            let mid = (lo + hi) >> 1
            if values[mid] <= target {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return lo
    }

    /// Pre-computes all 5 metric analyses in one pass sharing `calendar.startOfDay` work across metrics.
    public static func analyzeAll(
        _ weighIns: [BodyMeasurement],
        calendar: Calendar = .current,
        outlierSettings: TrendOutlierSettings = .default
    ) -> [BodyMetric: MetricTrendAnalysis] {
        var precomputedDays: [Date] = []
        precomputedDays.reserveCapacity(weighIns.count)
        for entry in weighIns {
            precomputedDays.append(calendar.startOfDay(for: entry.date))
        }

        var result: [BodyMetric: MetricTrendAnalysis] = [:]
        result.reserveCapacity(BodyMetric.allCases.count)
        for metric in BodyMetric.allCases {
            result[metric] = analyze(weighIns, metric: metric, calendar: calendar,
                                     outlierSettings: outlierSettings, precomputedDays: precomputedDays)
        }
        return result
    }

    public static func analyze(
        _ weighIns: [BodyMeasurement],
        metric: BodyMetric,
        calendar: Calendar = .current,
        outlierSettings: TrendOutlierSettings = .default
    ) -> MetricTrendAnalysis {
        analyze(weighIns, metric: metric, calendar: calendar, outlierSettings: outlierSettings, precomputedDays: nil)
    }

    private static func analyze(
        _ weighIns: [BodyMeasurement],
        metric: BodyMetric,
        calendar: Calendar,
        outlierSettings: TrendOutlierSettings,
        precomputedDays: [Date]?
    ) -> MetricTrendAnalysis {
        var groupedSums: [Date: (sum: Double, count: Int)] = [:]
        groupedSums.reserveCapacity(weighIns.count)
        var latestRawDate: Date?

        for idx in 0..<weighIns.count {
            let entry = weighIns[idx]
            guard let value = metric.value(from: entry), value.isFinite else { continue }
            let day = precomputedDays?[idx] ?? calendar.startOfDay(for: entry.date)
            if var acc = groupedSums[day] {
                acc.sum += value
                acc.count += 1
                groupedSums[day] = acc
            } else {
                groupedSums[day] = (value, 1)
            }
            if let existingLatest = latestRawDate {
                if entry.date > existingLatest { latestRawDate = entry.date }
            } else {
                latestRawDate = entry.date
            }
        }

        let sortedDays = groupedSums.keys.sorted()
        guard let origin = sortedDays.first else {
            let emptyPeriods = standardPeriods.map {
                TrendPeriodDelta(
                    periodDays: $0,
                    label: "\($0)-day",
                    delta: nil,
                    direction: nil,
                    actualSpanDays: nil,
                    weeklyRate: nil,
                    percentDelta: nil,
                    sparklinePoints: []
                )
            }
            return MetricTrendAnalysis(
                metric: metric,
                dailyPoints: [],
                latestPoint: nil,
                latestRawDate: nil,
                overallDirection: .steady,
                periods: emptyPeriods,
                projected30DayValue: nil,
                weeklyAverages: [],
                momentum: nil,
                dayOrdinals: [],
                isRobustMode: outlierSettings.isEnabled,
                outlierSettings: outlierSettings
            )
        }

        let count = sortedDays.count
        var dayOrdinals: [Int] = []
        dayOrdinals.reserveCapacity(count)
        var dailyPoints: [MetricTrendPoint] = []
        dailyPoints.reserveCapacity(count)

        // Classic 7-day inclusive trailing window [ord - 6, ord] via O(N) sliding sum.
        var left = 0
        var windowSum = 0.0
        for right in 0..<count {
            let day = sortedDays[right]
            let agg = groupedSums[day]!
            let avg = agg.sum / Double(agg.count)
            let ord = dayOrdinal(of: day, relativeTo: origin)
            dayOrdinals.append(ord)

            var rolling = avg
            if !outlierSettings.isEnabled {
                windowSum += avg
                let minOrd = ord - 6
                while left < right && dayOrdinals[left] < minOrd {
                    windowSum -= dailyPoints[left].rawValue
                    left += 1
                }
                rolling = windowSum / Double(right - left + 1)
            }
            dailyPoints.append(MetricTrendPoint(
                id: day,
                date: day,
                rawValue: avg,
                rollingAverage: rolling,
                sampleCount: agg.count,
                dayKey: outlierSettings.isEnabled ? dayKey(for: day, calendar: calendar) : ""
            ))
        }

        var rhythm: PersonalWeeklyRhythm?
        if outlierSettings.isEnabled {
            let steps = holt(dailyPoints, ordinals: dayOrdinals, metric: metric,
                             settings: outlierSettings, through: count - 1, tau: 4)
            let firstWeekday = calendar.component(.weekday, from: origin)
            rhythm = PersonalWeeklyRhythmEngine.analyze(steps, originWeekday: firstWeekday,
                                                         config: metric.tuning, calendar: calendar)
            let infos = OutlierClassifier.classify(steps, originWeekday: firstWeekday,
                                                   rhythm: rhythm, config: metric.tuning)
            dailyPoints = renderedPoints(dailyPoints, steps: steps, classifications: infos, from: 0)
        }

        let latest = dailyPoints[count - 1]
        // Keep excluded days in the ledger and chart, but never use them as observations.
        let hasExclusions = outlierSettings.isEnabled && outlierSettings.manualOverrides.values.contains(.outlier)
        let eligible = hasExclusions ? dailyPoints.filter(\.isEligible) : dailyPoints
        let ordinals = hasExclusions ? dayOrdinals.indices.compactMap {
            dailyPoints[$0].isEligible ? dayOrdinals[$0] : nil
        } : dayOrdinals

        let periods = standardPeriods.map {
            computePeriodDelta(periodDays: $0, dailyPoints: eligible, dayOrdinals: ordinals,
                               archiveEnd: dayOrdinals[count - 1], metric: metric)
        }
        let projected30Day = compute30DayProjection(periods: periods, dailyPoints: eligible, metric: metric)
        let overallDirection = computeOverallDirection(periods: periods, dailyPoints: eligible, metric: metric)

        let weeklyAverages = WeeklyCenterAggregator.computeWeeklyAverages(
            dailyPoints: dailyPoints,
            dayOrdinals: dayOrdinals,
            calendar: calendar
        )

        let momentum = computeMomentum(dailyPoints: eligible, dayOrdinals: ordinals, metric: metric)

        return MetricTrendAnalysis(
            metric: metric,
            dailyPoints: dailyPoints,
            latestPoint: latest,
            latestRawDate: latestRawDate,
            overallDirection: overallDirection,
            periods: periods,
            projected30DayValue: projected30Day,
            weeklyAverages: weeklyAverages,
            momentum: momentum,
            dayOrdinals: dayOrdinals,
            isRobustMode: outlierSettings.isEnabled,
            weeklyRhythm: rhythm,
            outlierSettings: outlierSettings
        )
    }

    fileprivate static func holt(
        _ points: [MetricTrendPoint], ordinals: [Int], metric: BodyMetric,
        settings: TrendOutlierSettings, through end: Int, tau: Double
    ) -> [HoltStep] {
        let observations = points.indices.map { i in
            SeriesObservation(ordinal: ordinals[i], rawValue: points[i].rawValue,
                              manual: settings.manualOverrides[points[i].dayKey])
        }
        return DampedHuberHoltFilter.filter(observations, config: metric.tuning, through: end, tau: tau)
    }

    fileprivate static func renderedPoints(
        _ points: [MetricTrendPoint], steps: [HoltStep], classifications: [PointOutlierInfo]? = nil, from start: Int
    ) -> [MetricTrendPoint] {
        // Classification is retrospective. It must never change the analytical level.
        var result: [MetricTrendPoint] = []
        result.reserveCapacity(steps.count - start)
        for i in start..<steps.count {
            let point = points[i]
            let step = steps[i]
            guard let info = classifications?[i] ?? point.outlier else { continue }
            let status = PointOutlierInfo(kind: info.kind, confirmation: info.confirmation,
                                          residual: point.rawValue - step.prediction, dampingWeight: step.weight)
            result.append(MetricTrendPoint(id: point.id, date: point.date, rawValue: point.rawValue,
                                           rollingAverage: step.level, sampleCount: point.sampleCount,
                                           dayKey: point.dayKey, outlier: status))
        }
        return result
    }

    // MARK: - Dieting Momentum (21–28d Smoothed Trend OLS or Theil-Sen Rate + Acceleration / Plateau)

    private static func computeMomentum(
        dailyPoints: [MetricTrendPoint],
        dayOrdinals: [Int],
        metric: BodyMetric
    ) -> MetricMomentum? {
        let count = dailyPoints.count
        guard count >= 4, let latest = dailyPoints.last else { return nil }

        let latestOrd = dayOrdinals[count - 1]
        let lastIdx = count - 1

        // Prefer 21-day window of 7d-smoothed trend points (or 28d when sparse) so short-term water/glycogen
        // swings never fabricate extreme rates; allow 14d only for brand-new histories (< 14d total span).
        // Classic keeps its inclusive endpoints. Robust windows contain at most 28 calendar days.
        let robust = latest.outlier != nil
        let inset = robust ? 1 : 0
        let idx21 = lowerBound(dayOrdinals, target: latestOrd - 21 + inset)
        let count21 = count - idx21
        let span21 = idx21 < count ? (latestOrd - dayOrdinals[idx21]) : 0

        let idx28 = lowerBound(dayOrdinals, target: latestOrd - 28 + inset)
        let count28 = count - idx28
        let span28 = idx28 < count ? (latestOrd - dayOrdinals[idx28]) : 0

        let activeStartIdx: Int
        let priorAnchorOrd: Int
        if count21 >= 6 && span21 >= 14 {
            activeStartIdx = idx21
            priorAnchorOrd = latestOrd - 21
        } else if count28 >= 4 && span28 >= 14 {
            activeStartIdx = idx28
            priorAnchorOrd = latestOrd - 28
        } else {
            activeStartIdx = lowerBound(dayOrdinals, target: latestOrd - 14)
            priorAnchorOrd = latestOrd - 14
        }

        let activeCount = count - activeStartIdx
        guard activeCount >= 4 else { return nil }
        let spanDays = latestOrd - dayOrdinals[activeStartIdx]
        guard spanDays >= 6,
              let slopePerDay = trendSlopePerDay(
                points: dailyPoints,
                dayOrdinals: dayOrdinals,
                startIdx: activeStartIdx,
                endIdx: lastIdx
              ) else {
            return nil
        }

        let ratePerWeek = slopePerDay * 7.0
        let percentPerWeek: Double? = (metric == .weight || metric == .leanMass) && latest.rollingAverage > 1e-6
            ? (ratePerWeek / latest.rollingAverage) * 100.0
            : nil

        // Prior 28-day smoothed trend window preceding activeWindow for acceleration / slowing / plateau detection.
        let priorStartIdx = lowerBound(dayOrdinals, target: priorAnchorOrd - 28 + inset)
        let priorEndIdx = upperBound(dayOrdinals, target: priorAnchorOrd) - 1
        let priorRatePerWeek: Double?
        if priorEndIdx >= priorStartIdx,
           (priorEndIdx - priorStartIdx + 1) >= 4,
           (dayOrdinals[priorEndIdx] - dayOrdinals[priorStartIdx]) >= 10,
           let priorSlope = trendSlopePerDay(
            points: dailyPoints,
            dayOrdinals: dayOrdinals,
            startIdx: priorStartIdx,
            endIdx: priorEndIdx
           ) {
            priorRatePerWeek = priorSlope * 7.0
        } else {
            priorRatePerWeek = nil
        }

        let state = classifyMomentumState(
            ratePerWeek: ratePerWeek,
            priorRatePerWeek: priorRatePerWeek,
            metric: metric,
            referenceValue: latest.rollingAverage
        )

        return MetricMomentum(
            ratePerWeek: ratePerWeek,
            percentPerWeek: percentPerWeek,
            priorRatePerWeek: priorRatePerWeek,
            state: state,
            spanDays: spanDays,
            sampleDays: activeCount
        )
    }

    private static func trendSlopePerDay(
        points: [MetricTrendPoint],
        dayOrdinals: [Int],
        startIdx: Int,
        endIdx: Int
    ) -> Double? {
        let count = endIdx - startIdx + 1
        guard count >= 2 else { return nil }
        if points[startIdx].outlier != nil {
            return TheilSenEstimator.slope((startIdx...endIdx).map {
                (dayOrdinals[$0], points[$0].rollingAverage)
            })
        }
        let baseOrd = dayOrdinals[startIdx]
        let n = Double(count)

        var sumX = 0.0
        var sumY = 0.0
        for i in startIdx...endIdx {
            sumX += Double(dayOrdinals[i] - baseOrd)
            sumY += points[i].rollingAverage
        }
        let meanX = sumX / n
        let meanY = sumY / n

        var sxx = 0.0
        var sxy = 0.0
        for i in startIdx...endIdx {
            let dx = Double(dayOrdinals[i] - baseOrd) - meanX
            sxx += dx * dx
            sxy += dx * (points[i].rollingAverage - meanY)
        }
        guard sxx > 1e-6 else { return nil }
        return sxy / sxx
    }

    private static func classifyMomentumState(
        ratePerWeek: Double,
        priorRatePerWeek: Double?,
        metric: BodyMetric,
        referenceValue: Double
    ) -> MomentumState {
        let plateauFloor: Double
        if metric == .weight {
            plateauFloor = max(0.10, referenceValue * 0.0015) // ~0.15% BW/week
        } else {
            plateauFloor = max(metric.noiseDeadband * 0.75, 0.08)
        }

        if abs(ratePerWeek) < plateauFloor {
            return .plateau
        }

        guard let prior = priorRatePerWeek else {
            return .steadyPace
        }

        if abs(prior) < plateauFloor {
            return .accelerating
        }

        if (ratePerWeek > 0 && prior < 0) || (ratePerWeek < 0 && prior > 0) {
            return .reversing
        }

        let ratio = abs(ratePerWeek) / max(abs(prior), 1e-6)
        if ratio >= 1.25 {
            return .accelerating
        }
        if ratio <= 0.75 {
            return .slowing
        }
        return .steadyPace
    }

    // MARK: - Multi-Period Deltas & 30-Day Projection

    private static func computePeriodDelta(
        periodDays: Int,
        dailyPoints: [MetricTrendPoint],
        dayOrdinals: [Int],
        archiveEnd: Int,
        metric: BodyMetric
    ) -> TrendPeriodDelta {
        let label = "\(periodDays)-day"
        let count = dailyPoints.count
        // An excluded tail must not move a recent period back to an older pair of readings.
        guard count >= 2, let latest = dailyPoints.last,
              latest.outlier == nil || dayOrdinals[count - 2] >= archiveEnd - periodDays else {
            return TrendPeriodDelta(
                periodDays: periodDays,
                label: label,
                delta: nil,
                direction: nil,
                actualSpanDays: nil,
                weeklyRate: nil,
                percentDelta: nil,
                sparklinePoints: []
            )
        }

        let latestOrd = dayOrdinals[count - 1]
        let targetOrd = latestOrd - periodDays
        let maxAnchorAgeDays = max(periodDays * 2, periodDays + 7)
        let minRequiredSpan = max(2, Int(Double(periodDays) * 0.6))

        let anchorIdx: Int?
        let onOrBeforeIdx = upperBound(dayOrdinals, target: targetOrd) - 1
        if onOrBeforeIdx >= 0, (latestOrd - dayOrdinals[onOrBeforeIdx]) <= maxAnchorAgeDays {
            anchorIdx = onOrBeforeIdx
        } else {
            let earliestEligibleIdx = lowerBound(dayOrdinals, target: latestOrd - maxAnchorAgeDays)
            if earliestEligibleIdx < count - 1 {
                let age = latestOrd - dayOrdinals[earliestEligibleIdx]
                if age >= minRequiredSpan && age <= maxAnchorAgeDays {
                    anchorIdx = earliestEligibleIdx
                } else {
                    anchorIdx = nil
                }
            } else {
                anchorIdx = nil
            }
        }

        guard let idx = anchorIdx, idx < count - 1, archiveEnd - dayOrdinals[idx] <= maxAnchorAgeDays else {
            return TrendPeriodDelta(
                periodDays: periodDays,
                label: label,
                delta: nil,
                direction: nil,
                actualSpanDays: nil,
                weeklyRate: nil,
                percentDelta: nil,
                sparklinePoints: []
            )
        }

        let anchorPoint = dailyPoints[idx]
        let actualSpan = max(1, latestOrd - dayOrdinals[idx])
        let delta = latest.rollingAverage - anchorPoint.rollingAverage
        let direction = TrendDirection.classify(delta: delta, deadband: metric.noiseDeadband)
        let weeklyRate = actualSpan >= 3 ? (delta / Double(actualSpan)) * 7.0 : nil
        let percentDelta = anchorPoint.rollingAverage > 1e-6
            ? (delta / anchorPoint.rollingAverage) * 100.0
            : nil
        let sparkline = Array(dailyPoints[idx...])

        return TrendPeriodDelta(
            periodDays: periodDays,
            label: label,
            delta: delta,
            direction: direction,
            actualSpanDays: actualSpan,
            weeklyRate: weeklyRate,
            percentDelta: percentDelta,
            sparklinePoints: sparkline
        )
    }

    private static func compute30DayProjection(
        periods: [TrendPeriodDelta],
        dailyPoints: [MetricTrendPoint],
        metric: BodyMetric
    ) -> Double? {
        guard dailyPoints.count >= 2, let latest = dailyPoints.last else { return nil }

        let candidates: [(periodDays: Int, minActualSpan: Int)] = [
            (30, 21),
            (14, 10),
            (7, 6)
        ]

        for candidate in candidates {
            if let period = periods.first(where: { $0.periodDays == candidate.periodDays }),
               let delta = period.delta,
               let actualSpan = period.actualSpanDays,
               actualSpan >= candidate.minActualSpan {
                let ratePerDay = delta / Double(actualSpan)
                let projected = latest.rollingAverage + ratePerDay * 30.0
                let bounds = metric.physiologicalBounds
                return min(max(projected, bounds.lowerBound), bounds.upperBound)
            }
        }

        return nil
    }

    private static func computeOverallDirection(
        periods: [TrendPeriodDelta],
        dailyPoints: [MetricTrendPoint],
        metric: BodyMetric
    ) -> TrendDirection {
        // Prefer the shortest recent window showing a real move beyond noise (7d -> 14d -> 30d -> 3d),
        // so sustainable monthly cuts/bulks register cleanly while flat plateaus stay .steady.
        var foundAnyRecent = false
        for days in [7, 14, 30, 3] {
            if let dir = periods.first(where: { $0.periodDays == days })?.direction {
                foundAnyRecent = true
                if dir != .steady {
                    return dir
                }
            }
        }
        if foundAnyRecent {
            return .steady
        }
        if let first = dailyPoints.first, let last = dailyPoints.last, first.date < last.date {
            return TrendDirection.classify(delta: last.rollingAverage - first.rollingAverage, deadband: metric.noiseDeadband)
        }
        return .steady
    }
}
