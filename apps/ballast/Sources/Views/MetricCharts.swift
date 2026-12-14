// MetricCharts — Precision Marine Instrument charts, gauges, and visual breakdown primitives for all Ballast submenus.
// INVARIANT: 100% real HealthKit/iCloud data; adaptive WCAG AA Light/Dark contrast; zero polling timers or placeholder series.
// WHY: Replaces text-heavy metric sheets with Bevel/WHOOP-grade interactive charts, normal bands, and visual breakdowns.

import SwiftUI
import Charts
import BulkheadUI
import BulkheadHealth

// MARK: - Shared Formatting & Chart Axis Helpers

func formatMetricUnit(_ number: String, unit: String) -> String {
    let trimmed = unit.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty else { return number }
    if trimmed == "%" || trimmed == "h" || trimmed == "°" || trimmed == "°C" || trimmed == "°F" || trimmed == "×" {
        return "\(number)\(trimmed)"
    }
    return "\(number) \(trimmed)"
}

func balancedDateAxisTicks(dates: [Date], maxCount: Int = 4) -> [Date] {
    let sorted = dates.sorted()
    guard let first = sorted.first, let last = sorted.last else { return [] }
    guard sorted.count > 1, last > first else { return [first] }
    let count = max(2, min(maxCount, sorted.count))
    let span = last.timeIntervalSince(first)
    return (0..<count).map { idx in
        first.addingTimeInterval(span * Double(idx) / Double(count - 1))
    }
}

func paddedDateDomain(for dates: [Date], fraction: Double = 0.05) -> ClosedRange<Date> {
    let sorted = dates.sorted()
    let first = sorted.first ?? Date()
    let last = sorted.last ?? first
    let span = max(86_400, last.timeIntervalSince(first))
    let pad = span * fraction
    return first.addingTimeInterval(-pad)...last.addingTimeInterval(pad)
}

// MARK: - Time-Series Point & Window

struct MetricSeriesPoint: Identifiable, Equatable, Sendable {
    let id: String
    let day: String
    let date: Date
    let value: Double
    let isFlagged: Bool

    init(id: String? = nil, day: String, date: Date, value: Double, isFlagged: Bool = false) {
        self.id = id ?? day
        self.day = day
        self.date = date
        self.value = value
        self.isFlagged = isFlagged
    }
}

// MARK: - Interactive Scrubbable Baseline Range Chart (Bevel / WHOOP Signature)

struct BaselineRangeChart: View {
    let title: String
    let icon: String
    let unit: String
    let points: [MetricSeriesPoint]
    let tint: Color
    var baselineMedian: Double? = nil
    var normalBand: ClosedRange<Double>? = nil
    var yDomainOverride: ClosedRange<Double>? = nil
    var precision: Int = 1
    var higherIsBetter: Bool? = nil
    var statusText: String? = nil
    var statusColor: Color? = nil
    var terminalTint: Color? = nil
    var fallbackValue: Double? = nil
    var showWindowProgressionBadge: Bool = false
    var allowWindowToggle: Bool = true
    var windowOptions: [Int] = [7, 14, 30]
    var defaultWindowDays: Int = 30
    var useExactTimestamps: Bool = false
    var chartHeight: CGFloat = 176

    @Environment(\.colorScheme) private var scheme
    @State private var windowDays: Int
    @State private var selectedDate: Date?

    init(
        title: String,
        icon: String,
        unit: String,
        points: [MetricSeriesPoint],
        tint: Color,
        baselineMedian: Double? = nil,
        normalBand: ClosedRange<Double>? = nil,
        yDomainOverride: ClosedRange<Double>? = nil,
        precision: Int = 1,
        higherIsBetter: Bool? = nil,
        statusText: String? = nil,
        statusColor: Color? = nil,
        terminalTint: Color? = nil,
        fallbackValue: Double? = nil,
        showWindowProgressionBadge: Bool = false,
        allowWindowToggle: Bool = true,
        windowOptions: [Int] = [7, 14, 30],
        defaultWindowDays: Int = 30,
        useExactTimestamps: Bool = false,
        chartHeight: CGFloat = 176
    ) {
        self.title = title
        self.icon = icon
        self.unit = unit
        self.points = points
        self.tint = tint
        self.baselineMedian = baselineMedian
        self.normalBand = normalBand
        self.yDomainOverride = yDomainOverride
        self.precision = precision
        self.higherIsBetter = higherIsBetter
        self.statusText = statusText
        self.statusColor = statusColor
        self.terminalTint = terminalTint
        self.fallbackValue = fallbackValue
        self.showWindowProgressionBadge = showWindowProgressionBadge
        self.allowWindowToggle = allowWindowToggle
        self.windowOptions = windowOptions
        self.defaultWindowDays = defaultWindowDays
        self.useExactTimestamps = useExactTimestamps
        self.chartHeight = chartHeight
        _windowDays = State(initialValue: defaultWindowDays)
    }

