// MetricTrendEngine.swift — Pure domain range-aware trend math, weekly averages, dieting momentum, and 30-day projection.
// INVARIANT: Strictly Sendable Foundation-only math (zero SwiftUI/UIKit imports); never fabricates deltas or projections beyond actual data span.
// WHY: Powers Bevel-style period-aware Trends, Weekly Averages, and Momentum across all 5 Apple Health Body Measurements with deterministic tests.

import Foundation

enum OutlierOverride: String, Codable, Equatable, Sendable {
    case outlier, normal
}

struct TrendOutlierSettings: Codable, Equatable, Sendable {
    var isEnabled = false
    var manualOverrides: [String: OutlierOverride] = [:]
    static let `default` = TrendOutlierSettings()
}

extension TrendOutlierSettings {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try values.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        manualOverrides = try values.decodeIfPresent([String: OutlierOverride].self, forKey: .manualOverrides) ?? [:]
    }
}

enum OutlierKind: String, Equatable, Sendable {
    case normal, spike, dip, sustainedShift
}

enum OutlierConfirmation: String, Equatable, Sendable {
    case none, pending, confirmedTransient, confirmedSustained, manualOutlier, manualNormal
}

struct PointOutlierInfo: Equatable, Sendable {
    let kind: OutlierKind
    let confirmation: OutlierConfirmation
    let residual: Double
    let dampingWeight: Double

    var isFlagged: Bool { kind == .spike || kind == .dip || confirmation == .manualOutlier }
    var isManual: Bool { confirmation == .manualOutlier || confirmation == .manualNormal }
    var nextOverride: OutlierOverride? {
        if isManual { return nil }
        return isFlagged ? .normal : .outlier
    }
}

struct WeeklyRhythmDay: Identifiable, Equatable, Sendable {
    var id: Int { weekday }
    let weekday: Int
    let shortLabel: String
    let medianOffset: Double
    let sampleCount: Int
}

struct PersonalWeeklyRhythm: Equatable, Sendable {
    let days: [WeeklyRhythmDay]
    let peakDay: WeeklyRhythmDay
    let troughDay: WeeklyRhythmDay
    let amplitude: Double
    let weeksAnalyzed: Int
}

