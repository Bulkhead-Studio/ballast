// ScaleDashboard.swift — Native iOS 26/27 3-tab Liquid Glass root (Scale · Trends · History) + Iconic Hero Dial & Compact Glance Strip.
// INVARIANT: Zero duplicate chart UI on Scale tab (BPINP); Liquid Glass stays on hero dial, glance strip, bottom TabView, and floating chrome.
// WHY: Gives Scale an unobstructed hardware readout with a 1-tap glance bridge to Trends, plus haptic & crisp native tab transitions.

import BulkheadSignals
import BulkheadUI
import SwiftUI

enum ScaleTab: String, Hashable {
    case scale
    case trends
    case history
}

struct OutlierPillSnapshot {
    let date: Date
    let info: PointOutlierInfo
    let version: Int
    let expires: Date
    let midnight: Date

    init?(analysis: MetricTrendAnalysis, version: Int, calendar: Calendar = .current) {
        guard let date = analysis.latestRawDate, let info = analysis.latestOutlier,
              let midnight = calendar.dateInterval(of: .day, for: date)?.end else { return nil }
        self.date = date
        self.info = info
        self.version = version
        self.expires = date.addingTimeInterval(30 * 60)
        self.midnight = midnight
    }

    func isCurrent(version: Int, latestSyncedAt: Date?) -> Bool {
        self.version == version && date >= (latestSyncedAt ?? .distantPast)
    }
}

extension PointOutlierInfo {
    var pillStatus: String {
        if confirmation == .manualOutlier { return "Marked outlier · Damped" }
        let delta = ChartMetric.weight.formattedSignedDelta(residual)
        let suffix = dampingWeight < 0.99 ? "· Damped" : "vs trend"
        return "\(delta) \(kind == .dip ? "dip" : "spike") \(suffix)"
    }
}

struct ScaleDashboard: View {
    @Environment(ScaleEngine.self) private var engine
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var glassNS

    let embedded: Bool
    let openAppSettings: (() -> Void)?
    let close: (() -> Void)?
    @State private var returnToSettings = false
    @State private var navigation: ScaleNavigation
    @State private var showLogSheet = false
    @State private var showSettings = false
    @State private var showHeldSheet = false
    init(initialTab: ScaleTab, embedded: Bool, openAppSettings: (() -> Void)?, close: (() -> Void)?) {
        _navigation = State(initialValue: ScaleNavigation(selectedTab: initialTab))
        self.embedded = embedded
        self.openAppSettings = openAppSettings
        self.close = close
    }

    @State private var cachedWeightAnalysis: MetricTrendAnalysis = BodyMeasurementTrendEngine.analyze([], metric: .weight)
    @State private var cachedPill: OutlierPillSnapshot?
    @State private var cachedGoalProgress: GoalProgressSummary?
    @State private var cachedSparklineValues: [Double] = []
    @State private var hasLoadedSummary = false

    private var activeWeightAnalysis: MetricTrendAnalysis {
        hasLoadedSummary ? cachedWeightAnalysis : engine.trendAnalysis(for: .weight)
    }

    private var activeGoalProgress: GoalProgressSummary? {
        hasLoadedSummary ? cachedGoalProgress : WeightGoalEngine.evaluate(goal: engine.weightGoal, analysis: activeWeightAnalysis)
    }

    private var activePill: OutlierPillSnapshot? {
        hasLoadedSummary ? cachedPill : OutlierPillSnapshot(analysis: activeWeightAnalysis, version: engine.archiveVersion)
    }

    private var activeSparklineValues: [Double] {
        if hasLoadedSummary { return cachedSparklineValues }
        let analysis = activeWeightAnalysis
        return analysis.eligibleDayCount >= 2 ? analysis.window(for: .thirtyDays).points.map(\.rollingAverage) : []
    }

