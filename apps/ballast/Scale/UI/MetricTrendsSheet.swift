// MetricTrendsSheet.swift — Native iOS 26/27 Liquid Glass Trends cockpit across all 5 Apple Health Body Measurements.
// INVARIANT: All BodyMeasurementTrendEngine calculations stay memoized in @State snapshot (zero recompute during 120 Hz scrubbing); zero stacked glass on scrolling rows.
// WHY: Delivers crisp, icon-first, pixel-aligned Trends, Goal tracking, smoothed Weekly Pace, and Smart Body Fat visibility.

import BulkheadSignals
import BulkheadUI
import Charts
import SwiftUI

extension ChartMetric {
    func trendLineColor(for colorScheme: ColorScheme) -> Color {
        switch self {
        case .weight:
            return colorScheme == .dark
                ? Color(red: 0.48, green: 0.65, blue: 0.99)
                : Color(red: 0.24, green: 0.46, blue: 0.88)
        case .bodyFat:
            return BulkheadPalette.marineBrass
        case .leanMass:
            return BulkheadPalette.gaugeEmerald
        case .bmi:
            return colorScheme == .light ? Color(red: 0.12, green: 0.46, blue: 0.78) : .cyan
        case .waist:
            return colorScheme == .light
                ? Color(red: 0.36, green: 0.32, blue: 0.80)
                : Color(red: 0.56, green: 0.52, blue: 0.98)
        }
    }
}