    private var finitePoints: [MetricSeriesPoint] {
        points.filter { $0.value.isFinite }
    }

    private var safeNormalBand: ClosedRange<Double>? {
        guard let b = normalBand, b.lowerBound.isFinite, b.upperBound.isFinite, b.upperBound > b.lowerBound else {
            return nil
        }
        return b
    }

    private var safeBaselineMedian: Double? {
        guard let m = baselineMedian, m.isFinite else { return nil }
        return m
    }

    private var visiblePoints: [MetricSeriesPoint] {
        let valid = finitePoints
        guard !valid.isEmpty else { return [] }
        let sorted = valid.sorted { $0.date < $1.date }
        guard allowWindowToggle else { return sorted }
        if windowDays >= 3650 { return sorted }
        guard let anchor = sorted.last?.date,
              let cutoff = Calendar.current.date(byAdding: .day, value: -(windowDays - 1), to: anchor) else {
            return Array(sorted.suffix(windowDays))
        }
        let filtered = sorted.filter { $0.date >= cutoff }
        return filtered.isEmpty ? Array(sorted.suffix(windowDays)) : filtered
    }

    private var scrubbedPoint: MetricSeriesPoint? {
        guard let selectedDate, !visiblePoints.isEmpty else { return nil }
        return visiblePoints.min { abs($0.date.timeIntervalSince(selectedDate)) < abs($1.date.timeIntervalSince(selectedDate)) }
    }

    private var activePoint: MetricSeriesPoint? {
        scrubbedPoint ?? visiblePoints.last
    }

    private var computedBaseline: Double? {
        if let safeBaselineMedian { return safeBaselineMedian }
        let vals = visiblePoints.map(\.value).sorted()
        guard !vals.isEmpty else { return nil }
        return vals[vals.count / 2]
    }

    private var yDomain: ClosedRange<Double> {
        if let override = yDomainOverride,
           override.lowerBound.isFinite,
           override.upperBound.isFinite,
           override.upperBound > override.lowerBound {
            return override
        }
        var vals = visiblePoints.map(\.value)
        if let band = safeNormalBand {
            vals.append(band.lowerBound)
            vals.append(band.upperBound)
        }
        if let med = computedBaseline { vals.append(med) }
        guard let lo = vals.min(), let hi = vals.max(), lo.isFinite, hi.isFinite else { return 0...100 }
        let span = max(hi - lo, max(abs(lo) * 0.08, 1.0))
        let pad = span * 0.24
        return (lo - pad)...(hi + pad)
    }