    private func refreshWeightSummary() {
        let analysis = engine.trendAnalysis(for: .weight)
        cachedWeightAnalysis = analysis
        cachedPill = OutlierPillSnapshot(analysis: analysis, version: engine.archiveVersion)
        cachedGoalProgress = WeightGoalEngine.evaluate(goal: engine.weightGoal, analysis: analysis)
        cachedSparklineValues = analysis.eligibleDayCount >= 2
            ? analysis.window(for: .thirtyDays).points.map(\.rollingAverage) : []
        hasLoadedSummary = true
    }

    private var displayedWeight: Double? {
        engine.liveWeightKg ?? engine.latestWeighIn?.weightKg
    }

    private var displayedBodyFat: Double? {
        if engine.phase == .measuring, let w = engine.liveWeightKg {
            return BodyComposition.compute(weightKg: w, impedanceOhm: engine.liveImpedanceOhm, profile: engine.profile).bodyFatPercent
        }
        return engine.latestWeighIn?.bodyFatPercent
    }

    private var displayedLeanMass: Double? {
        if engine.phase == .measuring, let w = engine.liveWeightKg {
            return BodyComposition.compute(weightKg: w, impedanceOhm: engine.liveImpedanceOhm, profile: engine.profile).leanBodyMassKg
        }
        return engine.latestWeighIn?.leanMassKg
    }

    private var displayedWaist: Double? {
        engine.latestWeighIn?.waistCm ?? engine.latestWaistEntry?.waistCm
    }

    private var displayedBMI: Double? {
        if engine.phase == .measuring, let w = engine.liveWeightKg {
            return BodyComposition.compute(weightKg: w, impedanceOhm: engine.liveImpedanceOhm, profile: engine.profile).bmi
        }
        return engine.latestWeighIn?.bmi
    }

    private var displayedDateLabel: String? {
        if engine.phase == .measuring { return nil }
        return engine.latestWeighIn.map { Self.formatCalmTimestamp($0.date) }
    }

    private var accentColor: Color {
        switch engine.phase {
        case .synced: return BulkheadPalette.gaugeEmerald
        case .measuring, .connecting: return .cyan
        case .pairing: return .blue
        case .armed: return BulkheadPalette.gaugeEmerald
        case .heldForReview, .syncFailed, .bluetoothOff, .unauthorized: return BulkheadPalette.marineBrass
        case .unpaired: return BulkheadPalette.hullSteel
        }
    }

    private var statusIcon: String {
        switch engine.phase {
        case .armed: return "bolt.horizontal.circle.fill"
        case .connecting, .measuring: return "dot.radiowaves.left.and.right"
        case .synced: return "checkmark.circle.fill"
        case .heldForReview: return "exclamationmark.shield.fill"
        case .syncFailed: return "exclamationmark.triangle.fill"
        case .pairing: return "antenna.radiowaves.left.and.right"
        case .bluetoothOff: return "bolt.slash.fill"
        case .unauthorized: return "hand.raised.fill"
        case .unpaired: return "scalemass"
        }
    }

    private var statusLabel: String {
        switch engine.phase {
        case .armed: return "Armed"
        case .connecting: return "Linking"
        case .measuring: return "Live"
        case .synced: return "Synced"
        case .heldForReview: return "Held"
        case .syncFailed: return "Health Err"
        case .pairing: return "Step On"
        case .bluetoothOff: return "BT Off"
        case .unauthorized: return "No BT"
        case .unpaired: return "Ready"
        }
    }

    @ViewBuilder private func page(_ tab: ScaleTab) -> some View {
        switch tab {
        case .scale: scaleTabView
        case .trends:
            MetricTrendsSheet(initialMetric: navigation.trendsMetric, isEmbeddedTab: true,
                              hideNavigationChrome: embedded,
                              externalMetricSelection: $navigation.trendsMetric,
                              onOpenSettings: { showSettings = true }, close: close)
        case .history:
            ScaleHistorySheet(isEmbeddedTab: true, hideNavigationChrome: embedded,
                              onOpenSettings: { showSettings = true }, close: close)
        }
    }