struct MetricTrendsSheet: View {
    @Environment(ScaleEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var glassNS

    let initialMetric: ChartMetric
    let isEmbeddedTab: Bool
    var externalMetricSelection: Binding<ChartMetric>?
    var onOpenSettings: (() -> Void)?
    var close: (() -> Void)?

    @State private var internalMetric: ChartMetric
    @State private var selectedRange: TrendWindowRange = .thirtyDays
    @State private var pageOffset: Int = 0
    @State private var rawSelectionDate: Date?
    @State private var scrubbedPoint: MetricTrendPoint?
    @State private var selectedMonthKey: Int?
    @State private var showAllWeeks = false
    @State private var showLogSheet = false
    @State private var showGoalEditor = false
    @State private var snapshot = MetricTrendsSnapshot.empty
    @State private var hasLoadedSnapshot = false
    @State private var frameCache = FrameSnapshotCache()

    @MainActor
    private final class FrameSnapshotCache {
        struct Key: Equatable {
            let archiveVersion: Int
            let metric: ChartMetric
            let range: TrendWindowRange
            let pageOffset: Int
            let monthKey: Int?
            let weightGoal: WeightGoal
            let outlierSettings: TrendOutlierSettings
        }
        var key: Key?
        var value: MetricTrendsSnapshot?
    }

    private struct MetricLogItem {
        let entry: HealthWeighIn
        let value: Double
        let monthKey: Int
    }

    private struct MetricTrendsSnapshot {
        var analysis: MetricTrendAnalysis
        var window: MetricTrendWindow
        var goalProgress: GoalProgressSummary?
        var yDomain: ClosedRange<Double>
        var metricEntries: [MetricLogItem]
        var monthBuckets: [(key: Int, label: String)]
        var filteredLogs: [MetricLogItem]

        static let empty = MetricTrendsSnapshot(
            analysis: BodyMeasurementTrendEngine.analyze([], metric: .weight),
            window: BodyMeasurementTrendEngine.analyze([], metric: .weight).window(for: .thirtyDays, pageOffset: 0),
            goalProgress: nil,
            yDomain: 0...100,
            metricEntries: [],
            monthBuckets: [],
            filteredLogs: []
        )
    }

    init(
        initialMetric: ChartMetric = .weight,
        isEmbeddedTab: Bool = false,
        externalMetricSelection: Binding<ChartMetric>? = nil,
        onOpenSettings: (() -> Void)? = nil,
        close: (() -> Void)? = nil
    ) {
        self.initialMetric = initialMetric
        self.isEmbeddedTab = isEmbeddedTab
        self.externalMetricSelection = externalMetricSelection
        self.onOpenSettings = onOpenSettings
        self.close = close
        _internalMetric = State(initialValue: initialMetric)
    }

    private var selectedMetric: ChartMetric {
        externalMetricSelection?.wrappedValue ?? internalMetric
    }

    private func setSelectedMetric(_ metric: ChartMetric) {
        if let binding = externalMetricSelection {
            binding.wrappedValue = metric
        } else {
            internalMetric = metric
        }
    }

    private var activeSnapshot: MetricTrendsSnapshot {
        if hasLoadedSnapshot { return snapshot }
        let key = FrameSnapshotCache.Key(
            archiveVersion: engine.archiveVersion,
            metric: selectedMetric,
            range: selectedRange,
            pageOffset: pageOffset,
            monthKey: selectedMonthKey,
            weightGoal: engine.weightGoal,
            outlierSettings: engine.outlierSettings
        )
        if frameCache.key == key, let cached = frameCache.value {
            return cached
        }
        let built = computeSnapshot()
        frameCache.key = key
        frameCache.value = built
        return built
    }
    private var analysis: MetricTrendAnalysis { activeSnapshot.analysis }
    private var currentWindow: MetricTrendWindow { activeSnapshot.window }
    private var goalProgress: GoalProgressSummary? { activeSnapshot.goalProgress }
    private var yDomain: ClosedRange<Double> { activeSnapshot.yDomain }
    private var monthBuckets: [(key: Int, label: String)] { activeSnapshot.monthBuckets }
    private var filteredLogs: [MetricLogItem] { activeSnapshot.filteredLogs }

    private var visibleRanges: [TrendWindowRange] {
        TrendWindowRange.visibleCases(hasGoal: engine.weightGoal.isEnabled)
    }

    private var activeLatestPoint: MetricTrendPoint? {
        if pageOffset > 0 || analysis.isRobustMode {
            return currentWindow.points.last
        }
        return analysis.latestPoint
    }

    private var activeWindowDirection: TrendDirection {
        currentWindow.windowDirection
    }

    private var activeWindowDelta: Double? {
        currentWindow.windowDelta
    }

    private var activeDirectionColor: Color {
        if selectedMetric == .weight, let gp = goalProgress {
            if let aligned = gp.goal.isAligned(direction: activeWindowDirection, resolvedPhase: gp.resolvedPhase) {
                return aligned ? BulkheadPalette.gaugeEmerald : BulkheadPalette.marineBrass
            }
        }
        return .secondary
    }

    private var trendTint: Color {
        selectedMetric.trendLineColor(for: colorScheme)
    }

    private var measuredColor: Color {
        colorScheme == .dark ? Color.white.opacity(0.92) : Color.primary.opacity(0.86)
    }

    private var canvasBackground: Color {
        colorScheme == .dark
            ? Color(red: 0.06, green: 0.07, blue: 0.10)
            : Color(red: 0.95, green: 0.97, blue: 0.99)
    }

    private var selectedMonthLabel: String {
        guard let key = selectedMonthKey else { return "All" }
        return monthBuckets.first(where: { $0.key == key })?.label ?? "All"
    }

    private var showPointMarkers: Bool {
        currentWindow.points.count <= 45 && !currentWindow.isDownsampled
    }

    private func computeWindowAndDomain(
        analysis: MetricTrendAnalysis,
        goalProgress: GoalProgressSummary?
    ) -> (window: MetricTrendWindow, yDomain: ClosedRange<Double>) {
        let effectiveRange: TrendWindowRange = (!engine.weightGoal.isEnabled && selectedRange == .goal)
            ? .thirtyDays
            : selectedRange
        let goalStart = engine.weightGoal.isEnabled ? engine.weightGoal.startDate : nil
        let computedWindow = analysis.window(
            for: effectiveRange,
            pageOffset: pageOffset,
            goalStartDate: goalStart
        )

        var lo = Double.infinity
        var hi = -Double.infinity
        for pt in computedWindow.points {
            if pt.rawValue < lo { lo = pt.rawValue }
            if pt.rawValue > hi { hi = pt.rawValue }
            if pt.rollingAverage < lo { lo = pt.rollingAverage }
            if pt.rollingAverage > hi { hi = pt.rollingAverage }
        }

        if selectedMetric == .weight, let gp = goalProgress, lo.isFinite && hi.isFinite {
            let target = gp.goal.targetWeightKg
            let nearMin = abs(target - lo) <= 6.0
            let nearMax = abs(target - hi) <= 6.0
            if effectiveRange == .goal || nearMin || nearMax {
                if gp.resolvedPhase == .maintenance {
                    lo = min(lo, target - gp.goal.maintenanceBandKg)
                    hi = max(hi, target + gp.goal.maintenanceBandKg)
                } else {
                    lo = min(lo, target)
                    hi = max(hi, target)
                }
            }
        }

        let domain: ClosedRange<Double>
        if lo.isFinite && hi.isFinite {
            let minSpan = max(selectedMetric.noiseDeadband * 4.0, 0.8)
            let span = max(hi - lo, minSpan)
            let pad = max(span * 0.14, 0.25)
            domain = (lo - pad)...(hi + pad)
        } else {
            domain = 0...100
        }
        return (computedWindow, domain)
    }

    private func computeSnapshot() -> MetricTrendsSnapshot {
        let computedAnalysis = engine.trendAnalysis(for: selectedMetric)
        let computedGoalProgress: GoalProgressSummary? = selectedMetric == .weight
            ? WeightGoalEngine.evaluate(goal: engine.weightGoal, analysis: computedAnalysis)
            : nil
        let (computedWindow, domain) = computeWindowAndDomain(
            analysis: computedAnalysis,
            goalProgress: computedGoalProgress
        )

        let monthKeys = engine.weighInMonthKeys
        let monthLabels = engine.monthLabelsByKey
        let hasPrecomputedMonths = monthKeys.count == engine.weighIns.count
        let cal = hasPrecomputedMonths ? nil : Calendar.current
        var entries: [MetricLogItem] = []
        entries.reserveCapacity(engine.weighIns.count)
        var seen: Set<Int> = []
        var buckets: [(Int, String)] = []

        for (idx, entry) in engine.weighIns.enumerated() {
            guard let val = selectedMetric.value(from: entry), val.isFinite else { continue }
            let monthKey: Int
            if hasPrecomputedMonths {
                monthKey = monthKeys[idx]
            } else {
                let comps = cal!.dateComponents([.year, .month], from: entry.date)
                monthKey = (comps.year ?? 0) * 100 + (comps.month ?? 0)
            }
            entries.append(MetricLogItem(entry: entry, value: val, monthKey: monthKey))
            if monthKey > 0 && seen.insert(monthKey).inserted {
                let label = monthLabels[monthKey] ?? Self.monthFormatter.string(from: entry.date)
                buckets.append((monthKey, label))
            }
        }

        let filtered: [MetricLogItem]
        if let key = selectedMonthKey {
            filtered = entries.filter { $0.monthKey == key }
        } else {
            filtered = entries
        }

        return MetricTrendsSnapshot(
            analysis: computedAnalysis,
            window: computedWindow,
            goalProgress: computedGoalProgress,
            yDomain: domain,
            metricEntries: entries,
            monthBuckets: buckets,
            filteredLogs: filtered
        )
    }

    private func rebuildForMetricOrArchive() {
        let key = FrameSnapshotCache.Key(
            archiveVersion: engine.archiveVersion,
            metric: selectedMetric,
            range: selectedRange,
            pageOffset: pageOffset,
            monthKey: selectedMonthKey,
            weightGoal: engine.weightGoal,
            outlierSettings: engine.outlierSettings
        )
        if !hasLoadedSnapshot, frameCache.key == key, let cached = frameCache.value {
            snapshot = cached
        } else {
            snapshot = computeSnapshot()
        }
        frameCache.key = nil
        frameCache.value = nil
        hasLoadedSnapshot = true
    }

    private func rebuildWindowAndDomain(refreshGoal: Bool = false) {
        let updatedGoal: GoalProgressSummary? = refreshGoal
            ? (selectedMetric == .weight ? WeightGoalEngine.evaluate(goal: engine.weightGoal, analysis: snapshot.analysis) : nil)
            : snapshot.goalProgress
        let (computedWindow, domain) = computeWindowAndDomain(
            analysis: snapshot.analysis,
            goalProgress: updatedGoal
        )
        snapshot.goalProgress = updatedGoal
        snapshot.window = computedWindow
        snapshot.yDomain = domain
    }

    private func rebuildFilteredLogs() {
        if let key = selectedMonthKey {
            snapshot.filteredLogs = snapshot.metricEntries.filter { $0.monthKey == key }
        } else {
            snapshot.filteredLogs = snapshot.metricEntries
        }
    }

    var body: some View {
        ZStack {
            ambientCanvas
                .ignoresSafeArea()

            VStack(spacing: 0) {
                headerBar
                    .padding(.horizontal, 18)
                    .padding(.top, isEmbeddedTab ? 8 : 14)
                    .padding(.bottom, 10)

                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        metricSwitcherStrip

                        heroSummaryRow
                            .padding(.horizontal, 20)

                        chartSection
                            .padding(.horizontal, 16)

                        rangeAndPagingBar
                            .padding(.horizontal, 18)

                        if selectedMetric == .weight {
                            goalProgressSection
                                .padding(.horizontal, 18)
                        }

                        if analysis.momentum != nil || !analysis.weeklyAverages.isEmpty {
                            weeklyPaceSection
                                .padding(.horizontal, 18)
                        }

                        if let rhythm = analysis.weeklyRhythm {
                            weeklyRhythmCard(rhythm)
                                .padding(.horizontal, 18)
                        }

                        trendsAnalysisSection
                            .padding(.horizontal, 18)
                            .padding(.top, 2)

                        recordedLogsSection
                            .padding(.horizontal, 18)
                            .padding(.top, 4)
                            .padding(.bottom, 28)
                    }
                    .padding(.top, 4)
                }
            }
        }
        .sensoryFeedback(.selection, trigger: scrubbedPoint?.id)
        .sensoryFeedback(.selection, trigger: selectedMetric)
        .sensoryFeedback(.selection, trigger: selectedRange)
        .sensoryFeedback(.selection, trigger: pageOffset)
        .onChange(of: rawSelectionDate) { _, newDate in
            guard let target = newDate, !currentWindow.points.isEmpty else {
                // Keep the selected day actionable when the finger lifts from the chart.
                if !analysis.isRobustMode { scrubbedPoint = nil }
                return
            }
            scrubbedPoint = currentWindow.nearestPoint(to: target)
        }
        .onAppear {
            rebuildForMetricOrArchive()
        }
        .onChange(of: engine.archiveVersion) { _, _ in
            rebuildForMetricOrArchive()
            if !analysis.isRobustMode && rawSelectionDate == nil {
                scrubbedPoint = nil
            } else if let date = scrubbedPoint?.date {
                let nearest = currentWindow.nearestPoint(to: date)
                scrubbedPoint = nearest?.date == date ? nearest : nil
            }
        }
        .onChange(of: engine.weightGoal) { _, newGoal in
            if !newGoal.isEnabled && selectedRange == .goal {
                selectedRange = .thirtyDays
            }
            rebuildWindowAndDomain(refreshGoal: true)
        }
        .onChange(of: selectedMetric) { _, _ in
            pageOffset = 0
            rawSelectionDate = nil
            scrubbedPoint = nil
            selectedMonthKey = nil
            showAllWeeks = false
            rebuildForMetricOrArchive()
        }
        .onChange(of: selectedRange) { _, _ in
            pageOffset = 0
            rawSelectionDate = nil
            scrubbedPoint = nil
            rebuildWindowAndDomain()
        }
        .onChange(of: pageOffset) { _, _ in
            rawSelectionDate = nil
            scrubbedPoint = nil
            rebuildWindowAndDomain()
        }
        .onChange(of: selectedMonthKey) { _, _ in
            rebuildFilteredLogs()
        }
        .sheet(isPresented: $showLogSheet) {
            LogMeasurementSheet(
                defaultMode: selectedMetric == .waist ? .attach : .manual
            )
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showGoalEditor) {
            GoalEditorSheet()
                .presentationDetents([.large])
        }
    }

    // MARK: - Ambient Backdrop (Zero-Blur RadialGradients for 120 Hz Scroll Compositing)

    private var ambientCanvas: some View {
        let topGlow = trendTint.opacity(colorScheme == .dark ? 0.16 : 0.11)
        let bottomGlow = Color.indigo.opacity(colorScheme == .dark ? 0.12 : 0.07)

        return ZStack {
            canvasBackground

            RadialGradient(
                colors: [topGlow, topGlow.opacity(0.32), .clear],
                center: UnitPoint(x: 0.72, y: 0.16),
                startRadius: 10,
                endRadius: 260
            )

            RadialGradient(
                colors: [bottomGlow, bottomGlow.opacity(0.28), .clear],
                center: UnitPoint(x: 0.22, y: 0.78),
                startRadius: 10,
                endRadius: 240
            )
        }
        .animation(.easeInOut(duration: 0.4), value: selectedMetric)
    }

    // MARK: - Top Header Bar (Single-Line Non-Wrapping Goal Pill)

    private var headerBar: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                if isEmbeddedTab {
                    if let close { CloseScaleButton(close: close) }
                    Text(selectedMetric.fullTitle)
                        .font(.system(size: 24, weight: .bold, design: .rounded))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                        .contentTransition(.interpolate)

                    Spacer(minLength: 6)

                    Button {
                        showGoalEditor = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "target")
                                .font(.system(size: 12.5, weight: .semibold))
                            Text(engine.weightGoal.isEnabled ? String(format: "%.1f", engine.weightGoal.targetWeightKg) : "Goal")
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .foregroundStyle(engine.weightGoal.isEnabled ? BulkheadPalette.gaugeEmerald : .primary)
                        .padding(.horizontal, 11)
                        .frame(height: 36)
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.glass)
                    .glassEffectID("trends-goal", in: glassNS)
                    .accessibilityLabel(engine.weightGoal.isEnabled ? "Edit Weight Goal" : "Set Weight Goal")

                    Button {
                        showLogSheet = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(width: 36, height: 36)
                    }
                    .buttonStyle(.glass)
                    .glassEffectID("trends-add", in: glassNS)
                    .accessibilityLabel("Log \(selectedMetric.fullTitle)")

                    if let onOpenSettings {
                        Button(action: onOpenSettings) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 14.5, weight: .semibold))
                                .frame(width: 36, height: 36)
                        }
                        .buttonStyle(.glass)
                        .glassEffectID("trends-settings", in: glassNS)
                        .accessibilityLabel("Settings")
                    }
                } else {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(width: 38, height: 38)
                    }
                    .buttonStyle(.glass)
                    .glassEffectID("trends-close", in: glassNS)
                    .accessibilityLabel("Close Trends")

                    Spacer()

                    Text(selectedMetric.fullTitle)
                        .font(.system(size: 17, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)
                        .contentTransition(.interpolate)

                    Spacer()

                    Button {
                        showLogSheet = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 16, weight: .semibold))
                            .frame(width: 38, height: 38)
                    }
                    .buttonStyle(.glass)
                    .glassEffectID("trends-add", in: glassNS)
                    .accessibilityLabel("Log \(selectedMetric.fullTitle)")
                }
            }
        }
    }

    // MARK: - Metric Switcher Strip

    private var metricSwitcherStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(ChartMetric.allCases) { metric in
                        let isSelected = metric == selectedMetric
                        let tint = metric.trendLineColor(for: colorScheme)
                        Button {
                            setSelectedMetric(metric)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: metric.icon)
                                    .font(.system(size: 11, weight: .semibold))
                                Text(metric.fullTitle)
                                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                            }
                            .padding(.horizontal, 13)
                            .padding(.vertical, 8)
                            .foregroundStyle(isSelected ? tint : .secondary)
                            .glassEffect(
                                isSelected
                                    ? .regular.tint(tint.opacity(colorScheme == .dark ? 0.28 : 0.16)).interactive()
                                    : .regular.interactive(),
                                in: .capsule
                            )
                            .glassEffectID("switcher-\(metric.rawValue)", in: glassNS)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 2)
                .animation(.snappy(duration: 0.22), value: selectedMetric)
            }
        }
    }

    // MARK: - Period-Aware Hero Summary Row

    private var heroSummaryRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    if let point = scrubbedPoint ?? activeLatestPoint {
                        HStack(alignment: .firstTextBaseline, spacing: selectedMetric == .bodyFat ? 2 : 5) {
                            Text(selectedMetric.formattedNumber(point.rawValue))
                                .font(.system(size: 40, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .contentTransition(.numericText(value: point.rawValue))
                                .foregroundStyle(.primary)

                            if !selectedMetric.unit.isEmpty {
                                Text(selectedMetric.unit)
                                    .font(.system(size: 20, weight: .semibold, design: .rounded))
                                    .foregroundStyle(.secondary)
                            }
                        }

                        HStack(spacing: 6) {
                            Text(Self.formatHeroDate(point.date))
                                .font(.system(size: 13.5, weight: .medium, design: .rounded))
                                .foregroundStyle(.secondary)

                            if pageOffset > 0 && scrubbedPoint == nil {
                                Text("·")
                                    .foregroundStyle(.tertiary)
                                Text(Self.formatWindowSpan(start: currentWindow.startDate, end: currentWindow.endDate))
                                    .font(.system(size: 13, weight: .medium, design: .rounded))
                                    .foregroundStyle(.tertiary)
                            } else if analysis.eligibleDayCount > 0 {
                                let displayTrend = point.rollingAverage
                                Text("·")
                                    .foregroundStyle(.tertiary)
                                Text("Trend \(selectedMetric.formattedValue(displayTrend))")
                                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(trendTint)
                            }
                        }
                    } else if !engine.hasLoadedInitialArchive && pageOffset == 0 {
                        ProgressView("Loading trends…")
                            .padding(.vertical, 12)
                    } else {
                        Text("—")
                            .font(.system(size: 40, weight: .bold, design: .rounded))
                            .foregroundStyle(.secondary)

                        Text(
                            pageOffset > 0
                                ? Self.formatWindowSpan(start: currentWindow.startDate, end: currentWindow.endDate)
                                : "No \(selectedMetric.lowercaseLabel) logs yet"
                        )
                        .font(.system(size: 14, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 8)

                if activeLatestPoint != nil {
                    VStack(alignment: .trailing, spacing: 3) {
                        HStack(spacing: 5) {
                            Image(systemName: activeWindowDirection.symbolName)
                                .font(.system(size: 14, weight: .semibold))
                            Text(activeWindowDirection.label)
                                .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                        }
                        .foregroundStyle(activeDirectionColor)

                        if let delta = activeWindowDelta {
                            Text("\(selectedMetric.formattedSignedDelta(delta)) · \(currentWindow.range.rawValue)")
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.bottom, 3)
                }
            }

            if analysis.isRobustMode, let point = scrubbedPoint ?? activeLatestPoint,
               let info = point.outlier, info.isFlagged || scrubbedPoint != nil || info.isManual {
                outlierControls(point, info: info)
            }

            if selectedMetric == .bodyFat && engine.profile.smartBodyFatEnabled {
                smartBodyFatBadge
            }
        }
    }

    private func outlierControls(_ point: MetricTrendPoint, info: PointOutlierInfo) -> some View {
        let dip = info.kind == .dip
        let tint: Color = info.isFlagged ? (dip ? .cyan : BulkheadPalette.marineBrass) : .secondary
        let pull = Int((info.dampingWeight * 100).rounded())
        let status: String = switch info.confirmation {
        case .pending: dip ? "Below trend · watching" : "Elevated · watching"
        case .confirmedTransient: "Transient \(dip ? "dip" : "spike") · \(pull)% pull"
        case .confirmedSustained: "Sustained shift"
        case .manualOutlier: "Manual outlier"
        case .manualNormal: "Counted normal"
        case .none: "Normal · \(pull)% pull"
        }
        return HStack(spacing: 8) {
            Text(status)
                .foregroundStyle(tint)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(tint.opacity(0.12), in: Capsule())
            Spacer(minLength: 0)
            Button(info.isManual ? "Reset Auto" : info.isFlagged ? "Keep Normal" : "Mark Outlier") {
                engine.setOutlierOverride(info.nextOverride, for: point.date)
            }
            .foregroundStyle(trendTint)
            .accessibilityHint("Applies to all measurements on this day")
            if scrubbedPoint != nil {
                Button {
                    rawSelectionDate = nil
                    scrubbedPoint = nil
                } label: {
                    Image(systemName: "xmark.circle.fill").font(.body)
                }
                .foregroundStyle(.secondary)
                .accessibilityLabel("Clear selection")
            }
        }
        .font(.system(size: 12, weight: .semibold, design: .rounded))
        .buttonStyle(.plain)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    @ViewBuilder
    private var smartBodyFatBadge: some View {
        let label: String = {
            if let anchor = engine.profile.lastTapeAnchor {
                return String(format: "Tape-anchored · %@ (%.1f%%)", anchor.method.label, anchor.estimatedFatPercent)
            }
            if let est = engine.currentSmartTapeEstimate {
                return String(format: "Smart · %@ (%.1f%%)", est.method.label, est.bodyFatPercent)
            }
            return "Smart Body Fat · Log Waist to anchor"
        }()

        Button {
            onOpenSettings?()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "sparkles")
                    .font(.system(size: 10.5, weight: .bold))
                Text(label)
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                if onOpenSettings != nil {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .opacity(0.6)
                }
            }
            .foregroundStyle(BulkheadPalette.marineBrass)
            .padding(.horizontal, 10)
            .padding(.vertical, 4.5)
            .background(BulkheadPalette.marineBrass.opacity(colorScheme == .dark ? 0.16 : 0.11), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Dual-Series Chart & Legend

    private var chartSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if currentWindow.points.count >= 2 {
                dualSeriesChart
            } else if !engine.hasLoadedInitialArchive && pageOffset == 0 {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 190)
            } else {
                emptyChartPlaceholder
            }

            legendRow
                .padding(.horizontal, 4)
        }
    }

    private var dualSeriesChart: some View {
        let points = currentWindow.points
        let domain = yDomain
        let floor = domain.lowerBound
        let activeGoal = selectedMetric == .weight ? goalProgress : nil

        return Chart {
            if let gp = activeGoal {
                let target = gp.goal.targetWeightKg
                if gp.resolvedPhase == .maintenance {
                    let lo = max(domain.lowerBound, target - gp.goal.maintenanceBandKg)
                    let hi = min(domain.upperBound, target + gp.goal.maintenanceBandKg)
                    if hi > lo {
                        RectangleMark(
                            yStart: .value("Band Low", lo),
                            yEnd: .value("Band High", hi)
                        )
                        .foregroundStyle(BulkheadPalette.gaugeEmerald.opacity(colorScheme == .dark ? 0.12 : 0.09))
                    }
                }
                if domain.contains(target) {
                    RuleMark(y: .value("Goal", target))
                        .lineStyle(StrokeStyle(lineWidth: 1.2, dash: [5, 4]))
                        .foregroundStyle(BulkheadPalette.gaugeEmerald.opacity(colorScheme == .dark ? 0.72 : 0.65))
                        .annotation(position: .top, alignment: .leading) {
                            Text(String(format: "Goal %.1f", target))
                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(BulkheadPalette.gaugeEmerald)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(canvasBackground.opacity(0.85), in: Capsule())
                        }
                }
            }

            ForEach(points) { point in
                AreaMark(
                    x: .value("Date", point.date),
                    yStart: .value("Floor", floor),
                    yEnd: .value(selectedMetric.fullTitle, point.rawValue)
                )
                .interpolationMethod(.linear)
                .foregroundStyle(
                    LinearGradient(
                        colors: [
                            measuredColor.opacity(colorScheme == .dark ? 0.09 : 0.07),
                            measuredColor.opacity(0.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

                LineMark(
                    x: .value("Date", point.date),
                    y: .value(selectedMetric.fullTitle, point.rawValue),
                    series: .value("Series", "Measured")
                )
                .interpolationMethod(.linear)
                .lineStyle(StrokeStyle(lineWidth: 2.0, lineCap: .round, lineJoin: .round))
                .foregroundStyle(measuredColor)

                if analysis.eligibleDayCount > 0 {
                    LineMark(
                        x: .value("Date", point.date),
                        y: .value("Trend", point.rollingAverage),
                        series: .value("Series", "Trend")
                    )
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: 2.3, lineCap: .round, dash: [3, 4.5]))
                    .foregroundStyle(trendTint)
                }
            }

            if showPointMarkers {
                ForEach(points) { point in
                    PointMark(
                        x: .value("Date", point.date),
                        y: .value(selectedMetric.fullTitle, point.rawValue)
                    )
                    .symbol(.circle)
                    .symbolSize(48)
                    .foregroundStyle(measuredColor)

                    PointMark(
                        x: .value("Date", point.date),
                        y: .value(selectedMetric.fullTitle, point.rawValue)
                    )
                    .symbol(.circle)
                    .symbolSize(16)
                    .foregroundStyle(canvasBackground)
                }

                if scrubbedPoint == nil, let latest = points.last {
                    PointMark(
                        x: .value("Date", latest.date),
                        y: .value(selectedMetric.fullTitle, latest.rawValue)
                    )
                    .symbol {
                        hollowMarker(isHighlighted: true)
                    }
                }
            }

            if analysis.isRobustMode {
                ForEach(points) { point in
                    if let info = point.outlier, info.isFlagged {
                        outlierMark(point, dip: info.kind == .dip)
                    }
                }
            }

            if let sel = scrubbedPoint {
                RuleMark(x: .value("Selected", sel.date))
                    .lineStyle(StrokeStyle(lineWidth: 1.2, dash: [3, 3]))
                    .foregroundStyle(Color.primary.opacity(0.35))

                if analysis.eligibleDayCount > 0 {
                    PointMark(
                        x: .value("Date", sel.date),
                        y: .value("Trend", sel.rollingAverage)
                    )
                    .symbolSize(44)
                    .foregroundStyle(trendTint)
                }

                if sel.outlier?.isFlagged != true {
                    PointMark(
                        x: .value("Date", sel.date),
                        y: .value(selectedMetric.fullTitle, sel.rawValue)
                    )
                    .symbol {
                        hollowMarker(isHighlighted: true)
                    }
                }
            }
        }
        .chartYScale(domain: domain)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 5)) { value in
                AxisValueLabel {
                    if let dt = value.as(Date.self) {
                        Text(Self.axisLabel(for: dt, range: currentWindow.range, points: points))
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6))
                    .foregroundStyle(Color.primary.opacity(0.08))
                AxisValueLabel {
                    if let val = value.as(Double.self) {
                        Text(selectedMetric.formattedNumber(val))
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .chartXSelection(value: $rawSelectionDate)
        .frame(height: 224)
    }

    @ChartContentBuilder
    private func outlierMark(_ point: MetricTrendPoint, dip: Bool) -> some ChartContent {
        let tint = dip ? Color.cyan : BulkheadPalette.marineBrass
        if analysis.eligibleDayCount > 0 {
            RuleMark(x: .value("Date", point.date),
                     yStart: .value("Trend", point.rollingAverage),
                     yEnd: .value("Measured", point.rawValue))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                .foregroundStyle(tint.opacity(0.55))
        }
        PointMark(x: .value("Date", point.date), y: .value(dip ? "Dip" : "Spike", point.rawValue))
            .symbol {
                if dip {
                    Circle().fill(canvasBackground).stroke(tint, lineWidth: 2.2)
                        .frame(width: 10, height: 10)
                } else {
                    Rectangle().fill(canvasBackground).stroke(tint, lineWidth: 2.2)
                        .frame(width: 9, height: 9)
                        .rotationEffect(.degrees(45))
                }
            }
    }

    @ViewBuilder
    private func hollowMarker(isHighlighted: Bool) -> some View {
        ZStack {
            if isHighlighted {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                measuredColor.opacity(colorScheme == .dark ? 0.36 : 0.24),
                                measuredColor.opacity(0.0)
                            ],
                            center: .center,
                            startRadius: 3,
                            endRadius: 12
                        )
                    )
                    .frame(width: 24, height: 24)
            }
            Circle()
                .fill(canvasBackground)
                .stroke(measuredColor, lineWidth: isHighlighted ? 2.4 : 1.9)
                .frame(width: isHighlighted ? 9.5 : 7.5, height: isHighlighted ? 9.5 : 7.5)
        }
    }

    private var emptyChartPlaceholder: some View {
        VStack(spacing: 8) {
            Image(systemName: selectedMetric.icon)
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(.tertiary)
            Text(emptyPlaceholderText)
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 204)
        .background(
            Color.primary.opacity(colorScheme == .dark ? 0.04 : 0.03),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
    }

    private var emptyPlaceholderText: String {
        if pageOffset > 0 {
            let span = Self.formatWindowSpan(start: currentWindow.startDate, end: currentWindow.endDate)
            if currentWindow.points.count == 1 {
                return "Only 1 reading in \(span) — needs 2 to plot"
            }
            return "No readings in \(span)"
        }
        if currentWindow.range == .goal {
            return "Log at least 2 days since your goal start date"
        }
        return "Log at least 2 days of \(selectedMetric.lowercaseLabel) to plot"
    }

    private var legendRow: some View {
        HStack(spacing: 14) {
            HStack(spacing: 6) {
                ZStack {
                    Rectangle()
                        .fill(measuredColor)
                        .frame(width: 14, height: 2)
                    Circle()
                        .fill(canvasBackground)
                        .stroke(measuredColor, lineWidth: 1.8)
                        .frame(width: 6.5, height: 6.5)
                }

                Text("Measured")
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
            }

            if analysis.eligibleDayCount > 0 {
                HStack(spacing: 6) {
                    HStack(spacing: 2) {
                        Capsule().fill(trendTint).frame(width: 4, height: 2)
                        Capsule().fill(trendTint).frame(width: 4, height: 2)
                        Capsule().fill(trendTint).frame(width: 4, height: 2)
                    }

                    Text("\(currentWindow.smoothingDays)D \(analysis.isRobustMode ? "robust" : "trend")")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            if currentWindow.isDownsampled {
                Text(analysis.isRobustMode ? "Sampled" : "Averaged")
                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.tertiary)
            }

            let enabled = engine.outlierSettings.isEnabled
            Button {
                engine.setRobustTrendsEnabled(!enabled)
            } label: {
                Text("Robust")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(enabled ? trendTint : Color.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background((enabled ? trendTint : Color.secondary).opacity(enabled ? 0.16 : 0.08), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityValue(enabled ? "On" : "Off")
            .accessibilityAddTraits(.isToggle)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    // MARK: - Range & Paging Bar

    private var rangeAndPagingBar: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    pageOffset += 1
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.glass)
                .glassEffectID("page-back", in: glassNS)
                .disabled(!currentWindow.canPageBackward)
                .opacity(currentWindow.canPageBackward ? 1.0 : 0.35)
                .accessibilityLabel("Previous range")

                HStack(spacing: 2) {
                    ForEach(visibleRanges) { range in
                        let isSelected = range == currentWindow.range
                        Button {
                            selectedRange = range
                        } label: {
                            Text(range.rawValue)
                                .font(.system(size: 12.5, weight: isSelected ? .bold : .medium, design: .rounded))
                                .foregroundStyle(
                                    isSelected
                                        ? (range == .goal ? BulkheadPalette.gaugeEmerald : .primary)
                                        : .secondary
                                )
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background {
                                    if isSelected {
                                        Capsule()
                                            .fill(
                                                range == .goal
                                                    ? BulkheadPalette.gaugeEmerald.opacity(colorScheme == .dark ? 0.22 : 0.14)
                                                    : Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.11)
                                            )
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .padding(3)
                .glassEffect(.regular, in: .capsule)
                .glassEffectID("range-segment", in: glassNS)
                .animation(.snappy(duration: 0.2), value: selectedRange)

                Button {
                    pageOffset = max(0, pageOffset - 1)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.glass)
                .glassEffectID("page-forward", in: glassNS)
                .disabled(!currentWindow.canPageForward)
                .opacity(currentWindow.canPageForward ? 1.0 : 0.35)
                .accessibilityLabel("Next range")
            }
        }
    }

    // MARK: - Compact Icon-Driven Goal Card

    @ViewBuilder
    private var goalProgressSection: some View {
        if let gp = goalProgress {
            let tint: Color = switch gp.resolvedPhase {
            case .cutting: BulkheadPalette.gaugeEmerald
            case .bulking: Color(red: 0.28, green: 0.56, blue: 0.94)
            case .maintenance: BulkheadPalette.marineBrass
            }

            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        Image(systemName: gp.resolvedPhase.symbolName)
                            .font(.system(size: 10.5, weight: .bold))
                        Text(gp.resolvedPhase.label)
                            .font(.system(size: 12, weight: .bold, design: .rounded))
                    }
                    .foregroundStyle(tint)
                    .padding(.horizontal, 8.5)
                    .padding(.vertical, 4)
                    .background(tint.opacity(colorScheme == .dark ? 0.18 : 0.12), in: Capsule())

                    HStack(spacing: 4) {
                        Image(systemName: "calendar")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(Self.dayMonthFormatter.string(from: gp.goal.startDate))
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                    }
                    .foregroundStyle(.secondary)

                    Spacer()

                    Button {
                        showGoalEditor = true
                    } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 26, height: 26)
                            .background(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Edit Goal")
                }

                // Visual flow: Start -> Delta -> Target
                HStack(spacing: 8) {
                    Text(String(format: "%.1f", gp.startWeightKg))
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)

                    Image(systemName: "arrow.right")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.tertiary)

                    Text(ChartMetric.weight.formattedSignedDelta(gp.changeSinceStartKg))
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.primary)

                    Spacer()

                    HStack(spacing: 4) {
                        Image(systemName: "target")
                            .font(.system(size: 11.5, weight: .bold))
                        Text(String(format: "%.1f kg", gp.goal.targetWeightKg))
                            .font(.system(size: 15.5, weight: .bold, design: .rounded))
                            .monospacedDigit()
                    }
                    .foregroundStyle(tint)
                }

                if let frac = gp.progressFraction {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08))
                            Capsule()
                                .fill(tint)
                                .frame(width: max(8, geo.size.width * frac))
                        }
                    }
                    .frame(height: 6)

                    HStack {
                        if gp.isGoalReached {
                            Label("Reached", systemImage: "checkmark.circle.fill")
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .foregroundStyle(BulkheadPalette.gaugeEmerald)
                        } else {
                            Text("\(Int((frac * 100).rounded()))% · \(String(format: "%.1f kg left", abs(gp.remainingKg)))")
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        if let eta = gp.estimatedCompletionDate {
                            HStack(spacing: 4) {
                                Image(systemName: "flag.checkered")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text(Self.dayMonthFormatter.string(from: eta))
                                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                            }
                            .foregroundStyle(tint)
                        }
                    }
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: gp.isWithinMaintenanceBand ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(gp.isWithinMaintenanceBand ? BulkheadPalette.gaugeEmerald : BulkheadPalette.marineBrass)
                        Text(
                            gp.isWithinMaintenanceBand
                                ? String(format: "Within ±%.1f kg", gp.goal.maintenanceBandKg)
                                : String(format: "%+.1f kg vs ±%.1f kg", -gp.remainingKg, gp.goal.maintenanceBandKg)
                        )
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(15)
            .glassEffect(.regular.tint(tint.opacity(0.06)), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        } else {
            Button {
                showGoalEditor = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "target")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(BulkheadPalette.gaugeEmerald)
                    Text("Set Weight Goal")
                        .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(
                    Color.primary.opacity(colorScheme == .dark ? 0.055 : 0.04),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Weekly Pace (Smoothed 21–28d Momentum + Pixel-Aligned SwiftUI Grid)

    private var weeklyPaceSection: some View {
        let weeks = analysis.weeklyAverages
        let displayedWeeks = showAllWeeks ? weeks : Array(weeks.prefix(6))

        return VStack(alignment: .leading, spacing: 10) {
            Text("Weekly Pace")
                .font(.system(size: 19, weight: .bold, design: .rounded))
                .foregroundStyle(.primary)

            VStack(spacing: 0) {
                if let mom = analysis.momentum {
                    momentumHeader(mom)
                        .padding(.bottom, displayedWeeks.isEmpty ? 0 : 12)

                    if !displayedWeeks.isEmpty {
                        Divider()
                            .opacity(0.45)
                            .padding(.bottom, 10)
                    }
                }

                if !displayedWeeks.isEmpty {
                    Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 0) {
                        GridRow {
                            Text("Week")
                                .gridColumnAlignment(.leading)
                            Text("Days")
                                .gridColumnAlignment(.trailing)
                            Text(analysis.isRobustMode ? "Typical" : "Avg")
                                .gridColumnAlignment(.trailing)
                            Text("WoW")
                                .gridColumnAlignment(.trailing)
                        }
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(.tertiary)
                        .padding(.bottom, 6)

                        ForEach(Array(displayedWeeks.enumerated()), id: \.element.id) { idx, wk in
                            if idx > 0 {
                                Divider()
                                    .opacity(0.35)
                                    .gridCellUnsizedAxes(.horizontal)
                            }

                            GridRow(alignment: .center) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(wk.isCurrentWeek ? "This week" : Self.formatWeekSpan(start: wk.weekStart, end: wk.weekEnd))
                                        .font(.system(size: 13.5, weight: wk.isCurrentWeek ? .semibold : .medium, design: .rounded))
                                        .foregroundStyle(wk.isCurrentWeek ? .primary : .secondary)
                                        .lineLimit(1)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    if wk.outlierCount > 0 {
                                        let dips = wk.dipCount == wk.outlierCount
                                        let label = dips ? "dip" : wk.spikeCount == wk.outlierCount ? "spike" : "outlier"
                                        Text("\(wk.outlierCount) \(label)\(wk.outlierCount == 1 ? "" : "s")")
                                            .font(.caption2)
                                            .foregroundStyle(dips ? Color.cyan : BulkheadPalette.marineBrass)
                                    }
                                }

                                Text("\(wk.dayCount)/7")
                                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(wk.isLowConfidence ? BulkheadPalette.marineBrass : .secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(
                                        (wk.isLowConfidence ? BulkheadPalette.marineBrass : Color.primary)
                                            .opacity(colorScheme == .dark ? 0.13 : 0.07),
                                        in: Capsule()
                                    )

                                VStack(alignment: .trailing, spacing: 1) {
                                    Text(
                                        !wk.hasEligibleData ? "—" : selectedMetric == .weight
                                            ? selectedMetric.weeklyNumber(wk.meanValue)
                                            : selectedMetric.formattedValue(wk.meanValue)
                                    )
                                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(.primary)
                                    if !wk.hasEligibleData || wk.hasRobustDivergence(for: selectedMetric) {
                                        Text("raw \(selectedMetric.weeklyNumber(wk.rawMeanValue))")
                                            .font(.system(size: 10, design: .rounded))
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                    }
                                }

                                if let delta = wk.deltaFromPreviousWeek {
                                    VStack(alignment: .trailing, spacing: 1) {
                                        Text(selectedMetric.formattedSignedDelta(delta))
                                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                                            .monospacedDigit()
                                            .foregroundStyle(deltaColor(for: delta))
                                        if let pct = wk.percentDeltaFromPreviousWeek, selectedMetric == .weight {
                                            Text(String(format: "%+.1f%%", pct == 0 ? 0.0 : pct))
                                                .font(.system(size: 10, weight: .medium, design: .rounded))
                                                .monospacedDigit()
                                                .foregroundStyle(.tertiary)
                                        }
                                    }
                                } else {
                                    Text("—")
                                        .font(.system(size: 13, weight: .medium, design: .rounded))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .padding(.vertical, 8)
                        }
                    }

                    if weeks.count > 6 {
                        Button {
                            withAnimation(.snappy(duration: 0.25)) {
                                showAllWeeks.toggle()
                            }
                        } label: {
                            Text(showAllWeeks ? "Show fewer" : "All \(weeks.count) weeks")
                                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                                .foregroundStyle(trendTint)
                                .frame(maxWidth: .infinity)
                                .padding(.top, 8)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(16)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }

    private func weeklyRhythmCard(_ rhythm: PersonalWeeklyRhythm) -> some View {
        let peak = rhythm.peakDay
        let trough = rhythm.troughDay
        let limit = max(peak.medianOffset, -trough.medianOffset)
        let offset = selectedMetric.formattedSignedDelta(peak.medianOffset)
        let spread = selectedMetric.formattedSignedDelta(rhythm.amplitude)
        return VStack(alignment: .leading, spacing: 10) {
            Text("Personal Weekly Rhythm")
                .font(.system(size: 19, weight: .bold, design: .rounded))
            VStack(spacing: 12) {
                HStack(spacing: 2) {
                    ForEach(rhythm.days) { day in
                        let height = 30 * day.medianOffset / limit
                        VStack(spacing: 5) {
                            Text(String(format: "%+.2f", day.medianOffset))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            ZStack {
                                Divider()
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(height < 0 ? Color.cyan : trendTint)
                                    .frame(width: 14, height: abs(height))
                                    .offset(y: -height / 2)
                            }
                            .frame(height: 60)
                            Text(day.shortLabel)
                        }
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .combine)
                        .accessibilityValue("\(day.sampleCount) days")
                    }
                }
                .font(.system(size: 11, weight: .medium, design: .rounded))
                Text("\(peak.shortLabel) \(offset) vs trend (\(spread) vs \(trough.shortLabel))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .padding(16)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }

    private func momentumHeader(_ mom: MetricMomentum) -> some View {
        let rateTint = deltaColor(for: mom.ratePerWeek)
        let stateTint: Color = switch mom.state {
        case .accelerating: BulkheadPalette.gaugeEmerald
        case .steadyPace: trendTint
        case .slowing, .plateau: BulkheadPalette.marineBrass
        case .reversing: .secondary
        }

        return HStack(alignment: .center, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(selectedMetric.formattedWeeklyRate(mom.ratePerWeek))
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(rateTint)

                if let pct = mom.percentPerWeek {
                    Text(String(format: "%+.1f%%", pct == 0 ? 0.0 : pct))
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 6)

            HStack(spacing: 4) {
                Image(systemName: mom.state.symbolName)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(mom.state.label)
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
            }
            .foregroundStyle(stateTint)
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(stateTint.opacity(colorScheme == .dark ? 0.16 : 0.11), in: Capsule())
        }
    }

    private func deltaColor(for delta: Double) -> Color {
        if selectedMetric == .weight, let gp = goalProgress {
            if let aligned = gp.goal.isAligned(deltaKg: delta, resolvedPhase: gp.resolvedPhase, deadband: 0.05) {
                return aligned ? BulkheadPalette.gaugeEmerald : BulkheadPalette.marineBrass
            }
        }
        return .primary
    }

    // MARK: - Pixel-Aligned Trends Analysis Card

    private var trendsAnalysisSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Trends Analysis")
                .font(.system(size: 19, weight: .bold, design: .rounded))
                .foregroundStyle(.primary)

            VStack(spacing: 0) {
                HStack(alignment: .center, spacing: 0) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Trend")
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)

                        Text(
                            analysis.latestEligiblePoint.map { selectedMetric.formattedValue($0.rollingAverage) } ?? "—"
                        )
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .contentTransition(.numericText())
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Rectangle()
                        .fill(Color.primary.opacity(0.10))
                        .frame(width: 1, height: 38)
                        .padding(.horizontal, 12)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("30D Projection")
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)

                        Text(
                            analysis.projected30DayValue.map { selectedMetric.formattedValue($0) } ?? "—"
                        )
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .contentTransition(.numericText())
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.bottom, 14)

                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 0) {
                    GridRow {
                        Text("Period")
                            .gridColumnAlignment(.leading)
                        Text("Change")
                            .gridColumnAlignment(.leading)
                        Text("Pace")
                            .gridColumnAlignment(.trailing)
                        Text("Trend")
                            .gridColumnAlignment(.trailing)
                    }
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.tertiary)
                    .padding(.bottom, 6)

                    ForEach(Array(analysis.periods.enumerated()), id: \.element.id) { index, row in
                        if index > 0 {
                            Divider()
                                .opacity(0.35)
                                .gridCellUnsizedAxes(.horizontal)
                        }

                        GridRow(alignment: .center) {
                            Text(row.label)
                                .font(.system(size: 13.5, weight: .medium, design: .rounded))
                                .foregroundStyle(.secondary)

                            HStack(spacing: 5) {
                                if let delta = row.delta, let dir = row.direction {
                                    Image(systemName: dir.symbolName)
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(periodRowTint(delta: delta))

                                    Text(selectedMetric.formattedSignedDelta(delta))
                                        .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                                        .monospacedDigit()
                                        .foregroundStyle(.primary)
                                } else {
                                    Text("—")
                                        .font(.system(size: 13.5, weight: .medium, design: .rounded))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            if let rate = row.weeklyRate {
                                Text(compactRateString(rate))
                                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("—")
                                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                                    .foregroundStyle(.tertiary)
                            }

                            TrendSparkline(points: row.sparklinePoints, tint: trendTint, isDark: colorScheme == .dark)
                                .equatable()
                                .frame(width: 96, height: 22)
                        }
                        .padding(.vertical, 8)
                    }
                }
            }
            .padding(16)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }

    private func periodRowTint(delta: Double) -> Color {
        if selectedMetric == .weight, let gp = goalProgress {
            if let aligned = gp.goal.isAligned(deltaKg: delta, resolvedPhase: gp.resolvedPhase, deadband: 0.05) {
                return aligned ? BulkheadPalette.gaugeEmerald : BulkheadPalette.marineBrass
            }
        }
        return .secondary
    }

    private func compactRateString(_ ratePerWeek: Double) -> String {
        let rounded = (ratePerWeek * 10.0).rounded() / 10.0
        let clean = rounded == 0 ? 0.0 : rounded
        let num = clean == 0 ? "0.0" : String(format: "%+.1f", clean)
        return "\(num)/wk"
    }

    // MARK: - Recorded Logs Section

    private var recordedLogsSection: some View {
        let visibleLogs = Array(filteredLogs.prefix(30))

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Recorded Logs")
                    .font(.system(size: 19, weight: .bold, design: .rounded))
                    .foregroundStyle(.primary)

                Spacer()

                if !monthBuckets.isEmpty {
                    Menu {
                        Button {
                            selectedMonthKey = nil
                        } label: {
                            if selectedMonthKey == nil {
                                Label("All", systemImage: "checkmark")
                            } else {
                                Text("All")
                            }
                        }

                        ForEach(monthBuckets, id: \.key) { bucket in
                            Button {
                                selectedMonthKey = bucket.key
                            } label: {
                                if selectedMonthKey == bucket.key {
                                    Label(bucket.label, systemImage: "checkmark")
                                } else {
                                    Text(bucket.label)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(selectedMonthLabel)
                                .font(.system(size: 14, weight: .semibold, design: .rounded))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                }
            }

            Button {
                showLogSheet = true
            } label: {
                HStack {
                    Text("Log \(selectedMetric.lowercaseLabel)")
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)

                    Spacer()

                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.primary)
                        .frame(width: 28, height: 28)
                        .background(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08), in: Circle())
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 13)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(
                            Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.18),
                            style: StrokeStyle(lineWidth: 1, dash: [4, 4])
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)

            if visibleLogs.isEmpty {
                Text("No \(selectedMetric.lowercaseLabel) entries in this filter")
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 14)
            } else {
                LazyVStack(spacing: 8) {
                    ForEach(visibleLogs, id: \.entry.id) { item in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(
                                    selectedMetric == .weight
                                        ? String(format: "%.2f kg", item.value)
                                        : selectedMetric.formattedValue(item.value)
                                )
                                .font(.system(size: 17, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.primary)

                                Text(Self.formatLogTimestamp(item.entry.date))
                                    .font(.system(size: 12.5, weight: .medium, design: .rounded))
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            HStack(spacing: 5) {
                                Image(systemName: "heart.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.pink)
                                Text(item.entry.sourceName)
                                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(
                                Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06),
                                in: Capsule()
                            )
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)
                        .background(
                            Color.primary.opacity(colorScheme == .dark ? 0.065 : 0.045),
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                        )
                    }
                }

                if filteredLogs.count > 30 {
                    Text("Showing latest 30 of \(filteredLogs.count) logs")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 2)
                }
            }
        }
    }

    // MARK: - Formatting Helpers

    private static let monthFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "MMM yyyy"
        return fmt
    }()

    private static let heroDateFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "d MMM yyyy"
        return fmt
    }()

    private static let logTimestampFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "d MMM yyyy · HH:mm"
        return fmt
    }()

    private static let dayMonthFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "d MMM"
        return fmt
    }()

    private static let monthShortFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "MMM"
        return fmt
    }()

    private static let monthYearShortFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "MMM ''yy"
        return fmt
    }()

    private static let yearFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy"
        return fmt
    }()

    private static func formatHeroDate(_ date: Date) -> String {
        heroDateFormatter.string(from: date)
    }

    private static func formatLogTimestamp(_ date: Date) -> String {
        logTimestampFormatter.string(from: date)
    }

    private static func formatWindowSpan(start: Date, end: Date) -> String {
        let cal = Calendar.current
        let sameYear = cal.component(.year, from: start) == cal.component(.year, from: end)
        let fmt = sameYear ? dayMonthFormatter : monthYearShortFormatter
        return "\(fmt.string(from: start)) – \(fmt.string(from: end))"
    }

    private static func formatWeekSpan(start: Date, end: Date) -> String {
        "\(dayMonthFormatter.string(from: start))–\(dayMonthFormatter.string(from: end))"
    }

    private static func axisLabel(for date: Date, range: TrendWindowRange, points: [MetricTrendPoint]) -> String {
        switch range {
        case .thirtyDays, .threeMonths, .sixMonths:
            return dayMonthFormatter.string(from: date)
        case .oneYear:
            return monthShortFormatter.string(from: date)
        case .goal:
            let spanDays: Double
            if let first = points.first?.date, let last = points.last?.date {
                spanDays = last.timeIntervalSince(first) / 86_400.0
            } else {
                spanDays = 0
            }
            return (spanDays > 200 ? monthShortFormatter : dayMonthFormatter).string(from: date)
        case .all:
            let spanDays: Double
            if let first = points.first?.date, let last = points.last?.date {
                spanDays = last.timeIntervalSince(first) / 86_400.0
            } else {
                spanDays = 0
            }
            return (spanDays > 400 ? yearFormatter : monthYearShortFormatter).string(from: date)
        }
    }
}