    var body: some View {
        let displayed = visiblePoints
        let active = activePoint
        let values = displayed.map(\.value)
        let minVal = values.min()
        let maxVal = values.max()
        let avgVal = values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)

        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: icon)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(tint)
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }

                    let tightUnit = unit == "%" || unit == "h" || unit == "°" || unit == "°C" || unit == "°F" || unit == "×"
                    HStack(alignment: .lastTextBaseline, spacing: tightUnit ? 1 : 5) {
                        let heroValue: Double? = active?.value ?? (fallbackValue?.isFinite == true ? fallbackValue : nil)
                        Text(heroValue.map { formatNumber($0) } ?? "—")
                            .font(.system(.title, design: .rounded, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                            .contentTransition(.numericText(value: heroValue ?? 0))

                        if !unit.isEmpty {
                            Text(unit)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }

                        if let badge = activeBadge(active: active) {
                            Text(badge.text)
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .foregroundStyle(badge.color)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(badge.color.opacity(0.14), in: Capsule())
                                .padding(.leading, tightUnit ? 4 : 0)
                        }
                    }

                    if let scrubbed = scrubbedPoint {
                        Text(scrubbed.date.formatted(date: .abbreviated, time: .omitted))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(tint)
                    } else if let med = computedBaseline {
                        Text("Baseline \(formatMetricUnit(formatNumber(med), unit: unit))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 4)

                let showPills = allowWindowToggle && (windowOptions.contains(where: { $0 >= 90 }) ? finitePoints.count >= 4 : finitePoints.count > (windowOptions.first ?? 7))
                if showPills {
                    windowPills
                }
            }

            if displayed.count >= 2 {
                chartView(displayed)
                    .frame(height: chartHeight)
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "chart.xyaxis.line")
                        .foregroundStyle(.secondary)
                    Text("More days needed for a trend curve")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 72)
                .background(BallastTheme.well(for: scheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            if let minVal, let avgVal, let maxVal, displayed.count >= 2 {
                HStack(spacing: 0) {
                    statFoot(label: "LOW", value: formatNumber(minVal))
                    Divider().frame(height: 22)
                    statFoot(label: "AVG", value: formatNumber(avgVal))
                    Divider().frame(height: 22)
                    statFoot(label: "HIGH", value: formatNumber(maxVal))
                }
                .padding(.vertical, 7)
                .background(BallastTheme.well(for: scheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .ballastCard(cornerRadius: 20, padding: 16)
    }

    private var windowPills: some View {
        HStack(spacing: 3) {
            ForEach(windowOptions, id: \.self) { days in
                let active = windowDays == days
                Button(windowPillLabel(days)) {
                    withAnimation(.snappy(duration: 0.2)) {
                        windowDays = days
                        selectedDate = nil
                    }
                }
                .font(.caption2.weight(.bold).monospacedDigit())
                .foregroundStyle(active ? .white : .secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(active ? tint : Color.clear, in: Capsule())
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(BallastTheme.well(for: scheme), in: Capsule())
    }

    private func windowPillLabel(_ days: Int) -> String {
        if days >= 3650 { return "ALL" }
        if days == 90 { return "3M" }
        if days == 30 && windowOptions.contains(90) { return "1M" }
        return "\(days)D"
    }

    @ViewBuilder
    private func chartView(_ displayed: [MetricSeriesPoint]) -> some View {
        let dark = scheme == .dark
        let domain = yDomain
        let coral = BallastTheme.coral(for: scheme)
        let dotTint = terminalTint ?? tint
        let dates = displayed.map(\.date)
        let xTicks = balancedDateAxisTicks(dates: dates, maxCount: 4)
        let xDomain = paddedDateDomain(for: dates, fraction: 0.05)

        Chart {
            if let band = safeNormalBand {
                let lo = max(domain.lowerBound, band.lowerBound)
                let hi = min(domain.upperBound, band.upperBound)
                if hi > lo {
                    RectangleMark(
                        yStart: .value("BandLow", lo),
                        yEnd: .value("BandHigh", hi)
                    )
                    .foregroundStyle(tint.opacity(dark ? 0.13 : 0.10))
                }
            }

            if let med = computedBaseline, domain.contains(med) {
                RuleMark(y: .value("Baseline", med))
                    .foregroundStyle(Color.primary.opacity(dark ? 0.24 : 0.18))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }

            ForEach(displayed) { pt in
                if useExactTimestamps {
                    AreaMark(
                        x: .value("Date", pt.date),
                        yStart: .value("Floor", domain.lowerBound),
                        yEnd: .value("Value", pt.value)
                    )
                    .foregroundStyle(
                        LinearGradient(
                            colors: [tint.opacity(dark ? 0.28 : 0.18), tint.opacity(0.01)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .interpolationMethod(.monotone)

                    LineMark(
                        x: .value("Date", pt.date),
                        y: .value("Value", pt.value)
                    )
                    .foregroundStyle(tint)
                    .lineStyle(StrokeStyle(lineWidth: 2.3, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.monotone)

                    if pt.isFlagged {
                        PointMark(
                            x: .value("Date", pt.date),
                            y: .value("Value", pt.value)
                        )
                        .foregroundStyle(coral)
                        .symbolSize(42)
                    }
                } else {
                    AreaMark(
                        x: .value("Date", pt.date, unit: .day),
                        yStart: .value("Floor", domain.lowerBound),
                        yEnd: .value("Value", pt.value)
                    )
                    .foregroundStyle(
                        LinearGradient(
                            colors: [tint.opacity(dark ? 0.28 : 0.18), tint.opacity(0.01)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .interpolationMethod(.monotone)

                    LineMark(
                        x: .value("Date", pt.date, unit: .day),
                        y: .value("Value", pt.value)
                    )
                    .foregroundStyle(tint)
                    .lineStyle(StrokeStyle(lineWidth: 2.3, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.monotone)

                    if pt.isFlagged {
                        PointMark(
                            x: .value("Date", pt.date, unit: .day),
                            y: .value("Value", pt.value)
                        )
                        .foregroundStyle(coral)
                        .symbolSize(42)
                    }
                }
            }

            if let last = displayed.last, scrubbedPoint == nil {
                if useExactTimestamps {
                    PointMark(x: .value("Date", last.date), y: .value("Value", last.value))
                        .foregroundStyle(dotTint.opacity(0.30))
                        .symbolSize(140)
                    PointMark(x: .value("Date", last.date), y: .value("Value", last.value))
                        .foregroundStyle(dotTint)
                        .symbolSize(46)
                } else {
                    PointMark(x: .value("Date", last.date, unit: .day), y: .value("Value", last.value))
                        .foregroundStyle(dotTint.opacity(0.30))
                        .symbolSize(140)
                    PointMark(x: .value("Date", last.date, unit: .day), y: .value("Value", last.value))
                        .foregroundStyle(dotTint)
                        .symbolSize(46)
                }
            }

            if let scrubbed = scrubbedPoint {
                if useExactTimestamps {
                    RuleMark(x: .value("Selected", scrubbed.date))
                        .foregroundStyle(tint.opacity(0.5))
                        .lineStyle(StrokeStyle(lineWidth: 1.4, dash: [3, 3]))
                    PointMark(x: .value("Selected", scrubbed.date), y: .value("Value", scrubbed.value))
                        .foregroundStyle(tint.opacity(0.32))
                        .symbolSize(180)
                    PointMark(x: .value("Selected", scrubbed.date), y: .value("Value", scrubbed.value))
                        .foregroundStyle(tint)
                        .symbolSize(58)
                } else {
                    RuleMark(x: .value("Selected", scrubbed.date, unit: .day))
                        .foregroundStyle(tint.opacity(0.5))
                        .lineStyle(StrokeStyle(lineWidth: 1.4, dash: [3, 3]))
                    PointMark(x: .value("Selected", scrubbed.date, unit: .day), y: .value("Value", scrubbed.value))
                        .foregroundStyle(tint.opacity(0.32))
                        .symbolSize(180)
                    PointMark(x: .value("Selected", scrubbed.date, unit: .day), y: .value("Value", scrubbed.value))
                        .foregroundStyle(tint)
                        .symbolSize(58)
                }
            }
        }
        .chartPlotStyle { $0.clipped() }
        .chartYScale(domain: domain)
        .chartXScale(domain: xDomain)
        .chartXSelection(value: $selectedDate)
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6))
                    .foregroundStyle(Color.primary.opacity(dark ? 0.08 : 0.07))
                AxisValueLabel()
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .chartXAxis {
            AxisMarks(values: xTicks) { value in
                if let date = value.as(Date.self) {
                    let isFirst = value.index == 0
                    let isLast = value.index == value.count - 1
                    AxisValueLabel(anchor: isFirst ? .topLeading : (isLast ? .topTrailing : .top)) {
                        Text(date, format: .dateTime.month(.abbreviated).day())
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                }
            }
        }
    }

    private func activeBadge(active: MetricSeriesPoint?) -> (text: String, color: Color)? {
        if scrubbedPoint == nil {
            if showWindowProgressionBadge,
               let first = visiblePoints.first?.value,
               let last = visiblePoints.last?.value,
               visiblePoints.count >= 2,
               first > 0.01 {
                let diff = last - first
                let pct = (diff / first) * 100.0
                let sign = diff >= 0 ? "+" : "−"
                let core = formatMetricUnit(formatNumber(abs(diff)), unit: unit)
                let good = (higherIsBetter ?? true) ? diff >= 0 : diff <= 0
                let col = good ? BallastTheme.seafoam(for: scheme) : BallastTheme.brass(for: scheme)
                return ("\(sign)\(core) (\(String(format: "%+.1f%%", pct)))", col)
            }
            if let statusText, let statusColor { return (statusText, statusColor) }
        }
        guard let active, let med = computedBaseline else { return nil }
        let delta = active.value - med
        let threshold = max(0.05, abs(med) * 0.02)
        if abs(delta) < threshold {
            return ("On baseline", BallastTheme.seafoam(for: scheme))
        }
        let sign = delta > 0 ? "+" : "−"
        let formatted = "\(sign)\(formatNumber(abs(delta)))"
        if let higherIsBetter {
            let good = higherIsBetter ? delta > 0 : delta < 0
            return (formatted, good ? BallastTheme.seafoam(for: scheme) : BallastTheme.brass(for: scheme))
        }
        return (formatted, tint)
    }

    private func statFoot(label: String, value: String) -> some View {
        VStack(spacing: 2) {
            Text(label)
                .font(.caption2.weight(.bold))
                .tracking(0.6)
                .foregroundStyle(.secondary)
            Text(formatMetricUnit(value, unit: unit))
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.78)
        }
        .frame(maxWidth: .infinity)
    }

    private func formatNumber(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        if precision == 0 {
            if let rounded = Int(exactly: value.rounded()) {
                return "\(rounded)"
            }
            return String(format: "%.0f", value)
        }
        return String(format: "%.\(precision)f", value)
    }
}

// MARK: - Precision Radial Tick Dial (Sleep, Strain, Energy, Stress, Regularity)

struct SegmentedTickDial: View {
    let title: String
    let valueText: String
    let subtitle: String
    let progress: Double
    let tint: Color
    var targetRange: ClosedRange<Double>? = nil
    var diameter: CGFloat = 176
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let clamped = progress.isFinite ? max(0, min(1, progress)) : 0
        let seafoam = BallastTheme.seafoam(for: scheme)
        let dark = scheme == .dark
        VStack(spacing: -8) {
            ZStack {
                Canvas { context, size in
                    let center = CGPoint(x: size.width / 2, y: size.height / 2)
                    let outerRadius = min(size.width, size.height) / 2 - 9
                    let trackRadius = outerRadius - 13
                    let startDeg = 142.0
                    let spanDeg = 256.0
                    let totalTicks = 44

                    func angle(_ frac: Double) -> Angle {
                        .degrees(startDeg + max(0, min(1, frac)) * spanDeg)
                    }

                    // Outer machined instrument bezel ticks
                    for i in 0...totalTicks {
                        let f = Double(i) / Double(totalTicks)
                        let rad = angle(f).radians
                        let isMajor = i.isMultiple(of: 11)
                        let tickInner = outerRadius - (isMajor ? 6.5 : 4.0)
                        var tick = Path()
                        tick.move(to: CGPoint(x: center.x + tickInner * cos(rad), y: center.y + tickInner * sin(rad)))
                        tick.addLine(to: CGPoint(x: center.x + outerRadius * cos(rad), y: center.y + outerRadius * sin(rad)))
                        context.stroke(
                            tick,
                            with: .color(Color.primary.opacity(isMajor ? (dark ? 0.36 : 0.32) : (dark ? 0.14 : 0.12))),
                            style: StrokeStyle(lineWidth: isMajor ? 1.6 : 1.1, lineCap: .round)
                        )
                    }

                    // Optional optimal target range highlight on outer rim
                    if let target = targetRange {
                        var targetArc = Path()
                        targetArc.addArc(
                            center: center,
                            radius: outerRadius + 4.5,
                            startAngle: angle(target.lowerBound),
                            endAngle: angle(target.upperBound),
                            clockwise: false
                        )
                        context.stroke(
                            targetArc,
                            with: .color(seafoam.opacity(0.85)),
                            style: StrokeStyle(lineWidth: 2.8, lineCap: .round)
                        )
                    }

                    // Recessed progress track & luminous gradient fill (matches RecoveryHorizon craft)
                    let strokeWidth: CGFloat = diameter >= 160 ? 9 : 7
                    var fullTrack = Path()
                    fullTrack.addArc(center: center, radius: trackRadius, startAngle: angle(0), endAngle: angle(1), clockwise: false)
                    context.stroke(
                        fullTrack,
                        with: .color(Color.primary.opacity(dark ? 0.12 : 0.09)),
                        style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round)
                    )

                    if clamped > 0.005 {
                        var fillTrack = Path()
                        fillTrack.addArc(center: center, radius: trackRadius, startAngle: angle(0), endAngle: angle(clamped), clockwise: false)
                        let startPt = CGPoint(x: center.x + trackRadius * cos(angle(0).radians), y: center.y + trackRadius * sin(angle(0).radians))
                        let endPt = CGPoint(x: center.x + trackRadius * cos(angle(clamped).radians), y: center.y + trackRadius * sin(angle(clamped).radians))
                        context.stroke(
                            fillTrack,
                            with: .linearGradient(Gradient(colors: [tint.opacity(0.65), tint]), startPoint: startPt, endPoint: endPt),
                            style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round)
                        )
                        // Clean white/obsidian-cored jewel on the track itself (zero tick collision)
                        context.fill(Path(ellipseIn: CGRect(x: endPt.x - 6, y: endPt.y - 6, width: 12, height: 12)), with: .color(tint.opacity(0.32)))
                        context.fill(Path(ellipseIn: CGRect(x: endPt.x - 3.4, y: endPt.y - 3.4, width: 6.8, height: 6.8)), with: .color(dark ? Color.black.opacity(0.85) : Color.white))
                    }
                }
                .frame(width: diameter, height: diameter)

                VStack(spacing: 2) {
                    Text(title.uppercased())
                        .font(.system(size: diameter >= 160 ? 10 : 9, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Text(valueText)
                        .font(.system(size: diameter * 0.21, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                }
                .frame(maxWidth: diameter * 0.56)
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .offset(y: -2)
            }
            .frame(height: diameter * 0.86, alignment: .top)

            Text(subtitle)
                .font(.caption.weight(.bold))
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(tint.opacity(0.14), in: Capsule())
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue("\(valueText), \(subtitle)")
    }
}

// MARK: - Horizontal Target / Normal-Zone Gauge Bar

struct TargetZoneGaugeBar: View {
    let valueFraction: Double
    let zoneRange: ClosedRange<Double>
    let tint: Color
    var leftLabel: String = ""
    var centerLabel: String = ""
    var rightLabel: String = ""
    var height: CGFloat = 10
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let clampedVal = max(0.02, min(0.98, valueFraction))
        let zLo = max(0, min(1, zoneRange.lowerBound))
        let zHi = max(zLo, min(1, zoneRange.upperBound))

        VStack(spacing: 6) {
            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height
                let x = w * clampedVal

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(scheme == .dark ? 0.12 : 0.09))
                        .frame(height: height)

                    Capsule()
                        .fill(BallastTheme.seafoam(for: scheme).opacity(scheme == .dark ? 0.34 : 0.26))
                        .frame(width: max(8, w * (zHi - zLo)), height: height)
                        .offset(x: w * zLo)

                    Circle()
                        .fill(tint.opacity(0.32))
                        .frame(width: height + 10, height: height + 10)
                        .position(x: x, y: h / 2)

                    Circle()
                        .fill(tint)
                        .frame(width: height + 3, height: height + 3)
                        .overlay(Circle().strokeBorder(BallastTheme.card(for: scheme), lineWidth: 2))
                        .position(x: x, y: h / 2)
                }
            }
            .frame(height: height + 12)

            if !leftLabel.isEmpty || !centerLabel.isEmpty || !rightLabel.isEmpty {
                HStack {
                    Text(leftLabel)
                    Spacer()
                    if !centerLabel.isEmpty {
                        Text(centerLabel)
                            .foregroundStyle(BallastTheme.seafoam(for: scheme))
                    }
                    Spacer()
                    Text(rightLabel)
                }
                .font(.caption2.weight(.semibold).monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Recovery Diverging Impact Chart

struct DivergingImpactBarChart: View {
    let drivers: [ScoreDriver]
    let metricTitle: (String) -> String
    let metricIcon: (String) -> String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let maxAbs = max(6.0, drivers.map { abs($0.impactPoints) }.max() ?? 10.0)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Recovery Drivers")
                    .font(.headline.weight(.bold))
                Spacer()
                Text("Impact (pts)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            ForEach(drivers) { driver in
                let positive = driver.impactPoints >= 0
                let tint = driver.impactPoints == 0
                    ? Color.secondary
                    : (positive ? BallastTheme.seafoam(for: scheme) : BallastTheme.coral(for: scheme))
                let magnitude = min(1.0, abs(driver.impactPoints) / maxAbs)

                VStack(spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: metricIcon(driver.metric))
                            .font(.caption.weight(.bold))
                            .foregroundStyle(tint)
                            .frame(width: 24, height: 24)
                            .background(tint.opacity(0.14), in: Circle())

                        Text(metricTitle(driver.metric))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        if let base = driver.baseline {
                            Text("\(driver.value.formatted(.number.precision(.fractionLength(0...1)))) vs \(base.formatted(.number.precision(.fractionLength(0...1)))) \(driver.unit)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } else {
                            Text("\(driver.value.formatted(.number.precision(.fractionLength(0...1)))) \(driver.unit)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }

                        Text(String(format: "%+.1f", driver.impactPoints))
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(tint)
                            .frame(minWidth: 42, alignment: .trailing)
                    }

                    // Diverging horizontal bar from center zero axis
                    GeometryReader { geo in
                        let mid = geo.size.width / 2
                        let barW = max(driver.impactPoints == 0 ? 2 : 5, mid * 0.92 * magnitude)
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.primary.opacity(scheme == .dark ? 0.08 : 0.06))
                                .frame(height: 7)

                            Rectangle()
                                .fill(Color.primary.opacity(0.22))
                                .frame(width: 1.5, height: 11)
                                .offset(x: mid - 0.75)

                            Capsule()
                                .fill(tint)
                                .frame(width: barW, height: 7)
                                .offset(x: positive ? mid : mid - barW)
                        }
                    }
                    .frame(height: 11)
                }
            }
        }
        .ballastCard(cornerRadius: 20, padding: 16)
    }
}

// MARK: - Sleep Stages Proportional Bar & Legend

struct SleepStagesCard: View {
    let sleep: SleepAssessment
    @Environment(\.colorScheme) private var scheme

    private struct Stage: Identifiable {
        let id: String
        let name: String
        let hours: Double
        let color: Color
    }

    private var stages: [Stage] {
        let deep = sleep.deepHours ?? 0
        let rem = sleep.remHours ?? 0
        let core = sleep.coreHours ?? 0
        let awake = sleep.awakeHours ?? 0
        var items: [Stage] = []
        if deep > 0 { items.append(Stage(id: "deep", name: "Deep", hours: deep, color: Color.indigo)) }
        if rem > 0 { items.append(Stage(id: "rem", name: "REM", hours: rem, color: BallastTheme.seafoam(for: scheme))) }
        if core > 0 { items.append(Stage(id: "core", name: "Core", hours: core, color: BallastTheme.steelBlue(for: scheme))) }
        if awake > 0 { items.append(Stage(id: "awake", name: "Awake", hours: awake, color: BallastTheme.coral(for: scheme).opacity(0.85))) }
        return items
    }

    var body: some View {
        let items = stages
        let hasRestorative = (sleep.restorativePercent ?? 0) > 0
        if !items.isEmpty || hasRestorative {
            let totalTracked = max(0.01, items.reduce(0) { $0 + $1.hours })

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Sleep Stages")
                        .font(.headline.weight(.bold))
                    Spacer()
                    if let bed = sleep.bedtime, let wake = sleep.wakeTime {
                        HStack(spacing: 4) {
                            Image(systemName: "moon.stars.fill")
                                .font(.caption2)
                                .foregroundStyle(BallastTheme.steelBlue(for: scheme))
                            Text("\(bed.formatted(date: .omitted, time: .shortened)) → \(wake.formatted(date: .omitted, time: .shortened))")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if !items.isEmpty {
                    GeometryReader { geo in
                        let gap: CGFloat = 3
                        let totalGap = CGFloat(max(0, items.count - 1)) * gap
                        let availW = max(1, geo.size.width - totalGap)
                        let rawWeights = items.map { max(0.03, $0.hours / totalTracked) }
                        let weightSum = max(0.01, rawWeights.reduce(0, +))
                        HStack(spacing: gap) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { idx, stage in
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(stage.color)
                                    .frame(width: max(2, availW * (rawWeights[idx] / weightSum)))
                            }
                        }
                        .frame(width: geo.size.width, alignment: .leading)
                        .clipped()
                    }
                    .frame(height: 16)

                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                        ForEach(items) { stage in
                            let pct = Int(((stage.hours / totalTracked) * 100).rounded())
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(stage.color)
                                    .frame(width: 9, height: 9)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(stage.name)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                    HStack(spacing: 4) {
                                        Text(formatHours(stage.hours))
                                            .font(.subheadline.weight(.bold).monospacedDigit())
                                        Text("\(pct)%")
                                            .font(.caption2.weight(.semibold).monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(10)
                            .background(BallastTheme.well(for: scheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                } else if let restPct = sleep.restorativePercent, restPct > 0 {
                    TargetZoneGaugeBar(
                        valueFraction: min(1.0, restPct / 60.0),
                        zoneRange: (30.0 / 60.0)...(50.0 / 60.0),
                        tint: BallastTheme.seafoam(for: scheme),
                        leftLabel: "0%",
                        centerLabel: "Restorative \(Int(restPct.rounded()))%",
                        rightLabel: "60%"
                    )
                }
            }
            .ballastCard(cornerRadius: 20, padding: 16)
        }
    }

    private func formatHours(_ hours: Double) -> String {
        let mins = Int((hours * 60).rounded())
        let h = mins / 60
        let m = mins % 60
        return h > 0 ? "\(h)h \(m)m" : "\(m)m"
    }
}

// MARK: - 14-Day Sleep Schedule / Bedtime Window Chart

struct SleepScheduleChart: View {
    struct NightWindow: Identifiable {
        let id: String
        let date: Date
        let startHour: Double  // signed hours from midnight (e.g. -1.0 = 23:00)
        let endHour: Double    // positive hours from midnight (e.g. 7.0 = 07:00)
    }

    let points: [DailyTrendPoint]
    @Environment(\.colorScheme) private var scheme

    private var windows: [NightWindow] {
        points.suffix(14).compactMap { pt in
            guard let date = BulkheadHealthCodec.date(fromDayString: pt.day),
                  let bedMin = pt.bedtimeMinutesFromMidnight,
                  let wakeMin = pt.wakeMinutesFromMidnight,
                  bedMin.isFinite, wakeMin.isFinite else { return nil }
            let startH = bedMin / 60.0
            var endH = wakeMin / 60.0
            if endH <= startH { endH += 24.0 }
            guard endH > startH, (endH - startH) <= 16 else { return nil }
            return NightWindow(id: pt.day, date: date, startHour: startH, endHour: endH)
        }
    }

    var body: some View {
        let nights = windows
        if nights.count >= 3 {
            let medBed = nights.map(\.startHour).sorted()[nights.count / 2]
            let medWake = nights.map(\.endHour).sorted()[nights.count / 2]
            let blue = BallastTheme.steelBlue(for: scheme)
            let seafoam = BallastTheme.seafoam(for: scheme)

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Sleep Timing · \(nights.count)N")
                        .font(.headline.weight(.bold))
                    Spacer()
                    Text("\(clockLabel(medBed)) – \(clockLabel(medWake))")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(blue)
                }

                let xTicks = balancedDateAxisTicks(dates: nights.map(\.date), maxCount: 3)
                Chart {
                    RuleMark(y: .value("Median Bed", medBed))
                        .foregroundStyle(blue.opacity(0.45))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    RuleMark(y: .value("Median Wake", medWake))
                        .foregroundStyle(seafoam.opacity(0.45))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))

                    ForEach(nights) { night in
                        BarMark(
                            x: .value("Day", night.date, unit: .day),
                            yStart: .value("Bed", night.startHour),
                            yEnd: .value("Wake", night.endHour),
                            width: .ratio(0.56)
                        )
                        .foregroundStyle(
                            LinearGradient(
                                colors: [seafoam.opacity(0.88), blue],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .cornerRadius(4)
                    }
                }
                .chartPlotStyle { $0.clipped() }
                .chartYAxis {
                    AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6))
                            .foregroundStyle(Color.primary.opacity(0.08))
                        if let h = value.as(Double.self) {
                            AxisValueLabel {
                                Text(clockLabel(h))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: xTicks) { value in
                        if let date = value.as(Date.self) {
                            let isFirst = value.index == 0
                            let isLast = value.index == value.count - 1
                            AxisValueLabel(anchor: isFirst ? .topLeading : (isLast ? .topTrailing : .top)) {
                                Text(date, format: .dateTime.month(.abbreviated).day())
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .fixedSize()
                            }
                        }
                    }
                }
                .frame(height: 152)
            }
            .ballastCard(cornerRadius: 20, padding: 16)
        }
    }

    private func clockLabel(_ signedHours: Double) -> String {
        let wrapped = Int((signedHours * 60).rounded())
        let mod = ((wrapped % 1440) + 1440) % 1440
        return String(format: "%02d:%02d", mod / 60, mod % 60)
    }
}

// MARK: - Energy Bank Visual Waterfall Flow

struct EnergyWaterfallCard: View {
    let energy: EnergyBankAssessment
    let isEstimated: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let start = max(1, energy.morningStartLevel)
        let seafoam = BallastTheme.seafoam(for: scheme)
        let brass = BallastTheme.brass(for: scheme)
        let coral = BallastTheme.coral(for: scheme)
        let levelTint: Color = energy.currentLevel >= 65
            ? seafoam
            : (energy.currentLevel >= 35 ? brass : coral)

        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Energy Flow")
                    .font(.headline.weight(.bold))
                Spacer()
                Text(isEstimated ? "Estimated" : energy.stateLabel)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(levelTint)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(levelTint.opacity(0.14), in: Capsule())
            }

            // Proportional breakdown of morning start -> remaining + strain drain + stress drain
            GeometryReader { geo in
                let innerW = max(1, geo.size.width - 4)
                let rem = Double(max(0, energy.currentLevel))
                let strain = Double(max(0, energy.strainDrain))
                let stress = Double(max(0, energy.stressDrain))
                let denom = max(100.0, rem + strain + stress)
                let activeSegments: [(Double, Color)] = [
                    (rem, levelTint),
                    (strain, brass.opacity(0.82)),
                    (stress, coral.opacity(0.82))
                ].filter { $0.0 > 0 }
                let gap: CGFloat = 2
                let availW = max(1, innerW - CGFloat(max(0, activeSegments.count - 1)) * gap)
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(scheme == .dark ? 0.10 : 0.07))
                    HStack(spacing: gap) {
                        ForEach(Array(activeSegments.enumerated()), id: \.offset) { _, seg in
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(seg.1)
                                .frame(width: max(2, availW * (seg.0 / denom)))
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(2)
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .frame(height: 22)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                flowChip(title: isEstimated ? "Est. Start" : "Morning Start", value: "\(start)%", icon: "sunrise.fill", color: BallastTheme.steelBlue(for: scheme))
                flowChip(title: "Remaining", value: "\(energy.currentLevel)%", icon: "bolt.fill", color: levelTint)
                flowChip(title: "Strain Drain", value: "−\(energy.strainDrain)%", icon: "flame.fill", color: brass)
                flowChip(title: "Stress Drain", value: "−\(energy.stressDrain)%", icon: "waveform.path.ecg", color: coral)
            }
        }
        .ballastCard(cornerRadius: 20, padding: 16)
    }

    private func flowChip(title: String, value: String, icon: String, color: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.caption.weight(.bold))
                .foregroundStyle(color)
                .frame(width: 26, height: 26)
                .background(color.opacity(0.14), in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.caption2).foregroundStyle(.secondary)
                Text(value).font(.subheadline.weight(.bold).monospacedDigit())
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(BallastTheme.well(for: scheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - Dual Comparison Bar (Current vs Prior / Acute vs Chronic / Daytime vs Baseline)

struct DualComparisonBar: View {
    let primaryLabel: String
    let primaryValue: Double
    let primaryText: String
    let primaryColor: Color
    let secondaryLabel: String
    let secondaryValue: Double
    let secondaryText: String
    let secondaryColor: Color
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let peak = max(0.001, max(primaryValue, secondaryValue))
        VStack(spacing: 10) {
            barRow(label: primaryLabel, text: primaryText, fraction: primaryValue / peak, color: primaryColor)
            barRow(label: secondaryLabel, text: secondaryText, fraction: secondaryValue / peak, color: secondaryColor)
        }
    }

    private func barRow(label: String, text: String, fraction: Double, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(text)
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(.primary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(scheme == .dark ? 0.10 : 0.08))
                    if fraction > 0.001 {
                        Capsule()
                            .fill(color)
                            .frame(width: max(8, geo.size.width * min(1, max(0, fraction))))
                    }
                }
            }
            .frame(height: 8)
        }
    }
}

// MARK: - Collapsible Scientific Methodology Popover Button

struct MethodologyInfoButton: View {
    let title: String
    let notes: [String]
    @State private var showing = false

    var body: some View {
        Button("Methodology", systemImage: "info.circle") {
            showing = true
        }
        .labelStyle(.iconOnly)
        .popover(isPresented: $showing) {
            VStack(alignment: .leading, spacing: 10) {
                Text(title)
                    .font(.headline)
                ForEach(notes, id: \.self) { note in
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(18)
            .frame(minWidth: 260, maxWidth: 340)
            .presentationCompactAdaptation(.popover)
        }
    }
}