    var body: some View {
        Group {
            if embedded {
                // Unified Ballast Weight tab: single NavigationStack, top-right [+][Gear], segmented bar cleanly below nav bar.
                NavigationStack {
                    VStack(spacing: 0) {
                        Picker("Weight view", selection: $navigation.selectedTab) {
                            Text("Scale").tag(ScaleTab.scale)
                            Text("Trends").tag(ScaleTab.trends)
                            Text("History").tag(ScaleTab.history)
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal, 16)
                        .padding(.top, 6)
                        .padding(.bottom, 8)
                        .background(BallastTheme.canvas(for: colorScheme))

                        page(navigation.selectedTab)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .background(BallastTheme.canvas(for: colorScheme))
                    .navigationTitle("Weight")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItemGroup(placement: .topBarTrailing) {
                            Button("Log Measurement", systemImage: "plus") {
                                showLogSheet = true
                            }
                            .accessibilityLabel("Log Measurement")

                            Button("Settings", systemImage: "gearshape") {
                                if let openAppSettings {
                                    openAppSettings()
                                } else {
                                    showSettings = true
                                }
                            }
                            .accessibilityLabel("Settings")
                        }
                    }
                }
            } else {
                TabView(selection: $navigation.selectedTab) {
                    Tab("Scale", systemImage: "scalemass.fill", value: ScaleTab.scale) { page(.scale) }
                    Tab("Trends", systemImage: "chart.xyaxis.line", value: ScaleTab.trends) { page(.trends) }
                    Tab("History", systemImage: "clock.arrow.circlepath", value: ScaleTab.history) { page(.history) }
                        .badge(engine.heldWeighIns.count)
                }
            }
        }
        .tint(BulkheadPalette.gaugeEmerald)
        .onDisappear {
            if engine.phase == .pairing { engine.cancelPairing() }
        }
        .sensoryFeedback(.selection, trigger: navigation.selectedTab)
        .sensoryFeedback(.success, trigger: engine.syncCount)
        .sensoryFeedback(.warning, trigger: engine.holdCount)
        .sensoryFeedback(.impact(flexibility: .soft), trigger: engine.phase == .measuring)
        .sheet(isPresented: $showLogSheet) {
            LogMeasurementSheet()
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showSettings, onDismiss: {
            if returnToSettings {
                returnToSettings = false
                openAppSettings?()
            }
        }) {
            ScaleSettingsSheet(openAppSettings: openAppSettings == nil ? nil : {
                returnToSettings = true
                showSettings = false
            })
        }
        .sheet(isPresented: $showHeldSheet) {
            HeldWeighInsSheet()
        }
        .onChange(of: engine.pendingOpenHeldSheet) { _, shouldOpen in
            if shouldOpen {
                engine.pendingOpenHeldSheet = false
                if !engine.heldWeighIns.isEmpty {
                    showHeldSheet = true
                }
            }
        }
        .onAppear { refreshWeightSummary() }
        .onChange(of: engine.archiveVersion) { _, _ in
            refreshWeightSummary()
        }
        .onChange(of: engine.weightGoal) { _, _ in
            refreshWeightSummary()
        }
        .task {
            await engine.bootstrapOnActive()
            refreshWeightSummary()
            if engine.pendingOpenHeldSheet {
                engine.pendingOpenHeldSheet = false
                if !engine.heldWeighIns.isEmpty {
                    showHeldSheet = true
                }
            }
        }
    }

    // MARK: - Scale Tab (Clean Instrument + Compact Glance Strip)