enum ChartMetric: String, CaseIterable, Identifiable, Sendable {
    case weight
    case bodyFat
    case leanMass
    case bmi
    case waist

    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .weight: return "Weight"
        case .bodyFat: return "Fat"
        case .leanMass: return "Lean"
        case .bmi: return "BMI"
        case .waist: return "Waist"
        }
    }

    var fullTitle: String {
        switch self {
        case .weight: return "Weight"
        case .bodyFat: return "Body Fat"
        case .leanMass: return "Lean Mass"
        case .bmi: return "BMI"
        case .waist: return "Waist"
        }
    }

    var lowercaseLabel: String {
        switch self {
        case .weight: return "weight"
        case .bodyFat: return "body fat"
        case .leanMass: return "lean mass"
        case .bmi: return "BMI"
        case .waist: return "waist"
        }
    }

    var unit: String {
        switch self {
        case .weight, .leanMass: return "kg"
        case .bodyFat: return "%"
        case .bmi: return ""
        case .waist: return "cm"
        }
    }

    var icon: String {
        switch self {
        case .weight: return "scalemass"
        case .bodyFat: return "percent"
        case .leanMass: return "figure.strengthtraining.traditional"
        case .bmi: return "figure.stand"
        case .waist: return "ruler"
        }
    }

    var precision: Int {
        switch self {
        case .weight, .bodyFat, .leanMass, .bmi, .waist:
            return 1
        }
    }

    var noiseDeadband: Double {
        switch self {
        case .weight: return 0.15
        case .leanMass: return 0.15
        case .bodyFat: return 0.2
        case .bmi: return 0.1
        case .waist: return 0.3
        }
    }

    // Each row uses the native units of its metric (percentage points for body fat).
    private var tuning: (floor: Double, cap: Double, huber: Double, flag: Double, rhythm: Double, velocity: Double) {
        switch self {
        case .weight:   (0.24, 0.65, 0.55, 0.80, 0.35, 0.20)
        case .bodyFat:  (0.25, 0.80, 0.60, 0.90, 0.40, 0.25)
        case .leanMass: (0.22, 0.60, 0.50, 0.75, 0.35, 0.18)
        case .bmi:      (0.08, 0.22, 0.18, 0.27, 0.12, 0.07)
        case .waist:    (0.40, 1.20, 0.90, 1.40, 0.60, 0.30)
        }
    }

    var robustSigmaFloor: Double { tuning.floor }
    var robustSigmaCap: Double { tuning.cap }
    var huberDeltaFloor: Double { tuning.huber }
    var outlierFlagFloor: Double { tuning.flag }
    var rhythmMinAmplitude: Double { tuning.rhythm }
    var maxDailyVelocity: Double { tuning.velocity }

    var physiologicalBounds: ClosedRange<Double> {
        switch self {
        case .weight: return 20.0...300.0
        case .bodyFat: return 3.0...65.0
        case .leanMass: return 15.0...200.0
        case .bmi: return 10.0...80.0
        case .waist: return 30.0...220.0
        }
    }

    func value(from entry: HealthWeighIn) -> Double? {
        switch self {
        case .weight: return entry.weightKg
        case .bodyFat: return entry.bodyFatPercent
        case .leanMass: return entry.leanMassKg
        case .bmi: return entry.bmi
        case .waist: return entry.waistCm
        }
    }

    func formattedNumber(_ value: Double) -> String {
        let normalized = normalizedForDisplay(value)
        return String(format: "%.*f", precision, normalized)
    }

    func weeklyNumber(_ value: Double) -> String {
        self == .weight ? String(format: "%.2f", value) : formattedNumber(value)
    }

    func formattedValue(_ value: Double) -> String {
        appendUnit(to: formattedNumber(value))
    }

    func formattedSignedDelta(_ delta: Double) -> String {
        let normalized = normalizedForDisplay(delta)
        let number: String
        if normalized == 0 {
            number = String(format: "%.*f", precision, 0.0)
        } else {
            number = String(format: "%+.*f", precision, normalized)
        }
        return appendUnit(to: number)
    }

    func formattedWeeklyRate(_ ratePerWeek: Double) -> String {
        let factor = pow(10.0, Double(precision))
        let rounded = (ratePerWeek * factor).rounded() / factor
        let normalized = rounded == 0 ? 0.0 : rounded
        let num = normalized == 0
            ? String(format: "%.*f", precision, 0.0)
            : String(format: "%+.*f", precision, normalized)
        switch self {
        case .bodyFat: return "\(num)%/wk"
        case .bmi: return "\(num)/wk"
        case .weight, .leanMass, .waist: return "\(num) \(unit)/wk"
        }
    }

    private func normalizedForDisplay(_ value: Double) -> Double {
        let factor = pow(10.0, Double(precision))
        let rounded = (value * factor).rounded() / factor
        return rounded == 0 ? 0.0 : rounded
    }

    private func appendUnit(to number: String) -> String {
        switch self {
        case .bodyFat:
            return "\(number)%"
        case .bmi:
            return number
        case .weight, .leanMass, .waist:
            return "\(number) \(unit)"
        }
    }
}

enum TrendWindowRange: String, CaseIterable, Identifiable, Sendable {
    case goal = "Goal"
    case thirtyDays = "30D"
    case threeMonths = "3M"
    case sixMonths = "6M"
    case oneYear = "1Y"
    case all = "All"

    var id: String { rawValue }

    static var standardCases: [TrendWindowRange] {
        [.thirtyDays, .threeMonths, .sixMonths, .oneYear, .all]
    }

    static func visibleCases(hasGoal: Bool) -> [TrendWindowRange] {
        hasGoal ? [.goal, .thirtyDays, .threeMonths, .sixMonths, .oneYear, .all] : standardCases
    }

    var windowDays: Int? {
        switch self {
        case .thirtyDays: return 30
        case .threeMonths: return 90
        case .sixMonths: return 180
        case .oneYear: return 365
        case .all, .goal: return nil
        }
    }

