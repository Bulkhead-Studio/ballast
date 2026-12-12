// TrendsSheet — Live Apple Health weight + 10-day EMA & daily intake trend chart on a Liquid Glass surface.
// INVARIANT: Reads WeightSample directly from HealthKitService; never duplicates a weight DB in SwiftData.
// WHY: Plots intake immediately even before HealthKit weigh-ins arrive, and layers live Health weight on top.

import BulkheadUI
import Charts
import SwiftData
import SwiftUI

#Preview {
    TrendsSheet()
        .modelContainer(previewContainer)
        .environment(previewHealthKitService)
}

struct TrendsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(HealthKitService.self) private var healthKit
    @Query(sort: \DailyLog.dateString) private var allLogs: [DailyLog]
    @Query private var goalsArray: [UserGoals]

    @State private var selectedRange: ProgressRange
    @State private var selectedDate: Date?
    @State private var visibleOverlays: Set<ProgressOverlayMetric>

    init(
        initialRange: ProgressRange = .month,
        initialOverlays: Set<ProgressOverlayMetric> = [.trend, .calories]
    ) {
        _selectedRange = State(initialValue: initialRange)
        _visibleOverlays = State(initialValue: initialOverlays)
    }

    private var allEntries: [WeightSample] { healthKit.weightSamples }
    private var goals: UserGoals? { goalsArray.first }
    private var useImperial: Bool { goals?.useImperialUnits ?? false }
    private var selectedInterval: DateInterval {
        ProgressChartCalculator.dateInterval(for: selectedRange)
    }
    private var chartDays: [ProgressChartDay] {
        ProgressChartCalculator.makeDays(
            weights: allEntries,
            logs: allLogs,
            range: selectedRange
        )
    }
    private var weightDays: [ProgressChartDay] {
        chartDays.filter { $0.weightKg != nil }
    }
    private var intakeDays: [ProgressChartDay] {
        chartDays.filter { ($0.calories ?? 0) > 0 }
    }
    private var selectedDay: ProgressChartDay? {
        ProgressChartCalculator.nearestDay(to: selectedDate, in: chartDays) ?? chartDays.last
    }
    private var weightDomain: ClosedRange<Double> {
        ProgressChartCalculator.weightDomain(
            days: chartDays,
            useImperial: useImperial
        )
    }
    private var visibleTargetWeight: Double? {
        guard let targetWeightKg = goals?.targetWeightKg else { return nil }
        let displayedTarget = displayWeight(targetWeightKg)
        return weightDomain.contains(displayedTarget) ? displayedTarget : nil
    }
    private var visibleNutritionMetrics: [ProgressOverlayMetric] {
        ProgressOverlayMetric.nutritionCases.filter { visibleOverlays.contains($0) }
    }
    private var latestWeightDay: ProgressChartDay? { weightDays.last }
    private var latestTrendDay: ProgressChartDay? { weightDays.last { $0.trendWeightKg != nil } }
    private var averageCalories: Double? {
        let calories = intakeDays.compactMap(\.calories)
        guard !calories.isEmpty else { return nil }
        return calories.reduce(0, +) / Double(calories.count)
    }
    private var averageProtein: Double? {
        let vals = intakeDays.compactMap(\.proteinPoints)
        guard !vals.isEmpty else { return nil }
        return vals.reduce(0, +) / Double(vals.count)
    }
    private var thirtyDayChange: Double? {
        let cutoff = Calendar.current.date(byAdding: .day, value: -30, to: .now) ?? .now
        let recentWeights = allEntries
            .filter { $0.date >= cutoff }
            .sorted { $0.date < $1.date }
        guard let first = recentWeights.first?.weightKg,
              let last = recentWeights.last?.weightKg else { return nil }
        return last - first
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Picker("Range", selection: $selectedRange) {
                        ForEach(ProgressRange.allCases) { range in
                            Text(range.rawValue).tag(range)
                        }
                    }
                    .pickerStyle(.segmented)

                    if !weightDays.isEmpty {
                        weightAndIntakeChartCard
                        compareSection
                    } else if !intakeDays.isEmpty {
                        intakeOnlyChartCard
                        healthConnectBanner
                    } else {
                        emptyState
                    }

                    overviewGrid
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
            }
            .refreshable {
                await healthKit.syncWeightHistory()
            }
            .background(
                (colorScheme == .dark
                    ? Color(red: 0.04, green: 0.05, blue: 0.08)
                    : Color(red: 0.95, green: 0.97, blue: 0.99))
                .ignoresSafeArea()
            )
            .navigationTitle("Trends")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                await healthKit.syncWeightHistory()
            }
            .onChange(of: selectedRange, initial: false) { _, _ in
                selectedDate = nil
            }
        }
    }

    // MARK: - Intake-Only Chart (shown before HealthKit weight arrives)

    private var intakeOnlyChartCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Daily Intake", systemImage: "flame.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(BulkheadPalette.gaugeEmerald)
                Spacer()
                if let avg = averageCalories {
                    Text("Avg \(Int(avg.rounded())) kcal")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            Chart {
                if let targetKcal = goals?.baseTargets.estimatedCalories {
                    RuleMark(y: .value("Target", targetKcal))
                        .foregroundStyle(BulkheadPalette.marineBrass.opacity(0.6))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                }
                ForEach(intakeDays) { day in
                    if let kcal = day.calories {
                        BarMark(
                            x: .value("Date", day.date, unit: .day),
                            y: .value("Calories", kcal)
                        )
                        .foregroundStyle(BulkheadPalette.gaugeEmerald.gradient)
                        .cornerRadius(6)
                    }
                }
            }
            .chartXScale(domain: selectedInterval.start...selectedInterval.end)
            .chartYAxis {
                AxisMarks(position: .leading) { value in
                    AxisGridLine().foregroundStyle(.quaternary.opacity(0.3))
                    AxisValueLabel {
                        if let v = value.as(Double.self) {
                            Text("\(Int(v))").foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .frame(height: 210)
        }
        .padding(18)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
    }

    private var healthConnectBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "heart.fill")
                .font(.title3)
                .foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 2) {
                Text("Weight Trend via Apple Health")
                    .font(.subheadline.weight(.semibold))
                Text("Reads Apple Health weigh-ins live.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Connect") {
                Task { await healthKit.requestWeightPermission() }
            }
            .buttonStyle(.glassProminent)
            .tint(BulkheadPalette.gaugeEmerald)
            .controlSize(.small)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 18))
    }

    // MARK: - Combined Weight + Intake Chart

    private var weightAndIntakeChartCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            Chart {
                if let visibleTargetWeight {
                    RuleMark(y: .value("Goal", visibleTargetWeight))
                        .foregroundStyle(.tertiary)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                }

                ForEach(weightDays) { day in
                    if let weight = day.weightKg {
                        LineMark(
                            x: .value("Date", day.date),
                            y: .value("Weight", displayWeight(weight))
                        )
                        .interpolationMethod(.monotone)
                        .foregroundStyle(by: .value("Series", "weight"))

                        PointMark(
                            x: .value("Date", day.date),
                            y: .value("Weight", displayWeight(weight))
                        )
                        .foregroundStyle(by: .value("Series", "weight"))
                        .opacity(selectedDay?.id == day.id ? 1 : 0)
                        .symbolSize(44)
                    }
                }

                if visibleOverlays.contains(.trend) {
                    ForEach(weightDays) { day in
                        if let trendWeightKg = day.trendWeightKg {
                            LineMark(
                                x: .value("Date", day.date),
                                y: .value("Trend", displayWeight(trendWeightKg))
                            )
                            .interpolationMethod(.monotone)
                            .foregroundStyle(by: .value("Series", ProgressOverlayMetric.trend.rawValue))
                            .lineStyle(by: .value("Series", ProgressOverlayMetric.trend.rawValue))
                        }
                    }
                }

                ForEach(visibleNutritionMetrics) { metric in
                    ForEach(chartDays) { day in
                        if let projectedValue = projectedOverlayValue(for: day, metric: metric) {
                            LineMark(
                                x: .value("Date", day.date),
                                y: .value(metric.title, projectedValue)
                            )
                            .interpolationMethod(.monotone)
                            .foregroundStyle(by: .value("Series", metric.rawValue))
                            .lineStyle(by: .value("Series", metric.rawValue))
                        }
                    }
                }

                if let selectedDay {
                    RuleMark(x: .value("Selected Day", selectedDay.date))
                        .foregroundStyle(.quaternary)
                        .lineStyle(StrokeStyle(lineWidth: 1))
                }
            }
            .chartLegend(.hidden)
            .chartXSelection(value: $selectedDate)
            .chartXScale(domain: selectedInterval.start...selectedInterval.end)
            .chartYScale(domain: weightDomain)
            .chartForegroundStyleScale(
                domain: chartSeriesDomain,
                mapping: chartSeriesColor(for:)
            )
            .chartLineStyleScale(
                domain: chartSeriesDomain,
                mapping: chartSeriesStroke(for:)
            )
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: selectedRange.axisCount)) { _ in
                    AxisGridLine().foregroundStyle(.quaternary.opacity(0.35))
                    AxisValueLabel(format: selectedRange.axisLabelStyle).foregroundStyle(.secondary)
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading) { value in
                    AxisGridLine().foregroundStyle(.quaternary.opacity(0.3))
                    AxisValueLabel {
                        if let measurement = value.as(Double.self) {
                            Text(measurement.formatted(.number.precision(.fractionLength(1))))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .chartYAxisLabel(position: .leading, alignment: .center) {
                Text(UnitConversion.weightUnit(useImperial))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(height: 260)

            if let selectedDay {
                ProgressSelectionCard(
                    day: selectedDay,
                    useImperial: useImperial,
                    visibleOverlays: visibleOverlays
                )
            }
        }
        .padding(18)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
    }

    private var compareSection: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ProgressOverlayChip(
                    title: "Weight",
                    systemImage: "scalemass.fill",
                    tint: PointCategory.protein.color,
                    isActive: true,
                    isInteractive: false
                )

                ForEach(ProgressOverlayMetric.allCases) { metric in
                    ProgressOverlayChip(
                        title: metric.shortTitle,
                        systemImage: metric.systemImage,
                        tint: metric.tint,
                        isActive: visibleOverlays.contains(metric),
                        isInteractive: true
                    ) {
                        toggle(metric)
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var overviewGrid: some View {
        LazyVGrid(columns: [.init(.flexible()), .init(.flexible())], spacing: 12) {
            ProgressMetricCard(
                title: "Weight",
                value: latestWeightDay.flatMap { formattedWeight($0.weightKg) } ?? "—",
                accent: PointCategory.protein.color
            )
            ProgressMetricCard(
                title: "10d EMA",
                value: latestTrendDay.flatMap { formattedWeight($0.trendWeightKg) } ?? "—",
                accent: BulkheadPalette.marineBrass
            )
            ProgressMetricCard(
                title: "Avg Intake",
                value: averageCalories.map { "\($0.formatted(.number.precision(.fractionLength(0)))) kcal" } ?? "—",
                accent: BulkheadPalette.gaugeEmerald
            )
            ProgressMetricCard(
                title: thirtyDayChange != nil ? "30-Day Δ" : "Avg Protein",
                value: thirtyDayChange != nil
                    ? formattedWeightChange(thirtyDayChange)
                    : (averageProtein.map { "\($0.pointString) P" } ?? "—"),
                accent: .secondary
            )
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            ContentUnavailableView(
                "No trend data yet",
                systemImage: "chart.line.uptrend.xyaxis",
                description: Text("Log points on Today or connect Apple Health to overlay live weight trends.")
            )
            .padding(.top, 24)

            if !healthKit.readWeight || healthKit.weightPermissionStatus != .authorized {
                Button("Connect Apple Health", systemImage: "heart.fill") {
                    Task { await healthKit.requestWeightPermission() }
                }
                .buttonStyle(.glassProminent)
                .tint(BulkheadPalette.gaugeEmerald)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 12)
    }

    private func toggle(_ metric: ProgressOverlayMetric) {
        if visibleOverlays.contains(metric) {
            visibleOverlays.remove(metric)
        } else {
            visibleOverlays.insert(metric)
        }
    }

    private func displayWeight(_ kg: Double) -> Double {
        useImperial ? UnitConversion.kgToLbs(kg) : kg
    }

    private func formattedWeight(_ value: Double?) -> String? {
        guard let value else { return nil }
        return UnitConversion.weightDisplay(value, imperial: useImperial)
    }

    private func formattedWeightChange(_ value: Double?) -> String {
        guard let value else { return "—" }
        let sign = value >= 0 ? "+" : ""
        let displayValue = useImperial ? UnitConversion.kgToLbs(value) : value
        return "\(sign)\(displayValue.formatted(.number.precision(.fractionLength(1)))) \(UnitConversion.weightUnit(useImperial))"
    }

    private func projectedOverlayValue(
        for day: ProgressChartDay,
        metric: ProgressOverlayMetric
    ) -> Double? {
        guard let metricValue = day.value(for: metric),
              let metricDomain = ProgressChartCalculator.overlayDomain(for: metric, days: chartDays) else {
            return nil
        }
        return ProgressChartCalculator.project(metricValue, from: metricDomain, into: weightDomain)
    }

    private var chartSeriesDomain: [String] {
        ["weight"] + visibleOverlays.map(\.rawValue).sorted()
    }

    private func chartSeriesColor(for series: String) -> Color {
        switch series {
        case "weight": PointCategory.protein.color
        default: ProgressOverlayMetric(rawValue: series)?.minimalTint ?? .secondary
        }
    }

    private func chartSeriesStroke(for series: String) -> StrokeStyle {
        switch series {
        case "weight": StrokeStyle(lineWidth: 3)
        default: ProgressOverlayMetric(rawValue: series)?.strokeStyle ?? StrokeStyle(lineWidth: 2)
        }
    }
}

// MARK: - Chart Models & Calculator

enum ProgressRange: String, CaseIterable, Identifiable, Sendable {
    case week = "1W"
    case month = "1M"
    case threeMonths = "3M"
    case year = "1Y"

    var id: String { rawValue }

    var days: Int {
        switch self {
        case .week: 7
        case .month: 30
        case .threeMonths: 90
        case .year: 365
        }
    }

    var axisCount: Int {
        switch self {
        case .week: 7
        case .month: 6
        case .threeMonths: 6
        case .year: 7
        }
    }

    var axisLabelStyle: Date.FormatStyle {
        switch self {
        case .week: .dateTime.weekday(.narrow)
        case .month, .threeMonths: .dateTime.month(.abbreviated).day()
        case .year: .dateTime.month(.abbreviated)
        }
    }
}

enum ProgressOverlayMetric: String, CaseIterable, Identifiable, Sendable {
    case trend
    case calories
    case protein
    case carb
    case fat
    case alcohol
    case cheat

    static let nutritionCases: [ProgressOverlayMetric] = [.calories, .protein, .carb, .fat, .alcohol, .cheat]

    var id: String { rawValue }

    var title: String {
        switch self {
        case .trend: "Trend"
        case .calories: "Calories"
        case .protein: "Protein"
        case .carb: "Carbs"
        case .fat: "Fat"
        case .alcohol: "Alcohol"
        case .cheat: "Cheat"
        }
    }

    var shortTitle: String {
        switch self {
        case .trend: "EMA"
        case .calories: "Kcal"
        case .protein: "P"
        case .carb: "C"
        case .fat: "F"
        case .alcohol: "A"
        case .cheat: "X"
        }
    }

    var systemImage: String {
        switch self {
        case .trend: "waveform.path.ecg"
        case .calories: "flame.fill"
        case .protein: "p.circle.fill"
        case .carb: "c.circle.fill"
        case .fat: "f.circle.fill"
        case .alcohol: "wineglass"
        case .cheat: "sparkles"
        }
    }

    var tint: Color {
        switch self {
        case .trend: BulkheadPalette.marineBrass
        case .calories: BulkheadPalette.gaugeEmerald
        case .protein: PointCategory.protein.color
        case .carb: PointCategory.carb.color
        case .fat: PointCategory.fat.color
        case .alcohol: PointCategory.alcohol.color
        case .cheat: PointCategory.cheat.color
        }
    }

    var minimalTint: Color {
        switch self {
        case .trend: BulkheadPalette.marineBrass
        case .calories: BulkheadPalette.gaugeEmerald.opacity(0.85)
        case .protein, .carb, .fat, .alcohol, .cheat: .secondary.opacity(0.6)
        }
    }

    var strokeStyle: StrokeStyle {
        switch self {
        case .trend: StrokeStyle(lineWidth: 2.5, dash: [6, 4])
        case .calories: StrokeStyle(lineWidth: 2.5)
        case .protein, .carb, .fat, .alcohol, .cheat: StrokeStyle(lineWidth: 2, dash: [4, 4])
        }
    }
}

struct ProgressChartDay: Identifiable {
    let date: Date
    let weightSample: WeightSample?
    let log: DailyLog?

    var id: String { date.isoDateString }
    var weightKg: Double? { weightSample?.weightKg }
    var trendWeightKg: Double? { weightSample?.trendWeightKg }
    var calories: Double? { log?.estimatedCalories }
    var proteinPoints: Double? { log?.proteinPoints }
    var carbPoints: Double? { log?.carbPoints }
    var fatPoints: Double? { log?.fatPoints }
    var alcoholPoints: Double? { log?.alcoholPoints }
    var cheatPoints: Double? { log?.cheatPoints }

    func value(for metric: ProgressOverlayMetric) -> Double? {
        switch metric {
        case .trend: trendWeightKg
        case .calories: calories
        case .protein: proteinPoints
        case .carb: carbPoints
        case .fat: fatPoints
        case .alcohol: alcoholPoints
        case .cheat: cheatPoints
        }
    }
}

enum ProgressChartCalculator {
    static func dateInterval(
        for range: ProgressRange,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> DateInterval {
        let end = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -(range.days - 1), to: end) ?? end
        let endOfRange = calendar.date(byAdding: .day, value: 1, to: end) ?? now
        return DateInterval(start: start, end: endOfRange)
    }

    static func makeDays(
        weights: [WeightSample],
        logs: [DailyLog],
        range: ProgressRange,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> [ProgressChartDay] {
        let interval = dateInterval(for: range, now: now, calendar: calendar)

        var logsByDay: [String: DailyLog] = [:]
        for log in logs {
            guard let date = Date.fromISODateString(log.dateString, calendar: calendar),
                  interval.contains(date) else { continue }
            logsByDay[calendar.startOfDay(for: date).isoDateString(calendar: calendar)] = log
        }

        var latestWeightByDay: [String: WeightSample] = [:]
        for entry in weights where interval.contains(entry.date) {
            let day = calendar.startOfDay(for: entry.date)
            let key = day.isoDateString(calendar: calendar)
            if let existing = latestWeightByDay[key], existing.date >= entry.date { continue }
            latestWeightByDay[key] = entry
        }

        return (0..<range.days).compactMap { offset -> ProgressChartDay? in
            guard let date = calendar.date(byAdding: .day, value: offset, to: interval.start) else { return nil }
            let day = calendar.startOfDay(for: date)
            let key = day.isoDateString(calendar: calendar)
            let chartDay = ProgressChartDay(
                date: day,
                weightSample: latestWeightByDay[key],
                log: logsByDay[key]
            )
            return chartDay.weightSample == nil && chartDay.log == nil ? nil : chartDay
        }
        .sorted { $0.date < $1.date }
    }

    static func nearestDay(to selectedDate: Date?, in days: [ProgressChartDay]) -> ProgressChartDay? {
        guard let selectedDate else { return nil }
        return days.min { abs($0.date.timeIntervalSince(selectedDate)) < abs($1.date.timeIntervalSince(selectedDate)) }
    }

    static func overlayDomain(
        for metric: ProgressOverlayMetric,
        days: [ProgressChartDay]
    ) -> ClosedRange<Double>? {
        let values = days.compactMap { $0.value(for: metric) }
        guard let minimum = values.min(), let maximum = values.max() else { return nil }
        if minimum == maximum {
            let padding = max(abs(minimum) * 0.1, 1)
            return (minimum - padding)...(maximum + padding)
        }
        return minimum...maximum
    }

    static func weightDomain(
        days: [ProgressChartDay],
        useImperial: Bool
    ) -> ClosedRange<Double> {
        let displayedWeights = days.flatMap { day -> [Double] in
            [
                day.weightKg.map { displayWeight($0, useImperial: useImperial) },
                day.trendWeightKg.map { displayWeight($0, useImperial: useImperial) }
            ].compactMap { $0 }
        }
        guard let minimum = displayedWeights.min(), let maximum = displayedWeights.max() else {
            let baseline = useImperial ? 176.0 : 80.0
            return (baseline - 1)...(baseline + 1)
        }
        let spread = maximum - minimum
        let padding = max(spread * 0.2, useImperial ? 0.6 : 0.3)
        return (minimum - padding)...(maximum + padding)
    }

    static func project(
        _ value: Double,
        from sourceDomain: ClosedRange<Double>,
        into targetDomain: ClosedRange<Double>
    ) -> Double {
        let sourceSpan = sourceDomain.upperBound - sourceDomain.lowerBound
        let targetSpan = targetDomain.upperBound - targetDomain.lowerBound
        guard sourceSpan > 0, targetSpan > 0 else {
            return (targetDomain.lowerBound + targetDomain.upperBound) / 2
        }
        let normalizedValue = (value - sourceDomain.lowerBound) / sourceSpan
        return targetDomain.lowerBound + (normalizedValue * targetSpan)
    }

    private static func displayWeight(_ kg: Double, useImperial: Bool) -> Double {
        useImperial ? UnitConversion.kgToLbs(kg) : kg
    }
}

private struct ProgressOverlayChip: View {
    let title: String
    let systemImage: String
    let tint: Color
    let isActive: Bool
    let isInteractive: Bool
    var action: (() -> Void)?

    var body: some View {
        Group {
            if let action, isInteractive {
                Button(action: action) { content }
                    .buttonStyle(.plain)
            } else {
                content
            }
        }
    }

    private var content: some View {
        Label(title, systemImage: systemImage)
            .font(.footnote.weight(.medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .foregroundStyle(isActive ? tint : .secondary)
            .background(Color(.tertiarySystemFill), in: .capsule)
            .overlay {
                Capsule()
                    .strokeBorder(isActive ? tint.opacity(0.45) : .clear, lineWidth: 1)
            }
    }
}

private struct ProgressMetricCard: View {
    let title: String
    let value: String
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.headline.monospacedDigit())
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: BulkheadMetrics.cardCornerRadius))
    }
}

private struct ProgressSelectionCard: View {
    let day: ProgressChartDay
    let useImperial: Bool
    let visibleOverlays: Set<ProgressOverlayMetric>

    private var detailMetrics: [ProgressOverlayMetric] {
        ProgressOverlayMetric.allCases.filter { visibleOverlays.contains($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(day.date, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            LazyVGrid(columns: [.init(.flexible()), .init(.flexible())], spacing: 10) {
                ProgressSelectionValue(
                    title: "Weight",
                    value: day.weightKg.map { UnitConversion.weightDisplay($0, imperial: useImperial) } ?? "—",
                    tint: PointCategory.protein.color
                )

                if visibleOverlays.contains(.trend) {
                    ProgressSelectionValue(
                        title: "EMA",
                        value: day.trendWeightKg.map { UnitConversion.weightDisplay($0, imperial: useImperial) } ?? "—",
                        tint: BulkheadPalette.marineBrass
                    )
                }

                ForEach(detailMetrics.filter { $0 != .trend }) { metric in
                    ProgressSelectionValue(
                        title: metric.title,
                        value: formattedValue(for: metric),
                        tint: metric.tint
                    )
                }
            }
        }
        .padding(14)
        .background(Color(.tertiarySystemFill).opacity(0.55), in: .rect(cornerRadius: 16))
    }

    private func formattedValue(for metric: ProgressOverlayMetric) -> String {
        switch metric {
        case .trend: day.trendWeightKg.map { UnitConversion.weightDisplay($0, imperial: useImperial) } ?? "—"
        case .calories: day.calories.map { "\($0.formatted(.number.precision(.fractionLength(0)))) kcal" } ?? "—"
        case .protein: day.proteinPoints.map { "\($0.pointString) pts" } ?? "—"
        case .carb: day.carbPoints.map { "\($0.pointString) pts" } ?? "—"
        case .fat: day.fatPoints.map { "\($0.pointString) pts" } ?? "—"
        case .alcohol: day.alcoholPoints.map { "\($0.pointString) pts" } ?? "—"
        case .cheat: day.cheatPoints.map { "\($0.pointString) pts" } ?? "—"
        }
    }
}

private struct ProgressSelectionValue: View {
    let title: String
    let value: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