    private var scaleTabView: some View {
        ZStack {
            ambientCanvas
                .ignoresSafeArea()

            VStack(spacing: 0) {
                if embedded {
                    embeddedStatusBar
                        .padding(.horizontal, 20)
                        .padding(.top, 4)
                } else {
                    topBar
                        .padding(.horizontal, 20)
                        .padding(.top, 8)
                }

                if let newestHeld = engine.heldWeighIns.first {
                    heldReviewPill(newest: newestHeld, count: engine.heldWeighIns.count)
                        .padding(.top, 10)
                        .transition(.move(edge: .top).combined(with: .opacity))
                } else if engine.phase != .measuring, let pill = activePill,
                          pill.isCurrent(version: engine.archiveVersion, latestSyncedAt: engine.latestSyncedAt) {
                    TimelineView(.explicit([pill.date, pill.expires, pill.midnight].sorted())) { context in
                        if context.date >= pill.date && context.date < pill.midnight {
                            outlierPill(date: pill.date, info: pill.info, recent: engine.phase == .synced || context.date < pill.expires)
                                .padding(.top, 10)
                        }
                    }
                }

                Spacer(minLength: 16)

                heroDial

                secondaryMetrics
                    .padding(.top, 26)

                Spacer(minLength: 16)

                if !engine.isPaired {
                    Text("Disconnect other scale apps before pairing. Your Apple Health history stays in place.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 12)
                    pairCTA
                        .padding(.horizontal, 24)
                        .padding(.bottom, 12)
                }

                if !engine.weighIns.isEmpty {
                    glanceStrip
                        .padding(.horizontal, 20)
                        .padding(.bottom, 16)
                }
            }
        }
        .animation(.spring(duration: 0.45, bounce: 0.22), value: engine.phase)
        .animation(.spring(duration: 0.35, bounce: 0.2), value: engine.heldWeighIns.count)
    }

    // MARK: - Ambient Refraction Backdrop (Zero-Blur RadialGradients for 120 Hz Compositing)

    private var ambientCanvas: some View {
        let topGlow = accentColor.opacity(colorScheme == .dark ? 0.16 : 0.10)
        let bottomGlow = BallastTheme.steelBlue(for: colorScheme).opacity(colorScheme == .dark ? 0.10 : 0.06)

        return ZStack {
            BallastTheme.canvas(for: colorScheme)

            RadialGradient(
                colors: [topGlow, topGlow.opacity(0.25), .clear],
                center: UnitPoint(x: 0.28, y: 0.22),
                startRadius: 10,
                endRadius: 260
            )

            RadialGradient(
                colors: [bottomGlow, bottomGlow.opacity(0.20), .clear],
                center: UnitPoint(x: 0.78, y: 0.78),
                startRadius: 10,
                endRadius: 240
            )
        }
        .animation(.easeInOut(duration: 0.6), value: accentColor)
    }

    private var embeddedStatusBar: some View {
        HStack {
            Button {
                showSettings = true
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: statusIcon)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(accentColor)
                        .symbolEffect(.pulse, isActive: engine.phase == .measuring || engine.phase == .pairing)

                    Text(statusLabel)
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)

                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .glassEffect(.regular.tint(accentColor.opacity(0.10)), in: .capsule)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Scale status \(statusLabel), open scale settings")

            Spacer()
        }
    }

    // MARK: - Floating Liquid Glass Chrome