    func smoothingDays(forSpanDays spanDays: Int) -> Int {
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

enum TrendDirection: String, Equatable, Sendable {
    case decreasing
    case increasing
    case steady

    var label: String {
        switch self {
        case .decreasing: return "Decreasing"
        case .increasing: return "Increasing"
        case .steady: return "Steady"
        }
    }

    var symbolName: String {
        switch self {
        case .decreasing: return "arrow.down.circle.fill"
        case .increasing: return "arrow.up.circle.fill"
        case .steady: return "arrow.right.circle.fill"
        }
    }

    var chartTrendSymbol: String {
        switch self {
        case .decreasing: return "chart.line.downtrend.xyaxis"
        case .increasing: return "chart.line.uptrend.xyaxis"
        case .steady: return "chart.line.flattrend.xyaxis"
        }
    }

    static func classify(delta: Double, deadband: Double) -> TrendDirection {
        if delta <= -deadband { return .decreasing }
        if delta >= deadband { return .increasing }
        return .steady
    }
}

struct MetricTrendPoint: Identifiable, Equatable, Sendable {
    let id: Date
    let date: Date
    let rawValue: Double
    let rollingAverage: Double
    let sampleCount: Int
    let dayKey: String
    let outlier: PointOutlierInfo?
    var isEligible: Bool { outlier?.confirmation != .manualOutlier }

    init(id: Date, date: Date, rawValue: Double, rollingAverage: Double, sampleCount: Int,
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

struct TrendPeriodDelta: Identifiable, Equatable, Sendable {
    var id: Int { periodDays }
    let periodDays: Int
    let label: String
    let delta: Double?
    let direction: TrendDirection?
    let actualSpanDays: Int?
    let weeklyRate: Double?
    let percentDelta: Double?
    let sparklinePoints: [MetricTrendPoint]
}

struct WeeklyMetricAverage: Identifiable, Equatable, Sendable {
    var id: Date { weekStart }
    let weekStart: Date
    let weekEnd: Date
    let meanValue: Double
    let dayCount: Int
    let isCurrentWeek: Bool
    let deltaFromPreviousWeek: Double?
    let percentDeltaFromPreviousWeek: Double?

    let rawMeanValue: Double
    let spikeCount: Int
    let dipCount: Int
    let manualOutlierCount: Int

    init(weekStart: Date, weekEnd: Date, meanValue: Double, dayCount: Int, isCurrentWeek: Bool,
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

    var outlierCount: Int { spikeCount + dipCount + manualOutlierCount }
    var eligibleDayCount: Int { dayCount - manualOutlierCount }
    var hasEligibleData: Bool { eligibleDayCount > 0 }

    func hasRobustDivergence(for metric: ChartMetric) -> Bool {
        hasEligibleData && metric.weeklyNumber(meanValue) != metric.weeklyNumber(rawMeanValue)
    }

    var isLowConfidence: Bool {
        !isCurrentWeek && eligibleDayCount < 3
    }
}

enum MomentumState: String, Equatable, Sendable {
    case accelerating
    case steadyPace
    case slowing
    case plateau
    case reversing

    var label: String {
        switch self {
        case .accelerating: return "Accelerating"
        case .steadyPace: return "Steady Pace"
        case .slowing: return "Slowing"
        case .plateau: return "Plateau"
        case .reversing: return "Shifting"
        }
    }

    var symbolName: String {
        switch self {
        case .accelerating: return "bolt.fill"
        case .steadyPace: return "waveform.path.ecg"
        case .slowing: return "tortoise.fill"
        case .plateau: return "equal.circle.fill"
        case .reversing: return "arrow.triangle.2.circlepath"
        }
    }
}

struct MetricMomentum: Equatable, Sendable {
    let ratePerWeek: Double
    let percentPerWeek: Double?
    let priorRatePerWeek: Double?
    let state: MomentumState
    let spanDays: Int
    let sampleDays: Int
}

struct MetricTrendWindow: Equatable, Sendable {
    let range: TrendWindowRange
    let pageOffset: Int
    let startDate: Date
    let endDate: Date
    let smoothingDays: Int
    let points: [MetricTrendPoint]
    let windowDelta: Double?
    let windowDirection: TrendDirection
    let windowRatePerWeek: Double?
    let canPageBackward: Bool
    let canPageForward: Bool
    let isDownsampled: Bool

    /// Display dates are strictly increasing. Preserve the earlier reading on ties.
    func nearestPoint(to date: Date) -> MetricTrendPoint? {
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

struct MetricTrendAnalysis: Equatable, Sendable {
    let metric: ChartMetric
    let dailyPoints: [MetricTrendPoint]
    let latestPoint: MetricTrendPoint?
    let latestRawDate: Date?
    let overallDirection: TrendDirection
    let periods: [TrendPeriodDelta]
    let projected30DayValue: Double?
    let weeklyAverages: [WeeklyMetricAverage]
    let momentum: MetricMomentum?
    /// DST-exact calendar-day offsets from `dailyPoints[0].date`, enabling O(log N) slicing and O(W) rolling windows with zero inner-loop Calendar allocations.
    let dayOrdinals: [Int]
    let isRobustMode: Bool
    let weeklyRhythm: PersonalWeeklyRhythm?
    let outlierSettings: TrendOutlierSettings
    let eligibleDayCount: Int
    let latestEligiblePoint: MetricTrendPoint?
    var latestOutlier: PointOutlierInfo? { latestPoint?.outlier }
    var flaggedOutlierCount: Int { dailyPoints.count { $0.outlier?.isFlagged == true } }

    init(
        metric: ChartMetric,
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
            self.dayOrdinals = dailyPoints.map { MetricTrendEngine.dayOrdinal(of: $0.date, relativeTo: origin) }
        } else {
            self.dayOrdinals = []
        }
    }

    var sevenDayDelta: TrendPeriodDelta? {
        periods.first { $0.periodDays == 7 }
    }

    var thirtyDayDelta: TrendPeriodDelta? {
        periods.first { $0.periodDays == 30 }
    }

    var primaryBadgePeriod: TrendPeriodDelta? {
        for days in [7, 3, 14, 30, 90] {
            if let match = periods.first(where: { $0.periodDays == days && $0.delta != nil }) {
                return match
            }
        }
        return nil
    }

    func canPageForward(for range: TrendWindowRange, pageOffset: Int) -> Bool {
        range != .all && range != .goal && pageOffset > 0
    }

    func canPageBackward(
        for range: TrendWindowRange,
        pageOffset: Int,
        goalStartDate: Date? = nil,
        calendar: Calendar = .current
    ) -> Bool {
        window(for: range, pageOffset: pageOffset, goalStartDate: goalStartDate, calendar: calendar).canPageBackward
    }

    func windowedPoints(
        for range: TrendWindowRange,
        pageOffset: Int = 0,
        goalStartDate: Date? = nil,
        calendar: Calendar = .current
    ) -> [MetricTrendPoint] {
        window(for: range, pageOffset: pageOffset, goalStartDate: goalStartDate, calendar: calendar).points
    }

    func window(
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
            let startOrd = MetricTrendEngine.dayOrdinal(of: startDay, relativeTo: origin)
            let spanDays = max(1, latestOrd - startOrd)
            let smoothDays = range.smoothingDays(forSpanDays: spanDays)
            let startIdx = MetricTrendEngine.lowerBound(dayOrdinals, target: startOrd)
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
        let startIdx = MetricTrendEngine.lowerBound(dayOrdinals, target: startOrd)
        let endIdx = MetricTrendEngine.upperBound(dayOrdinals, target: endOrd) - 1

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

    func direction(for windowPoints: [MetricTrendPoint]) -> TrendDirection {
        guard let first = windowPoints.first, let last = windowPoints.last, first.date < last.date,
              !isRobustMode || windowPoints.lazy.filter(\.isEligible).prefix(2).count == 2 else {
            return .steady
        }
        return TrendDirection.classify(delta: last.rollingAverage - first.rollingAverage, deadband: metric.noiseDeadband)
    }

    /// Lookup skips manually excluded days and prefers on/before within `maxLookbackDays`,
    /// else first eligible point on/after `date`, else `latestEligiblePoint`.
    func anchorPoint(
        near date: Date,
        maxLookbackDays: Int = 14,
        calendar: Calendar = .current
    ) -> MetricTrendPoint? {
        guard let latest = latestEligiblePoint, let origin = dailyPoints.first?.date else {
            return nil
        }
        let targetDay = calendar.startOfDay(for: date)
        let targetOrd = MetricTrendEngine.dayOrdinal(of: targetDay, relativeTo: origin)

        let split = MetricTrendEngine.upperBound(dayOrdinals, target: targetOrd)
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
        let firstOrd = MetricTrendEngine.dayOrdinal(of: first.date, relativeTo: origin)
        let lastOrd = MetricTrendEngine.dayOrdinal(of: last.date, relativeTo: origin)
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
            let smoothed = MetricTrendEngine.holt(
                dailyPoints, ordinals: dayOrdinals, metric: metric, settings: outlierSettings,
                through: sliceEnd, tau: Double(windowDays) * (4.0 / 7.0)
            )
            return MetricTrendEngine.renderedPoints(dailyPoints, steps: smoothed, from: sliceStart)
        }
        let lookback = max(0, windowDays - 1)
        let firstNeededLeft = MetricTrendEngine.lowerBound(dayOrdinals, target: dayOrdinals[sliceStart] - lookback)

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
            let startOffset = MetricTrendEngine.dayOrdinal(of: first.date, relativeTo: anchorWeekStart)
            var currentWeek = -1
            for (idx, pt) in points.enumerated() {
                let ord = MetricTrendEngine.dayOrdinal(of: pt.date, relativeTo: first.date)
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
                let ord = MetricTrendEngine.dayOrdinal(of: pt.date, relativeTo: first.date)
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

enum MetricTrendEngine {
    static let standardPeriods = [3, 7, 14, 30, 90]
    static let maxWeeklyAveragesCount = 12

    /// Exact integer calendar-day offset between two local start-of-day dates (DST-invariant for shifts < ±12h).
    @inline(__always)
    static func dayOrdinal(of dayStart: Date, relativeTo origin: Date) -> Int {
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

    static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        var greg = Calendar(identifier: .gregorian)
        greg.timeZone = calendar.timeZone
        let parts = greg.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    /// Pre-computes all 5 metric analyses in one pass sharing `calendar.startOfDay` work across metrics.
    static func analyzeAll(
        _ weighIns: [HealthWeighIn],
        calendar: Calendar = .current,
        outlierSettings: TrendOutlierSettings = .default
    ) -> [ChartMetric: MetricTrendAnalysis] {
        var precomputedDays: [Date] = []
        precomputedDays.reserveCapacity(weighIns.count)
        for entry in weighIns {
            precomputedDays.append(calendar.startOfDay(for: entry.date))
        }

        var result: [ChartMetric: MetricTrendAnalysis] = [:]
        result.reserveCapacity(ChartMetric.allCases.count)
        for metric in ChartMetric.allCases {
            result[metric] = analyze(weighIns, metric: metric, calendar: calendar,
                                     outlierSettings: outlierSettings, precomputedDays: precomputedDays)
        }
        return result
    }

    static func analyze(
        _ weighIns: [HealthWeighIn],
        metric: ChartMetric,
        calendar: Calendar = .current,
        outlierSettings: TrendOutlierSettings = .default
    ) -> MetricTrendAnalysis {
        analyze(weighIns, metric: metric, calendar: calendar, outlierSettings: outlierSettings, precomputedDays: nil)
    }

    private static func analyze(
        _ weighIns: [HealthWeighIn],
        metric: ChartMetric,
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
            let weekdays = dayOrdinals.map { (firstWeekday - 1 + $0) % 7 + 1 }
            rhythm = weeklyRhythm(dailyPoints, steps: steps, weekdays: weekdays, ordinals: dayOrdinals,
                                  metric: metric, calendar: calendar)
            dailyPoints = classifiedPoints(dailyPoints, steps: steps, weekdays: weekdays, ordinals: dayOrdinals,
                                           rhythm: rhythm, metric: metric)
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

        let weeklyAverages = computeWeeklyAverages(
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

    // MARK: - Damped Huber-Holt and retrospective classification

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }

    fileprivate struct HoltStep {
        let prediction: Double
        let level: Double
        let sigma: Double
        let gapScale: Double
        let weight: Double
        let manual: OutlierOverride?
    }

    fileprivate static func holt(
        _ points: [MetricTrendPoint], ordinals: [Int], metric: ChartMetric,
        settings: TrendOutlierSettings, through end: Int, tau: Double
    ) -> [HoltStep] {
        let seed = points.lazy.filter { settings.manualOverrides[$0.dayKey] != .outlier }.prefix(3)
        // Without a seed, only the raw points and their override actions are available.
        guard !seed.isEmpty else {
            return points[...end].map {
                HoltStep(prediction: $0.rawValue, level: $0.rawValue, sigma: metric.robustSigmaFloor,
                         gapScale: 1, weight: 0, manual: .outlier)
            }
        }
        var level = median(Array(seed.map(\.rawValue)))
        var lastEligibleOrdinal: Int?
        var velocity = 0.0
        let phi = 0.85
        let alphaBase = 1 - exp(-0.25)
        var residuals: [Double] = []
        var steps: [HoltStep] = []
        steps.reserveCapacity(end + 1)

        for i in 0...end {
            let manual = settings.manualOverrides[points[i].dayKey]
            let sigma = residuals.count < 4 ? metric.robustSigmaFloor
                : min(metric.robustSigmaCap, max(metric.robustSigmaFloor, 1.4826 * median(residuals)))
            // Excluded days retain the last level without advancing the forecast clock.
            if manual == .outlier {
                steps.append(HoltStep(prediction: level, level: level, sigma: sigma,
                                      gapScale: 1, weight: 0, manual: manual))
                continue
            }
            let dt = lastEligibleOrdinal.map { Double(max(1, ordinals[i] - $0)) } ?? 1
            let decay = pow(phi, dt)
            let prediction = level + velocity * phi * (1 - decay) / (1 - phi)
            let residual = points[i].rawValue - prediction
            let gapScale = dt > 10 ? min(2.5, sqrt(dt / 3)) : 1.0
            let delta = max(metric.huberDeltaFloor, 1.75 * sigma) * gapScale
            let psi = manual == .normal ? residual : min(delta, max(-delta, residual))
            let weight = abs(residual) > 1e-6 ? min(1, abs(psi / residual)) : 1
            if lastEligibleOrdinal != nil {
                let alpha = 1 - exp(-dt / tau)
                let beta = 0.04 * (alpha / alphaBase) / dt
                level = prediction + alpha * psi
                velocity = min(metric.maxDailyVelocity, max(-metric.maxDailyVelocity, decay * velocity + beta * psi))
                if manual == nil {
                    if residuals.count == 21 { residuals.removeFirst() }
                    residuals.append(abs(residual))
                }
            }
            lastEligibleOrdinal = ordinals[i]
            steps.append(HoltStep(prediction: prediction, level: level, sigma: sigma,
                                  gapScale: gapScale, weight: weight, manual: manual))
        }
        return steps
    }

    private static func weeklyRhythm(
        _ points: [MetricTrendPoint], steps: [HoltStep], weekdays: [Int], ordinals: [Int],
        metric: ChartMetric, calendar: Calendar
    ) -> PersonalWeeklyRhythm? {
        guard let span = ordinals.last, span >= 28 else { return nil }
        var samples = Array(repeating: [Double](), count: 7)
        for i in points.indices where steps[i].manual != .outlier {
            samples[weekdays[i] - 1].append(points[i].rawValue - steps[i].level)
        }
        guard samples.allSatisfy({ $0.count >= 3 }) else { return nil }
        let medians = samples.map(median)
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
        guard amplitude >= metric.rhythmMinAmplitude else { return nil }
        return PersonalWeeklyRhythm(days: days, peakDay: peak, troughDay: trough,
                                    amplitude: amplitude, weeksAnalyzed: (span + 1) / 7)
    }

    private static func classifiedPoints(
        _ points: [MetricTrendPoint], steps: [HoltStep], weekdays: [Int], ordinals: [Int],
        rhythm: PersonalWeeklyRhythm?, metric: ChartMetric
    ) -> [MetricTrendPoint] {
        var offsets = Array(repeating: 0.0, count: 8)
        for day in rhythm?.days ?? [] { offsets[day.weekday] = day.medianOffset }
        var eligibleCount = 0
        var previousLevel: Double?
        let infos = points.indices.map { i -> PointOutlierInfo in
            let step = steps[i]
            let residual = points[i].rawValue - step.prediction
            let offset = offsets[weekdays[i]]
            let adjusted: Double
            if residual > 0 && offset > 0 { adjusted = max(0, residual - offset) }
            else if residual < 0 && offset < 0 { adjusted = min(0, residual - offset) }
            else { adjusted = residual }
            let threshold = max(metric.outlierFlagFloor, 2.35 * step.sigma) * step.gapScale
            func info(_ kind: OutlierKind, _ confirmation: OutlierConfirmation) -> PointOutlierInfo {
                PointOutlierInfo(kind: kind, confirmation: confirmation, residual: residual, dampingWeight: step.weight)
            }
            defer {
                if step.manual != .outlier {
                    eligibleCount += 1
                    previousLevel = step.level
                }
            }
            switch step.manual {
            case .outlier: return info(residual >= 0 ? .spike : .dip, .manualOutlier)
            case .normal: return info(.normal, .manualNormal)
            case nil: break
            }
            guard eligibleCount >= 3, let before = previousLevel, abs(adjusted) > threshold else {
                return info(.normal, .none)
            }

            // Orient both tails the same way, so a return or sustained change has identical criteria.
            let sign = adjusted > 0 ? 1.0 : -1.0
            let kind: OutlierKind = sign > 0 ? .spike : .dip
            let future = ((i + 1)..<min(i + 6, points.count))
                .prefix { ordinals[$0] - ordinals[i] <= 5 }
                .filter { steps[$0].manual != .outlier }
                .prefix(3)
                .map { sign * (points[$0].rawValue - before) }
            let returnTolerance = max(metric.huberDeltaFloor * 0.9, 1.4 * step.sigma)
            let sustainTolerance = max(metric.huberDeltaFloor * 1.15, 1.6 * step.sigma)
            if future.contains(where: { $0 <= returnTolerance }) { return info(kind, .confirmedTransient) }
            if future.count == 3 && future.allSatisfy({ $0 >= sustainTolerance }) {
                return info(.sustainedShift, .confirmedSustained)
            }
            return info(kind, .pending)
        }
        return renderedPoints(points, steps: steps, classifications: infos, from: 0)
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

    // MARK: - Weekly Averages (Locale Calendar Weeks, Single-Pass O(N))

    private static func computeWeeklyAverages(
        dailyPoints: [MetricTrendPoint],
        dayOrdinals: [Int],
        calendar: Calendar
    ) -> [WeeklyMetricAverage] {
        guard let first = dailyPoints.first,
              let firstInterval = calendar.dateInterval(of: .weekOfYear, for: first.date) else {
            return []
        }

        let anchorWeekStart = calendar.startOfDay(for: firstInterval.start)
        let startOffsetInWeek = dayOrdinal(of: first.date, relativeTo: anchorWeekStart)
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
        let startIdx = max(0, buckets.count - maxWeeklyAveragesCount)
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
            let center = effective.count >= 3 ? median(effective) : effective.reduce(0, +) / Double(effective.count)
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

    // MARK: - Dieting Momentum (21–28d Smoothed Trend OLS or Theil-Sen Rate + Acceleration / Plateau)

    private static func computeMomentum(
        dailyPoints: [MetricTrendPoint],
        dayOrdinals: [Int],
        metric: ChartMetric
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
            var slopes: [Double] = []
            slopes.reserveCapacity(count * (count - 1) / 2)
            for i in startIdx..<endIdx {
                for j in (i + 1)...endIdx {
                    let elapsed = Double(dayOrdinals[j] - dayOrdinals[i])
                    slopes.append((points[j].rollingAverage - points[i].rollingAverage) / elapsed)
                }
            }
            return median(slopes)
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
        metric: ChartMetric,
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
        metric: ChartMetric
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
        metric: ChartMetric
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
        metric: ChartMetric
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