// MARK: - Lightweight Pure-Canvas Period Sparkline (Zero Swift Charts Overhead)

private struct TrendSparkline: View, Equatable {
    let points: [MetricTrendPoint]
    let tint: Color
    let isDark: Bool

    var body: some View {
        if points.count >= 2 {
            Canvas { ctx, size in
                guard size.width > 1, size.height > 1 else { return }
                var lo = points[0].rollingAverage
                var hi = lo
                for pt in points {
                    let v = pt.rollingAverage
                    if v < lo { lo = v }
                    if v > hi { hi = v }
                }
                let span = max(hi - lo, 0.2)
                let pad = span * 0.18
                let minVal = lo - pad
                let yRange = max((hi + pad) - minVal, 1e-6)

                let t0 = points[0].date.timeIntervalSinceReferenceDate
                let tSpan = max(points[points.count - 1].date.timeIntervalSinceReferenceDate - t0, 1.0)
                let insetY: CGFloat = 2
                let drawH = max(1, size.height - insetY * 2)

                var coords: [CGPoint] = []
                coords.reserveCapacity(points.count)
                for pt in points {
                    let x = size.width * CGFloat((pt.date.timeIntervalSinceReferenceDate - t0) / tSpan)
                    let norm = CGFloat((pt.rollingAverage - minVal) / yRange)
                    let y = insetY + drawH * (1.0 - norm)
                    coords.append(CGPoint(x: x, y: y))
                }

                var strokePath = Path()
                strokePath.move(to: coords[0])
                if coords.count == 2 {
                    strokePath.addLine(to: coords[1])
                } else {
                    for i in 1..<coords.count {
                        let prev = coords[i - 1]
                        let curr = coords[i]
                        let mid = CGPoint(x: (prev.x + curr.x) * 0.5, y: (prev.y + curr.y) * 0.5)
                        if i == 1 {
                            strokePath.addLine(to: mid)
                        } else {
                            strokePath.addQuadCurve(to: mid, control: prev)
                        }
                    }
                    strokePath.addLine(to: coords[coords.count - 1])
                }

                var areaPath = strokePath
                areaPath.addLine(to: CGPoint(x: coords[coords.count - 1].x, y: size.height))
                areaPath.addLine(to: CGPoint(x: coords[0].x, y: size.height))
                areaPath.closeSubpath()

                let areaGradient = Gradient(colors: [
                    tint.opacity(isDark ? 0.24 : 0.16),
                    tint.opacity(0.0)
                ])
                ctx.fill(
                    areaPath,
                    with: .linearGradient(
                        areaGradient,
                        startPoint: CGPoint(x: 0, y: 0),
                        endPoint: CGPoint(x: 0, y: size.height)
                    )
                )
                ctx.stroke(
                    strokePath,
                    with: .color(tint.opacity(isDark ? 0.85 : 0.78)),
                    style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round)
                )
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        } else {
            Rectangle()
                .fill(Color.primary.opacity(0.10))
                .frame(height: 1)
                .padding(.vertical, 10)
                .accessibilityHidden(true)
        }
    }
}