    private var topBar: some View {
        GlassEffectContainer(spacing: BulkheadMetrics.glassGroupSpacing) {
            HStack(spacing: BulkheadMetrics.glassGroupSpacing) {
                if let close { CloseScaleButton(close: close) }
                HStack(spacing: 7) {
                    Image(systemName: statusIcon)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(accentColor)
                        .symbolEffect(.pulse, isActive: engine.phase == .measuring || engine.phase == .pairing)

                    Text(statusLabel)
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .glassEffect(.regular.tint(accentColor.opacity(0.12)), in: .capsule)
                .glassEffectID("status", in: glassNS)

                Spacer()

                Button {
                    showLogSheet = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 38, height: 38)
                }
                .buttonStyle(.glass)
                .glassEffectID("add", in: glassNS)
                .accessibilityLabel("Log Measurement")

                Button {
                    showSettings = true
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(width: 38, height: 38)

                        if engine.suggestedExternalCalibration != nil && !engine.profile.smartBodyFatEnabled {
                            Circle()
                                .fill(BulkheadPalette.gaugeEmerald)
                                .frame(width: 8, height: 8)
                                .offset(x: -5, y: 6)
                        }
                    }
                }
                .buttonStyle(.glass)
                .glassEffectID("settings", in: glassNS)
                .accessibilityLabel("Settings")
            }
        }
    }

    // MARK: - Iconic Hero Liquid Glass Weight Dial

    private var heroDial: some View {
        let weightAnalysis = activeWeightAnalysis
        let trendKg = weightAnalysis.eligibleDayCount >= 2 ? weightAnalysis.latestEligiblePoint?.rollingAverage : nil
        let direction = weightAnalysis.overallDirection

        return ZStack {
            Circle()
                .strokeBorder(accentColor.opacity(engine.phase == .measuring ? 0.50 : 0.16), lineWidth: 2)
                .frame(width: 248, height: 248)
                .scaleEffect(engine.phase == .measuring ? 1.035 : 1.0)

            VStack(spacing: 6) {
                if let weight = displayedWeight {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(weight, format: .number.precision(.fractionLength(2)))
                            .font(.system(size: 56, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.80)
                            .contentTransition(.numericText(value: weight))
                            .foregroundStyle(.primary)

                        Text("kg")
                            .font(.system(size: 18, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 18)

                    if engine.phase == .measuring {
                        Image(systemName: "waveform.path.ecg")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.cyan)
                            .symbolEffect(.variableColor.iterative)
                    } else {
                        HStack(spacing: 8) {
                            if let delta = engine.latestDeltaKg {
                                HStack(spacing: 2) {
                                    Image(systemName: delta <= 0 ? "arrow.down.right" : "arrow.up.right")
                                        .font(.system(size: 10.5, weight: .bold))
                                    Text(abs(delta), format: .number.precision(.fractionLength(2)))
                                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                                        .monospacedDigit()
                                }
                                .foregroundStyle(heroDeltaColor(for: delta))
                            }

                            if let label = displayedDateLabel {
                                Text(label)
                                    .font(.system(size: 12.5, weight: .medium, design: .rounded))
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if let trendKg {
                            let trendColor = ChartMetric.weight.trendLineColor(for: colorScheme)
                            HStack(spacing: 5) {
                                Image(systemName: direction.chartTrendSymbol)
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(trendColor)
                                Text("Trend \(ChartMetric.weight.formattedValue(trendKg))")
                                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(trendColor)
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 4.5)
                            .background(trendColor.opacity(colorScheme == .dark ? 0.15 : 0.10), in: Capsule())
                            .padding(.top, 4)
                        }
                    }
                } else if !engine.hasLoadedInitialArchive && engine.phase != .pairing {
                    ProgressView()
                        .controlSize(.large)
                        .tint(accentColor)
                } else {
                    Image(systemName: "scalemass.fill")
                        .font(.system(size: 48, weight: .light))
                        .foregroundStyle(accentColor)
                        .symbolEffect(.breathe, isActive: engine.phase == .pairing || engine.phase == .armed)
                }
            }
        }
        .frame(width: 266, height: 266)
        .glassEffect(.regular.tint(accentColor.opacity(0.08)).interactive(), in: .circle)
        .contentShape(Circle())
        .onTapGesture {
            if engine.phase != .pairing && engine.phase != .measuring && !engine.weighIns.isEmpty {
                navigation.showTrends(.weight)
            }
        }
        .accessibilityAddTraits(engine.weighIns.isEmpty ? [] : .isButton)
        .accessibilityHint(engine.weighIns.isEmpty ? "" : "Opens weight trends")
    }

    private func heroDeltaColor(for delta: Double) -> Color {
        if let gp = activeGoalProgress,
           let aligned = gp.goal.isAligned(deltaKg: delta, resolvedPhase: gp.resolvedPhase, deadband: 0.05) {
            return aligned ? BulkheadPalette.gaugeEmerald : .secondary
        }
        return .secondary
    }

    // MARK: - Compact Glance Strip (BPINP Replacement for Duplicate Home Chart)

    private var glanceStrip: some View {
        let trendTint = ChartMetric.weight.trendLineColor(for: colorScheme)
        let weightAnalysis = activeWeightAnalysis
        let sparklineValues = activeSparklineValues

        return Button {
            navigation.showTrends(.weight)
        } label: {
            HStack(spacing: 12) {
                // Left: Goal Progress or 30D Change
                if let gp = activeGoalProgress {
                    let phaseColor: Color = switch gp.resolvedPhase {
                    case .cutting: BulkheadPalette.gaugeEmerald
                    case .bulking: Color(red: 0.28, green: 0.56, blue: 0.94)
                    case .maintenance: BulkheadPalette.marineBrass
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 5) {
                            Image(systemName: "target")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(phaseColor)

                            if let frac = gp.progressFraction {
                                Text("\(Int((frac * 100).rounded()))%")
                                    .font(.system(size: 13.5, weight: .bold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(.primary)

                                Text(gp.isGoalReached ? "Reached" : String(format: "%.1f kg left", abs(gp.remainingKg)))
                                    .font(.system(size: 12, weight: .medium, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            } else {
                                Text(gp.isWithinMaintenanceBand ? "In Band" : String(format: "%+.1f kg", -gp.remainingKg))
                                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(gp.isWithinMaintenanceBand ? BulkheadPalette.gaugeEmerald : BulkheadPalette.marineBrass)
                            }
                        }

                        if let frac = gp.progressFraction {
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08))
                                    Capsule()
                                        .fill(phaseColor)
                                        .frame(width: max(6, geo.size.width * frac))
                                }
                            }
                            .frame(height: 4)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else if let delta30 = weightAnalysis.thirtyDayDelta?.delta {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("30D")
                            .font(.system(size: 10.5, weight: .bold, design: .rounded))
                            .foregroundStyle(.tertiary)
                        Text(ChartMetric.weight.formattedSignedDelta(delta30))
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                Rectangle()
                    .fill(Color.primary.opacity(0.10))
                    .frame(width: 1, height: 28)

                // Right: Smoothed Weekly Pace + Mini 30D Canvas Sparkline
                HStack(spacing: 10) {
                    if let mom = weightAnalysis.momentum {
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(ChartMetric.weight.formattedWeeklyRate(mom.ratePerWeek))
                                .font(.system(size: 13.5, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .foregroundStyle(.primary)
                            Text(mom.state.label)
                                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if sparklineValues.count >= 2 {
                        GlanceMiniSparkline(values: sparklineValues, tint: trendTint)
                            .equatable()
                            .frame(width: 48, height: 24)
                    }

                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityLabel("Open Weight Trends")
    }

    // MARK: - Unambiguous Secondary Metrics

    private var secondaryMetrics: some View {
        HStack(spacing: 28) {
            if let fat = displayedBodyFat {
                metricColumn(
                    icon: engine.profile.smartBodyFatEnabled ? "sparkles" : "percent",
                    label: "Body Fat",
                    value: String(format: "%.1f%%", fat),
                    tint: BulkheadPalette.marineBrass,
                    metric: .bodyFat
                )
            }

            if let lean = displayedLeanMass {
                metricColumn(
                    icon: "figure.strengthtraining.traditional",
                    label: "Lean Mass",
                    value: String(format: "%.1f kg", lean),
                    tint: BulkheadPalette.gaugeEmerald,
                    metric: .leanMass
                )
            } else if let bmi = displayedBMI {
                metricColumn(
                    icon: "figure.stand",
                    label: "BMI",
                    value: String(format: "%.1f", bmi),
                    tint: .cyan,
                    metric: .bmi
                )
            }

            if let waist = displayedWaist {
                metricColumn(
                    icon: "ruler",
                    label: "Waist",
                    value: String(format: "%.1f cm", waist),
                    tint: .indigo,
                    metric: .waist
                )
            }
        }
        .frame(minHeight: 42)
    }

    private func metricColumn(icon: String, label: String, value: String, tint: Color, metric: ChartMetric) -> some View {
        Button {
            navigation.showTrends(metric)
        } label: {
            VStack(spacing: 3) {
                HStack(spacing: 4) {
                    Image(systemName: icon)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(tint)
                    Text(label)
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                }
                Text(value)
                    .font(.system(size: 19, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(label) \(value), open trends")
    }

    // MARK: - Weigh-In Actions

    @ViewBuilder
    private func outlierPill(date: Date, info: PointOutlierInfo, recent: Bool) -> some View {
        if info.confirmation == .manualOutlier {
            trendAction(info.pillStatus, action: "Undo", tint: BulkheadPalette.marineBrass, date: date, value: nil)
        } else if info.isFlagged {
            let dip = info.kind == .dip
            trendAction(info.pillStatus, action: "Normal",
                        tint: dip ? .cyan : BulkheadPalette.marineBrass, date: date, value: .normal)
        } else if recent {
            if info.confirmation == .manualNormal {
                trendAction("Counted normal", action: "Auto", tint: .secondary, date: date, value: nil)
            } else {
                trendAction(nil, action: "Flag as outlier", tint: .secondary, date: date, value: .outlier)
            }
        }
    }

    private func trendAction(_ status: String?, action: String, tint: Color, date: Date,
                             value: OutlierOverride?) -> some View {
        Button {
            engine.setOutlierOverride(value, for: date)
        } label: {
            HStack(spacing: 9) {
                if let status {
                    Text(status).monospacedDigit()
                    Divider().frame(height: 13)
                }
                Text(action).foregroundStyle(tint).bold()
            }
            .font(.system(size: 13, weight: .medium, design: .rounded))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(tint.opacity(0.12)).interactive(), in: .capsule)
        .accessibilityHint("Applies to all measurements today")
    }

    private func heldReviewPill(newest: HeldWeighIn, count: Int) -> some View {
        Button {
            showHeldSheet = true
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(BulkheadPalette.marineBrass)

                Text(String(format: "%d Held · %.1f kg", count, newest.weightKg))
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.primary)

                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(BulkheadPalette.marineBrass.opacity(0.18)).interactive(), in: .capsule)
        .accessibilityLabel("Review \(count) held weigh-in\(count == 1 ? "" : "s")")
    }

    // MARK: - Pair Scale CTA

    private var pairCTA: some View {
        Button {
            if engine.phase == .pairing {
                engine.cancelPairing()
            } else {
                engine.startPairing()
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: engine.phase == .pairing ? "xmark" : "dot.radiowaves.left.and.right")
                    .font(.system(size: 15, weight: .semibold))
                Text(engine.phase == .pairing ? "Step on Scale…" : "Pair Scale")
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
        }
        .buttonStyle(.glassProminent)
        .tint(accentColor)
    }

    // MARK: - Calm Static Date Formatting

    private static let timeFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm"
        return fmt
    }()

    private static let monthDayFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "MMM d"
        return fmt
    }()

    private static let monthDayYearFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "MMM d, yyyy"
        return fmt
    }()

    private struct DayBoundaries {
        let todayStart: TimeInterval
        let tomorrowStart: TimeInterval
        let yesterdayStart: TimeInterval
        let yearStart: TimeInterval
        let nextYearStart: TimeInterval

        static func current(for now: Date = Date()) -> DayBoundaries {
            let cal = Calendar.current
            let today = cal.startOfDay(for: now)
            let tomorrow = cal.date(byAdding: .day, value: 1, to: today) ?? today.addingTimeInterval(86_400)
            let yesterday = cal.date(byAdding: .day, value: -1, to: today) ?? today.addingTimeInterval(-86_400)
            let year = cal.component(.year, from: today)
            let yearStartDate = cal.date(from: DateComponents(year: year, month: 1, day: 1)) ?? today
            let nextYearStartDate = cal.date(from: DateComponents(year: year + 1, month: 1, day: 1)) ?? tomorrow
            return DayBoundaries(
                todayStart: today.timeIntervalSinceReferenceDate,
                tomorrowStart: tomorrow.timeIntervalSinceReferenceDate,
                yesterdayStart: yesterday.timeIntervalSinceReferenceDate,
                yearStart: yearStartDate.timeIntervalSinceReferenceDate,
                nextYearStart: nextYearStartDate.timeIntervalSinceReferenceDate
            )
        }
    }

    @MainActor
    private static var cachedBoundaries: DayBoundaries = .current()

    @MainActor
    static func formatCalmTimestamp(_ date: Date) -> String {
        let nowRef = Date().timeIntervalSinceReferenceDate
        if nowRef < cachedBoundaries.todayStart || nowRef >= cachedBoundaries.tomorrowStart {
            cachedBoundaries = .current()
        }
        let ref = date.timeIntervalSinceReferenceDate
        if ref >= cachedBoundaries.todayStart && ref < cachedBoundaries.tomorrowStart {
            return "Today · \(timeFormatter.string(from: date))"
        }
        if ref >= cachedBoundaries.yesterdayStart && ref < cachedBoundaries.todayStart {
            return "Yesterday · \(timeFormatter.string(from: date))"
        }
        let fmt = (ref >= cachedBoundaries.yearStart && ref < cachedBoundaries.nextYearStart)
            ? monthDayFormatter
            : monthDayYearFormatter
        return fmt.string(from: date)
    }
}

private struct GlanceMiniSparkline: View, Equatable {
    let values: [Double]
    let tint: Color

    var body: some View {
        Canvas { ctx, size in
            guard values.count >= 2, size.width > 1, size.height > 1 else { return }
            var lo = values[0]
            var hi = values[0]
            for v in values {
                if v < lo { lo = v }
                if v > hi { hi = v }
            }
            let pad = max((hi - lo) * 0.2, 0.15)
            let minVal = lo - pad
            let span = max((hi + pad) - minVal, 1e-6)
            let insetY: CGFloat = 2
            let drawH = max(1, size.height - insetY * 2)
            let stepX = size.width / CGFloat(values.count - 1)

            var pts: [CGPoint] = []
            pts.reserveCapacity(values.count)
            for (i, v) in values.enumerated() {
                let x = CGFloat(i) * stepX
                let norm = CGFloat((v - minVal) / span)
                let y = insetY + drawH * (1.0 - norm)
                pts.append(CGPoint(x: x, y: y))
            }

            var path = Path()
            path.move(to: pts[0])
            if pts.count == 2 {
                path.addLine(to: pts[1])
            } else {
                for i in 1..<pts.count {
                    let prev = pts[i - 1]
                    let curr = pts[i]
                    let mid = CGPoint(x: (prev.x + curr.x) * 0.5, y: (prev.y + curr.y) * 0.5)
                    if i == 1 {
                        path.addLine(to: mid)
                    } else {
                        path.addQuadCurve(to: mid, control: prev)
                    }
                }
                path.addLine(to: pts[pts.count - 1])
            }

            ctx.stroke(
                path,
                with: .color(tint),
                style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
            )
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct CloseScaleButton: View {
    let close: () -> Void

    var body: some View {
        Button(action: close) {
            Image(systemName: "xmark")
                .frame(width: 36, height: 36)
        }
        .buttonStyle(.glass)
        .accessibilityLabel("Close scale")
    }
}
