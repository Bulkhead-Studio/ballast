// DailyDetailSheet — Bevel/WHOOP-grade visual instrument submenus for every Today metric.
// INVARIANT: Scores, baselines, and series come exclusively from BulkheadHealth; scientific citations live behind info.circle.
// WHY: Replaces text-heavy Lists with interactive scrubbable charts, normal-range bands, and visual breakdowns in Light & Dark mode.

import SwiftUI
import Charts
import BulkheadHealth
import BulkheadUI

struct DailyDetailSheet: View {
    let detail: DailyDetail
    let cockpit: BallastCockpitSnapshot
    let explanation: RecoveryExplanation?
    @Bindable var state: BallastAppState

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var activeDetail: DailyDetail
    @State private var selectedVitalMetric: String
    @State private var selectedWorkoutItem: WorkoutHistoryView.HistoryItem?

    init(
        detail: DailyDetail,
        cockpit: BallastCockpitSnapshot,
        explanation: RecoveryExplanation?,
        state: BallastAppState
    ) {
        self.detail = detail
        self.cockpit = cockpit
        self.explanation = explanation
        self.state = state
        _activeDetail = State(initialValue: detail)
        let initialVital: String = {
            if case .vitals(let focused) = detail, let focused {
                return Self.canonicalVitalKey(focused, checks: cockpit.healthMonitor.checks)
            }
            return cockpit.healthMonitor.checks.first?.metric ?? "hrv"
        }()
        _selectedVitalMetric = State(initialValue: initialVital)
    }

    private var trendPoints: [DailyTrendPoint] {
        state.detailTrendPoints.isEmpty ? (state.trendsReport?.points ?? []) : state.detailTrendPoints
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    switch activeDetail {
                    case .recovery:
                        recoveryView
                    case .sleep:
                        sleepView
                    case .strain:
                        strainView
                    case .energy:
                        energyView
                    case .stress:
                        stressView
                    case .vitals:
                        vitalsView
                    case .dayLog:
                        timelineView
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
            .background(BallastTheme.canvas(for: scheme))
            .navigationTitle(activeDetail.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if activeDetail != detail {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                activeDetail = detail
                            }
                        } label: {
                            Label(detail.title, systemImage: "chevron.left")
                        }
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    let notes = methodologyNotes
                    if !notes.isEmpty {
                        MethodologyInfoButton(title: activeDetail.title, notes: notes)
                    }
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .task {
                await state.ensureDetailTrends(days: 30)
            }
            .sheet(item: $selectedWorkoutItem) { item in
                WorkoutHistoryDetailSheet(state: state, item: item) {}
            }
        }
    }

    // MARK: - 1. Recovery Submenu

    @ViewBuilder
    private var recoveryView: some View {
        let drivers = explanation?.drivers ?? cockpit.recovery?.drivers ?? []
        let seafoam = BallastTheme.seafoam(for: scheme)
        let coral = BallastTheme.coral(for: scheme)
        let brass = BallastTheme.brass(for: scheme)

        VStack(spacing: 12) {
            RecoveryHorizon(recovery: cockpit.recovery, interactive: false)
                .frame(maxWidth: .infinity)

            HStack(spacing: 8) {
                if let metric = cockpit.recovery?.hrvMetricUsed {
                    metaBadge(icon: "waveform.path.ecg", text: metric.uppercased(), tint: seafoam)
                }
                metaBadge(icon: "calendar", text: "\(cockpit.baselineDaysUsed)d baseline", tint: .secondary)
                if let conf = cockpit.recovery?.confidence {
                    metaBadge(icon: "checkmark.seal.fill", text: conf.rawValue.capitalized, tint: conf == .calibrated ? seafoam : brass)
                }
            }
        }
        .ballastCard(cornerRadius: 22, padding: 16)

        // Bevel-style 2-up primary drivers (HRV + RHR)
        let hrvCheck = cockpit.healthMonitor.checks.first { $0.metric.hasPrefix("hrv") }
        let rhrCheck = cockpit.healthMonitor.checks.first { $0.metric == "resting_heart_rate" }
        if hrvCheck != nil || rhrCheck != nil {
            HStack(spacing: 10) {
                if let hrv = hrvCheck {
                    Button { openVital(hrv.metric) } label: {
                        keyDriverTile(title: "Resting HRV", check: hrv, tint: seafoam, icon: "waveform.path.ecg")
                    }
                    .buttonStyle(.plain)
                }
                if let rhr = rhrCheck {
                    Button { openVital(rhr.metric) } label: {
                        keyDriverTile(title: "Resting HR", check: rhr, tint: coral, icon: "heart.fill")
                    }
                    .buttonStyle(.plain)
                }
            }
        }

        if !drivers.isEmpty {
            DivergingImpactBarChart(
                drivers: drivers,
                metricTitle: { Self.shortMetricName($0) },
                metricIcon: { Self.metricIcon($0) }
            )
        }

        // Primary Recovery Score 30D Interactive Chart
        let recSeries = trendPoints.compactMap { pt -> MetricSeriesPoint? in
            guard let date = BulkheadHealthCodec.date(fromDayString: pt.day), let score = pt.recoveryScore else { return nil }
            return MetricSeriesPoint(day: pt.day, date: date, value: Double(score), isFlagged: score < 34)
        }
        if !recSeries.isEmpty {
            BaselineRangeChart(
                title: "Recovery Score",
                icon: "gauge.with.dots.needle.67percent",
                unit: "%",
                points: recSeries,
                tint: seafoam,
                normalBand: 50...85,
                yDomainOverride: 0...100,
                precision: 0,
                higherIsBetter: true,
                statusText: cockpit.recovery.map { recoveryBandLabel($0.band) },
                statusColor: cockpit.recovery.map { recoveryBandColor($0.band) },
                terminalTint: cockpit.recovery.map { recoveryBandColor($0.band) }
            )
        }

        // Bevel-style Biomarker Trends Sparkline Deck (tappable -> jumps straight into Vitals chart)
        let vitalRows = recoveryBiomarkerRows
        if !vitalRows.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Contributing Vitals")
                    .font(.headline.weight(.bold))
                    .padding(.horizontal, 2)

                ForEach(vitalRows) { row in
                    Button { openVital(row.metric) } label: {
                        BiomarkerSparklineRow(
                            title: row.title,
                            valueText: row.valueText,
                            statusText: row.statusText,
                            statusIcon: row.statusIcon,
                            statusColor: row.statusColor,
                            values: row.values,
                            lineColor: row.lineColor,
                            normalBandFraction: 0.28...0.72
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private struct RecoveryVitalRow: Identifiable {
        let id: String
        let metric: String
        let title: String
        let valueText: String
        let statusText: String
        let statusIcon: String
        let statusColor: Color
        let values: [Double]
        let lineColor: Color
    }

    private var recoveryBiomarkerRows: [RecoveryVitalRow] {
        cockpit.healthMonitor.checks.compactMap { check in
            let series = seriesValues(for: check.metric)
            let tint = checkStatusColor(check.status)
            let (statusText, statusIcon) = checkStatusBadge(check.status)
            let lineColor = vitalColor(check.metric)
            return RecoveryVitalRow(
                id: check.metric,
                metric: check.metric,
                title: Self.fullMetricName(check.metric),
                valueText: formatVitalValue(check.value, metric: check.metric, unit: check.unit),
                statusText: statusText,
                statusIcon: statusIcon,
                statusColor: tint,
                values: series,
                lineColor: lineColor
            )
        }
    }

    private func keyDriverTile(title: String, check: BiomarkerCheck, tint: Color, icon: String) -> some View {
        let statusCol = checkStatusColor(check.status)
        let arrow: String = switch check.status {
        case .elevated: "arrowtriangle.up.fill"
        case .depressed: "arrowtriangle.down.fill"
        case .inRange, .cycleExpected: "checkmark"
        }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.caption)
                    .foregroundStyle(tint)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            HStack(alignment: .lastTextBaseline) {
                HStack(alignment: .lastTextBaseline, spacing: 3) {
                    Text(check.value, format: .number.precision(.fractionLength(0...1)))
                        .font(.system(.title2, design: .rounded, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                    Text(check.unit)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Image(systemName: arrow)
                    .font(.caption2.bold())
                    .foregroundStyle(statusCol)
                    .frame(width: 24, height: 24)
                    .background(statusCol.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            if let delta = check.deltaFromBaseline {
                Text(String(format: "%+.1f vs baseline", delta))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .ballastCard(cornerRadius: 18, padding: 14)
    }

    // MARK: - 2. Sleep Submenu

    @ViewBuilder
    private var sleepView: some View {
        if let sleep = cockpit.sleep {
            let blue = BallastTheme.steelBlue(for: scheme)
            let seafoam = BallastTheme.seafoam(for: scheme)
            let brass = BallastTheme.brass(for: scheme)
            let coral = BallastTheme.coral(for: scheme)
            let debtColor: Color = sleep.sleepDebtHours >= 1.5 ? coral : (sleep.sleepDebtHours > 0.2 ? brass : seafoam)

            VStack(spacing: 14) {
                SegmentedTickDial(
                    title: "Sleep Score",
                    valueText: "\(sleep.score)%",
                    subtitle: "\(formatHours(sleep.totalHours)) / \(formatHours(sleep.targetNeedHours))",
                    progress: Double(sleep.score) / 100.0,
                    tint: sleep.score >= 80 ? seafoam : (sleep.score >= 60 ? blue : brass),
                    targetRange: 0.78...1.0
                )

                // Duration vs Need calibrated bar
                let needRatio = sleep.totalHours / max(1.0, sleep.targetNeedHours)
                TargetZoneGaugeBar(
                    valueFraction: min(1.0, needRatio / 1.15),
                    zoneRange: (0.90 / 1.15)...(1.08 / 1.15),
                    tint: needRatio >= 0.92 ? seafoam : blue,
                    leftLabel: "0h",
                    centerLabel: "Need \(formatHours(sleep.targetNeedHours))",
                    rightLabel: formatHours(sleep.targetNeedHours * 1.15)
                )

                HStack(spacing: 8) {
                    let debt = sleep.sleepDebtHours
                    let debtTitle = debt < -0.05 ? "Surplus" : "Sleep Debt"
                    let debtValue = abs(debt) < 0.05
                        ? "0.0h"
                        : (debt < 0 ? String(format: "+%.1fh", abs(debt)) : String(format: "−%.1fh", debt))
                    compactKPI(
                        title: debtTitle,
                        value: debtValue,
                        color: debtColor
                    )
                    if let eff = sleep.efficiencyPercent {
                        compactKPI(title: "Efficiency", value: "\(Int(eff.rounded()))%", color: eff >= 88 ? seafoam : brass)
                    }
                    if let drift = sleep.bedtimeConsistencyMinutes {
                        compactKPI(title: "Bed Drift", value: "±\(Int(drift.rounded()))m", color: drift <= 30 ? seafoam : brass)
                    } else if let nap = sleep.napHours, nap > 0 {
                        compactKPI(title: "Naps", value: formatHours(nap), color: blue)
                    }
                }
            }
            .ballastCard(cornerRadius: 22, padding: 16)

            SleepStagesCard(sleep: sleep)

            sleepDurationBarChart(needHours: sleep.targetNeedHours)

            SleepScheduleChart(points: trendPoints)

            if let regularity = sleep.sleepRegularityIndex {
                SleepRegularityVisualCard(score: regularity)
            }
        } else {
            ContentUnavailableView("No Sleep Recorded", systemImage: "bed.double", description: Text("Wear your Apple Watch overnight to track sleep stages, debt, and regularity."))
                .ballastCard(cornerRadius: 20, padding: 24)
        }
    }

    @ViewBuilder
    private func sleepDurationBarChart(needHours: Double) -> some View {
        let nights = trendPoints.suffix(14).compactMap { pt -> (day: String, date: Date, hours: Double)? in
            guard let date = BulkheadHealthCodec.date(fromDayString: pt.day), let h = pt.sleepHours else { return nil }
            return (pt.day, date, h)
        }
        if nights.count >= 2 {
            let seafoam = BallastTheme.seafoam(for: scheme)
            let blue = BallastTheme.steelBlue(for: scheme)
            let brass = BallastTheme.brass(for: scheme)
            let avg = nights.map(\.hours).reduce(0, +) / Double(nights.count)
            let maxH = max(needHours + 1.2, (nights.map(\.hours).max() ?? 9.0) + 0.6)

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Duration vs Need · \(nights.count)N")
                            .font(.headline.weight(.bold))
                        Text("Avg \(formatHours(avg)) · Goal \(formatHours(needHours))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                let xTicks = balancedDateAxisTicks(dates: nights.map(\.date), maxCount: 3)
                Chart {
                    RuleMark(y: .value("Need", needHours))
                        .foregroundStyle(seafoam.opacity(0.65))
                        .lineStyle(StrokeStyle(lineWidth: 1.2, dash: [4, 4]))

                    ForEach(nights, id: \.day) { item in
                        let barColor: Color = item.hours >= needHours * 0.95 ? seafoam : (item.hours >= needHours * 0.80 ? blue : brass)
                        BarMark(
                            x: .value("Day", item.date, unit: .day),
                            y: .value("Hours", item.hours),
                            width: .ratio(0.58)
                        )
                        .foregroundStyle(barColor)
                        .cornerRadius(5)
                    }
                }
                .chartPlotStyle { $0.clipped() }
                .chartYScale(domain: 0...maxH)
                .chartYAxis {
                    AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6))
                            .foregroundStyle(Color.primary.opacity(0.08))
                        if let h = value.as(Double.self) {
                            AxisValueLabel {
                                Text("\(Int(h.rounded()))h")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: xTicks) { value in
                        if let date = value.as(Date.self) {
                            let isFirst = value.count > 1 && value.index == 0
                            let isLast = value.count > 1 && value.index == value.count - 1
                            AxisValueLabel(anchor: isFirst ? .topLeading : (isLast ? .topTrailing : .top)) {
                                Text(date, format: .dateTime.month(.abbreviated).day())
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .fixedSize()
                            }
                        }
                    }
                }
                .frame(height: 158)
            }
            .ballastCard(cornerRadius: 20, padding: 16)
        }
    }

    // MARK: - 3. Strain & Training Load Submenu

    @ViewBuilder
    private var strainView: some View {
        let strain = cockpit.strain
        let range = strain.targetRange
        let brass = BallastTheme.brass(for: scheme)
        let seafoam = BallastTheme.seafoam(for: scheme)
        let coral = BallastTheme.coral(for: scheme)

        let strainStatus: (String, Color) = {
            if strain.whoopScale > range.maxWhoopScale { return ("Above Target", coral) }
            if strain.whoopScale >= range.minWhoopScale { return ("In Target", seafoam) }
            return ("Building", brass)
        }()

        VStack(spacing: 14) {
            SegmentedTickDial(
                title: "Day Strain",
                valueText: String(format: "%.1f", strain.whoopScale),
                subtitle: strainStatus.0,
                progress: min(1.0, strain.whoopScale / 21.0),
                tint: strainStatus.1,
                targetRange: (range.minWhoopScale / 21.0)...(range.maxWhoopScale / 21.0)
            )

            TargetZoneGaugeBar(
                valueFraction: strain.whoopScale / 21.0,
                zoneRange: (range.minWhoopScale / 21.0)...(range.maxWhoopScale / 21.0),
                tint: strainStatus.1,
                leftLabel: "0",
                centerLabel: String(format: "Target %.1f–%.1f", range.minWhoopScale, range.maxWhoopScale),
                rightLabel: "21"
            )

            if strain.cardiovascularLoad > 0 || strain.muscularLoad > 0 {
                DualComparisonBar(
                    primaryLabel: "Cardiovascular Load",
                    primaryValue: strain.cardiovascularLoad,
                    primaryText: "\(Int(strain.cardiovascularLoad.rounded())) pts",
                    primaryColor: brass,
                    secondaryLabel: "Muscular Load",
                    secondaryValue: strain.muscularLoad,
                    secondaryText: "\(Int(strain.muscularLoad.rounded())) pts",
                    secondaryColor: seafoam
                )
                .padding(.top, 2)
            }

            if let act = cockpit.activity {
                HStack(spacing: 8) {
                    if let steps = act.steps {
                        compactKPI(title: "Steps", value: Int(steps.rounded()).formatted(), color: seafoam)
                    }
                    if let kcal = act.activeEnergyKcal {
                        compactKPI(title: "Active", value: "\(Int(kcal.rounded())) kcal", color: brass)
                    }
                    if let mins = act.exerciseMinutes {
                        compactKPI(title: "Exercise", value: "\(Int(mins.rounded()))m", color: BallastTheme.steelBlue(for: scheme))
                    }
                }
            }
        }
        .ballastCard(cornerRadius: 22, padding: 16)

        // 30-day Strain Trend Chart
        let strainPoints = trendPoints.compactMap { pt -> MetricSeriesPoint? in
            guard let date = BulkheadHealthCodec.date(fromDayString: pt.day) else { return nil }
            let val = pt.whoopStrain ?? (Double(pt.strainScore) * 0.21)
            return MetricSeriesPoint(day: pt.day, date: date, value: val, isFlagged: val > range.maxWhoopScale)
        }
        if !strainPoints.isEmpty {
            BaselineRangeChart(
                title: "Daily Strain",
                icon: "flame.fill",
                unit: "/ 21",
                points: strainPoints,
                tint: brass,
                normalBand: range.minWhoopScale...range.maxWhoopScale,
                yDomainOverride: 0...21,
                precision: 1,
                statusText: strainStatus.0,
                statusColor: strainStatus.1
            )
        }

        if let load = strain.acwr {
            TrainingLoadVisualCard(load: load)
        }

        // Today's workouts (tappable into WorkoutHistoryDetailSheet)
        let todayWorkouts = workoutsForDay(cockpit.day)
        if !todayWorkouts.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Today’s Workouts")
                    .font(.headline.weight(.bold))
                    .padding(.horizontal, 2)

                ForEach(todayWorkouts) { item in
                    Button { selectedWorkoutItem = item } label: {
                        HStack(spacing: 12) {
                            let accent = item.isStrength ? brass : seafoam
                            Image(systemName: trainingIcon(for: item.activityType))
                                .font(.body.weight(.semibold))
                                .foregroundStyle(accent)
                                .frame(width: 38, height: 38)
                                .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text("\(Int((item.durationSeconds / 60).rounded())) min · \(item.start.formatted(date: .omitted, time: .shortened))")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.bold())
                                .foregroundStyle(.tertiary)
                        }
                        .ballastCard(cornerRadius: 16, padding: 12)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - 4. Energy Bank Submenu

    @ViewBuilder
    private var energyView: some View {
        let energy = cockpit.energyBank
        let isEst = cockpit.recovery == nil && cockpit.sleep == nil
        let tint: Color = energy.currentLevel >= 65
            ? BallastTheme.seafoam(for: scheme)
            : (energy.currentLevel >= 35 ? BallastTheme.brass(for: scheme) : BallastTheme.coral(for: scheme))

        VStack(spacing: 14) {
            SegmentedTickDial(
                title: "Energy Bank",
                valueText: "\(energy.currentLevel)%",
                subtitle: isEst ? "Estimated" : energy.stateLabel,
                progress: Double(energy.currentLevel) / 100.0,
                tint: tint
            )
            SegmentedEnergyBar(level: energy.currentLevel)
        }
        .ballastCard(cornerRadius: 22, padding: 16)

        EnergyWaterfallCard(energy: energy, isEstimated: isEst)

        let energyPoints = trendPoints.compactMap { pt -> MetricSeriesPoint? in
            guard let date = BulkheadHealthCodec.date(fromDayString: pt.day), let lvl = pt.energyLevel else { return nil }
            return MetricSeriesPoint(day: pt.day, date: date, value: Double(lvl), isFlagged: lvl < 30)
        }
        if !energyPoints.isEmpty {
            BaselineRangeChart(
                title: "Daily Reserve",
                icon: "bolt.fill",
                unit: "%",
                points: energyPoints,
                tint: tint,
                normalBand: 45...85,
                yDomainOverride: 0...100,
                precision: 0,
                higherIsBetter: true,
                statusText: energy.stateLabel,
                statusColor: tint
            )
        }
    }

    // MARK: - 5. Daytime Stress Submenu

    @ViewBuilder
    private var stressView: some View {
        if let stress = cockpit.stress {
            let tint = stressBandColor(stress.score)
            let seafoam = BallastTheme.seafoam(for: scheme)
            let coral = BallastTheme.coral(for: scheme)

            VStack(spacing: 14) {
                SegmentedTickDial(
                    title: "Stress",
                    valueText: "\(stress.score)",
                    subtitle: stress.band.capitalized,
                    progress: Double(stress.score) / 100.0,
                    tint: tint,
                    targetRange: 0.0...0.35
                )

                TargetZoneGaugeBar(
                    valueFraction: Double(stress.score) / 100.0,
                    zoneRange: 0.0...0.35,
                    tint: tint,
                    leftLabel: "0 Calm",
                    centerLabel: "Low <35",
                    rightLabel: "100 High"
                )
            }
            .ballastCard(cornerRadius: 22, padding: 16)

            if let dayHR = stress.daytimeAverageHeartRateBPM, let baseHR = stress.restingBaselineBPM {
                let spread = dayHR - baseHR
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Heart Rate Elevation")
                            .font(.headline.weight(.bold))
                        Spacer()
                        Text(String(format: "%+.0f bpm", spread))
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(tint)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(tint.opacity(0.14), in: Capsule())
                    }
                    DualComparisonBar(
                        primaryLabel: "Daytime Avg HR",
                        primaryValue: dayHR,
                        primaryText: "\(Int(dayHR.rounded())) bpm",
                        primaryColor: coral,
                        secondaryLabel: "Resting Baseline",
                        secondaryValue: baseHR,
                        secondaryText: "\(Int(baseHR.rounded())) bpm",
                        secondaryColor: seafoam
                    )
                }
                .ballastCard(cornerRadius: 20, padding: 16)
            }

            let stressPoints = trendPoints.compactMap { pt -> MetricSeriesPoint? in
                guard let date = BulkheadHealthCodec.date(fromDayString: pt.day), let s = pt.stressScore else { return nil }
                return MetricSeriesPoint(day: pt.day, date: date, value: Double(s), isFlagged: s >= 65)
            }
            if !stressPoints.isEmpty {
                BaselineRangeChart(
                    title: "Stress Trend",
                    icon: "waveform.path.ecg",
                    unit: "/ 100",
                    points: stressPoints,
                    tint: tint,
                    normalBand: 0...35,
                    yDomainOverride: 0...100,
                    precision: 0,
                    higherIsBetter: false,
                    statusText: stress.band.capitalized,
                    statusColor: tint
                )
            }
        } else {
            ContentUnavailableView("No Daytime Stress Yet", systemImage: "waveform.path.ecg", description: Text("Wear your Apple Watch during the day to track autonomic stress relative to your resting baseline."))
                .ballastCard(cornerRadius: 20, padding: 24)
        }
    }

    // MARK: - 6. Health Monitor / Vitals Submenu

    @ViewBuilder
    private var vitalsView: some View {
        let monitor = cockpit.healthMonitor
        let activeCheck = monitor.checks.first(where: { $0.metric == selectedVitalMetric }) ?? monitor.checks.first
        let statusTint: Color = switch monitor.status {
        case .nominal: BallastTheme.seafoam(for: scheme)
        case .watch: BallastTheme.brass(for: scheme)
        case .alert: BallastTheme.coral(for: scheme)
        }

        // Compact visual status header (zero raw snake_case!)
        HStack(spacing: 10) {
            Image(systemName: monitor.outOfRangeCount == 0 ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                .font(.title3)
                .foregroundStyle(statusTint)
                .frame(width: 36, height: 36)
                .background(statusTint.opacity(0.14), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(monitor.vitalsTitle)
                    .font(.headline.weight(.bold))
                Text("\(cockpit.baselineDaysUsed)-day personal baseline")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .ballastCard(cornerRadius: 18, padding: 14)

        // Metric Selector Pill Strip (fits up to 5 compact vitals edge-to-edge; scrolls at larger Dynamic Type or >5 vitals)
        if !monitor.checks.isEmpty {
            let compactFit = monitor.checks.count <= 5
                && textSize < .xxLarge
                && !monitor.checks.contains { Self.shortMetricName($0.metric).count > 5 }
            if compactFit {
                HStack(spacing: 6) {
                    ForEach(monitor.checks) { check in
                        vitalSelectorChip(check: check, isSelected: check.metric == activeCheck?.metric, fillWidth: true)
                    }
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(monitor.checks) { check in
                            vitalSelectorChip(check: check, isSelected: check.metric == activeCheck?.metric, fillWidth: false)
                        }
                    }
                    .padding(.horizontal, 2)
                }
            }
        }

        // Featured Interactive 30-Day Normal-Band Chart
        if let activeCheck {
            let series = chartPoints(for: activeCheck.metric)
            let (statusText, _) = checkStatusBadge(activeCheck.status)
            let statusCol = checkStatusColor(activeCheck.status)
            let band = normalBand(for: activeCheck, series: series)
            let direction: Bool? = if activeCheck.metric.hasPrefix("hrv") || activeCheck.metric == "spo2" {
                true
            } else if activeCheck.metric == "resting_heart_rate" {
                false
            } else {
                nil
            }

            BaselineRangeChart(
                title: Self.fullMetricName(activeCheck.metric),
                icon: Self.metricIcon(activeCheck.metric),
                unit: activeCheck.unit,
                points: series,
                tint: vitalColor(activeCheck.metric),
                baselineMedian: activeCheck.baselineMedian,
                normalBand: band,
                precision: activeCheck.metric == "wrist_temperature" ? 2 : 1,
                higherIsBetter: direction,
                statusText: statusText,
                statusColor: statusCol,
                fallbackValue: activeCheck.value
            )
            .id(activeCheck.metric)
        }

        // Full Biomarker Z-Score Range Matrix (tap any card to focus chart above)
        if !monitor.checks.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Overnight Range Matrix")
                    .font(.headline.weight(.bold))
                    .padding(.horizontal, 2)

                ForEach(monitor.checks) { check in
                    let isFocused = check.metric == activeCheck?.metric
                    let statusCol = checkStatusColor(check.status)
                    let (statusText, statusIcon) = checkStatusBadge(check.status)
                    let zFrac: Double = {
                        if let z = check.zScore {
                            return max(0.05, min(0.95, 0.5 + z / 5.2))
                        }
                        switch check.status {
                        case .elevated: return 0.86
                        case .depressed: return 0.14
                        case .inRange, .cycleExpected: return 0.50
                        }
                    }()

                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            selectedVitalMetric = check.metric
                        }
                    } label: {
                        VStack(spacing: 8) {
                            HStack(spacing: 8) {
                                Image(systemName: Self.metricIcon(check.metric))
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(vitalColor(check.metric))
                                    .frame(width: 26, height: 26)
                                    .background(vitalColor(check.metric).opacity(0.14), in: Circle())
                                Text(Self.fullMetricName(check.metric))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Spacer()
                                HStack(spacing: 4) {
                                    Image(systemName: statusIcon)
                                        .font(.caption2)
                                    Text(statusText)
                                        .font(.caption2.weight(.bold))
                                }
                                .foregroundStyle(statusCol)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(statusCol.opacity(0.14), in: Capsule())

                                Text(formatVitalValue(check.value, metric: check.metric, unit: check.unit))
                                    .font(.subheadline.weight(.bold).monospacedDigit())
                                    .foregroundStyle(.primary)
                            }

                            TargetZoneGaugeBar(
                                valueFraction: zFrac,
                                zoneRange: 0.24...0.76,
                                tint: statusCol,
                                leftLabel: "Low",
                                centerLabel: check.baselineMedian.map { "Med \(formatVitalValue($0, metric: check.metric, unit: ""))" } ?? "Normal",
                                rightLabel: "High",
                                height: 7
                            )
                        }
                        .ballastCard(cornerRadius: 18, padding: 14)
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .strokeBorder(isFocused ? vitalColor(check.metric).opacity(0.55) : Color.clear, lineWidth: 1.5)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        } else {
            ContentUnavailableView(
                "No Overnight Vitals Yet",
                systemImage: "waveform.path.ecg",
                description: Text("Wear your Apple Watch overnight to track HRV, resting heart rate, respiratory rate, blood oxygen, and wrist temperature.")
            )
            .ballastCard(cornerRadius: 20, padding: 24)
        }
    }

    // MARK: - 7. Visual Day Timeline Submenu

    @ViewBuilder
    private var timelineView: some View {
        let seafoam = BallastTheme.seafoam(for: scheme)
        let brass = BallastTheme.brass(for: scheme)
        let blue = BallastTheme.steelBlue(for: scheme)

        HStack(spacing: 8) {
            compactKPI(title: "Events", value: "\(cockpit.timeline.count)", color: seafoam)
            if let sleep = cockpit.sleep {
                compactKPI(title: "Sleep", value: formatHours(sleep.totalHours), color: blue)
            }
            if let act = cockpit.activity, let steps = act.steps {
                compactKPI(title: "Steps", value: Int(steps.rounded()).formatted(), color: brass)
            } else {
                compactKPI(title: "Strain", value: String(format: "%.1f", cockpit.strain.whoopScale), color: brass)
            }
        }

        if cockpit.timeline.isEmpty {
            ContentUnavailableView("No Events Recorded", systemImage: "clock", description: Text("Sleep, workouts, weigh-ins, and meals sync here automatically."))
                .ballastCard(cornerRadius: 20, padding: 24)
        } else {
            VStack(spacing: 0) {
                ForEach(Array(cockpit.timeline.enumerated()), id: \.element.id) { index, entry in
                    let isLast = index == cockpit.timeline.count - 1
                    let accent = timelineAccent(entry.kind)
                    Button {
                        handleTimelineTap(entry)
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            VStack(spacing: 0) {
                                Image(systemName: timelineSymbol(entry))
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(accent)
                                    .frame(width: 32, height: 32)
                                    .background(accent.opacity(0.15), in: Circle())
                                if !isLast {
                                    Rectangle()
                                        .fill(Color.primary.opacity(0.12))
                                        .frame(width: 2)
                                        .frame(minHeight: 34)
                                }
                            }

                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(entry.title)
                                        .font(.subheadline.weight(.bold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(entry.timestamp.formatted(date: .omitted, time: .shortened))
                                        .font(.caption.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                if !entry.subtitle.isEmpty {
                                    Text(entry.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                            }
                            .padding(.bottom, isLast ? 2 : 16)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .ballastCard(cornerRadius: 20, padding: 16)
        }
    }

    // MARK: - Helpers & Routing

    private func openVital(_ metric: String) {
        withAnimation(.snappy(duration: 0.2)) {
            selectedVitalMetric = Self.canonicalVitalKey(metric, checks: cockpit.healthMonitor.checks)
            activeDetail = .vitals(metric: selectedVitalMetric)
        }
    }

    private func handleTimelineTap(_ entry: TimelineEntry) {
        switch entry.kind {
        case .sleep:
            withAnimation(.snappy(duration: 0.2)) { activeDetail = .sleep }
        case .workout:
            let dayWorkouts = workoutsForDay(cockpit.day)
            if entry.id.hasPrefix("workout."),
               let wid = UUID(uuidString: String(entry.id.dropFirst("workout.".count))),
               let exact = dayWorkouts.first(where: { $0.healthWorkout?.externalUUID == wid }) {
                selectedWorkoutItem = exact
            } else if let match = dayWorkouts.min(by: { abs($0.start.timeIntervalSince(entry.timestamp)) < abs($1.start.timeIntervalSince(entry.timestamp)) }) {
                selectedWorkoutItem = match
            }
        case .weighIn:
            if state.tabs.contains(.weight) {
                state.selectedTab = .weight
                dismiss()
            }
        case .nutrition:
            if state.tabs.contains(.nutrition) {
                state.selectedTab = .nutrition
                dismiss()
            }
        case .journal:
            break
        }
    }

    private func workoutsForDay(_ day: String) -> [WorkoutHistoryView.HistoryItem] {
        var out: [WorkoutHistoryView.HistoryItem] = []
        var consumedHevy = Set<String>()
        for hw in state.recentWorkouts where BulkheadHealthCodec.dayString(from: hw.start) == day {
            let hevy = state.hevyWorkout(forHealthID: hw.externalUUID)
            if let hevy { consumedHevy.insert(hevy.id) }
            let sup = state.workoutSupplements[hw.externalUUID]
            let title = sup?.title ?? hevy?.title ?? hw.brandName ?? WorkoutActivityCatalog.descriptor(for: hw.activityType).displayName
            out.append(WorkoutHistoryView.HistoryItem(
                id: "hk-\(hw.externalUUID.uuidString)",
                start: hw.start,
                end: hw.end,
                durationSeconds: hw.durationSeconds,
                title: title,
                activityType: hw.activityType,
                isStrength: WorkoutActivityCatalog.isStrength(hw.activityType),
                healthWorkout: hw,
                hevyWorkout: hevy,
                legacyLift: nil,
                supplement: sup
            ))
        }
        for hevy in state.hevyWorkouts where !consumedHevy.contains(hevy.id) && hevy.dayString == day {
            out.append(WorkoutHistoryView.HistoryItem(
                id: "hevy-\(hevy.id)",
                start: hevy.startTime,
                end: hevy.endTime,
                durationSeconds: hevy.durationSeconds,
                title: hevy.title,
                activityType: "strength_training",
                isStrength: true,
                healthWorkout: nil,
                hevyWorkout: hevy,
                legacyLift: nil,
                supplement: nil
            ))
        }
        return out.sorted { $0.start > $1.start }
    }

    private func chartPoints(for metric: String) -> [MetricSeriesPoint] {
        let fromTrends: [MetricSeriesPoint] = trendPoints.compactMap { pt in
            guard let date = BulkheadHealthCodec.date(fromDayString: pt.day) else { return nil }
            let val: Double? = switch metric {
            case "hrv", "hrv_native_rmssd", "hrv_rmssd", "hrv_sdnn": pt.hrvMs
            case "resting_heart_rate": pt.restingHeartRateBPM
            case "respiratory_rate": pt.respiratoryRateBPM
            case "spo2": pt.oxygenSaturationPercent
            case "wrist_temperature": pt.wristTemperatureCelsius
            default: nil
            }
            guard let val else { return nil }
            return MetricSeriesPoint(day: pt.day, date: date, value: val)
        }
        if fromTrends.count >= 2 { return fromTrends }

        // Instant fallback from Today's 14-night HRV/RHR cache while trends load
        let fallbackRaw: [Double?] = if metric.hasPrefix("hrv") {
            state.hrvHistory
        } else if metric == "resting_heart_rate" {
            state.restingHistory
        } else {
            []
        }
        guard !fallbackRaw.isEmpty,
              let anchor = BulkheadHealthCodec.date(fromDayString: cockpit.day) else { return fromTrends }
        let count = fallbackRaw.count
        return fallbackRaw.enumerated().compactMap { idx, val in
            guard let val,
                  let date = Calendar.current.date(byAdding: .day, value: -(count - 1 - idx), to: anchor) else { return nil }
            return MetricSeriesPoint(day: BulkheadHealthCodec.dayString(from: date), date: date, value: val)
        }
    }

    private func seriesValues(for metric: String) -> [Double] {
        chartPoints(for: metric).map(\.value)
    }

    private func normalBand(for check: BiomarkerCheck, series: [MetricSeriesPoint]) -> ClosedRange<Double>? {
        guard let med = check.baselineMedian else { return nil }
        let sigma: Double = {
            if let z = check.zScore, abs(z) > 0.25, let delta = check.deltaFromBaseline {
                return max(0.15, abs(delta / z))
            }
            let vals = series.map(\.value).sorted()
            if vals.count >= 4 {
                let q1 = vals[vals.count / 4]
                let q3 = vals[(vals.count * 3) / 4]
                let iqrSigma = (q3 - q1) / 1.349
                if iqrSigma > 0.05 { return iqrSigma }
            }
            switch check.metric {
            case "hrv_native_rmssd", "hrv_rmssd", "hrv_sdnn": return 8.0
            case "resting_heart_rate": return 2.5
            case "respiratory_rate": return 1.0
            case "spo2": return 0.8
            case "wrist_temperature": return 0.25
            default: return max(0.5, abs(med) * 0.05)
            }
        }()
        return (med - sigma)...(med + sigma)
    }

    private var methodologyNotes: [String] {
        switch activeDetail {
        case .recovery:
            var notes = ["Recovery compares overnight HRV, resting heart rate, sleep performance, and vitals against your trailing personal baseline using robust median/IQR z-scores."]
            if let refs = cockpit.vitalsBaselines?.filter({ $0.withheldCount > 0 }), !refs.isEmpty {
                let summary = refs.map { "\(Self.shortMetricName($0.metric)): \($0.withheldCount) held out" }.joined(separator: " · ")
                notes.append("Temporary outliers held from baseline (\(summary)) remain visible in your history and alerts.")
            }
            return notes
        case .sleep:
            return [
                "Sleep Score weights duration vs dynamic need (50%), Deep + REM restorative share (25%), efficiency (15%), and schedule consistency (10%).",
                "Sleep Regularity Index (Phillips et al., 2017) compares minute-by-minute sleep/wake overlap across up to 14 consecutive day pairs."
            ]
        case .strain:
            return [
                "Day Strain uses a logarithmic 0–21 cardiovascular + muscular load scale paired with a readiness-calibrated target window.",
                "Training Load (ACWR) compares 7-day acute vs 28-day chronic exponentially weighted averages (Williams et al., 2017; optimal 0.8–1.3×)."
            ]
        case .energy:
            return ["Energy Bank starts from overnight recovery and sleep, then deducts accumulated cardiovascular/muscular strain and daytime autonomic stress."]
        case .stress:
            return ["Daytime Stress compares awake heart rate and daytime HRV against your resting baseline to separate autonomic load from workouts."]
        case .vitals:
            return ["Health Monitor tracks overnight vitals against your rolling personal median/IQR band and flags readings outside ±1.5σ."]
        case .dayLog:
            return []
        }
    }

    private func metaBadge(icon: String, text: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.caption2)
            Text(text).font(.caption2.weight(.semibold))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(BallastTheme.well(for: scheme), in: Capsule())
    }

    private func compactKPI(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.bold).monospacedDigit())
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(BallastTheme.well(for: scheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func recoveryBandLabel(_ band: ReadinessBand) -> String {
        switch band {
        case .green: "Primed"
        case .yellow: "Fair"
        case .red: "Low"
        }
    }

    private func recoveryBandColor(_ band: ReadinessBand) -> Color {
        switch band {
        case .green: BallastTheme.seafoam(for: scheme)
        case .yellow: BallastTheme.brass(for: scheme)
        case .red: BallastTheme.coral(for: scheme)
        }
    }

    private func stressBandColor(_ score: Int) -> Color {
        if score < 35 { return BallastTheme.seafoam(for: scheme) }
        if score < 65 { return BallastTheme.brass(for: scheme) }
        return BallastTheme.coral(for: scheme)
    }

    private func checkStatusColor(_ status: BiomarkerRangeStatus) -> Color {
        switch status {
        case .inRange, .cycleExpected: BallastTheme.seafoam(for: scheme)
        case .elevated, .depressed: BallastTheme.brass(for: scheme)
        }
    }

    private func checkStatusBadge(_ status: BiomarkerRangeStatus) -> (String, String) {
        switch status {
        case .inRange: ("Normal", "checkmark.circle.fill")
        case .cycleExpected: ("Cycle", "checkmark.circle.fill")
        case .elevated: ("Higher", "arrow.up.circle.fill")
        case .depressed: ("Lower", "arrow.down.circle.fill")
        }
    }

    private func vitalColor(_ metric: String) -> Color {
        switch metric {
        case "hrv", "hrv_native_rmssd", "hrv_rmssd", "hrv_sdnn": BallastTheme.seafoam(for: scheme)
        case "resting_heart_rate": BallastTheme.coral(for: scheme)
        case "respiratory_rate", "sleeping_breathing_disturbances": BallastTheme.steelBlue(for: scheme)
        case "spo2": .cyan
        case "wrist_temperature": BallastTheme.brass(for: scheme)
        default: BallastTheme.seafoam(for: scheme)
        }
    }

    private func vitalSelectorChip(check: BiomarkerCheck, isSelected: Bool, fillWidth: Bool) -> some View {
        let accent = vitalColor(check.metric)
        return Button {
            withAnimation(.snappy(duration: 0.2)) {
                selectedVitalMetric = check.metric
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: Self.metricIcon(check.metric))
                    .font(.system(size: 10, weight: .bold))
                Text(Self.shortMetricName(check.metric))
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                if check.status == .elevated || check.status == .depressed {
                    Circle()
                        .fill(isSelected ? .white : BallastTheme.coral(for: scheme))
                        .frame(width: 5, height: 5)
                }
            }
            .foregroundStyle(isSelected ? .white : .primary)
            .padding(.horizontal, fillWidth ? 6 : 12)
            .padding(.vertical, 8)
            .frame(maxWidth: fillWidth ? .infinity : nil)
            .background(isSelected ? accent : BallastTheme.card(for: scheme), in: Capsule())
            .overlay(Capsule().strokeBorder(BallastTheme.hairline(for: scheme), lineWidth: isSelected ? 0 : 1))
        }
        .buttonStyle(.plain)
    }

    private func timelineSymbol(_ entry: TimelineEntry) -> String {
        switch entry.kind {
        case .sleep: return "moon.stars.fill"
        case .workout:
            if entry.id.hasPrefix("workout."),
               let wid = UUID(uuidString: String(entry.id.dropFirst("workout.".count))),
               let hw = state.recentWorkouts.first(where: { $0.externalUUID == wid }) {
                return trainingIcon(for: hw.activityType)
            }
            let lower = entry.title.lowercased()
            if lower.contains("run") || lower.contains("jog") { return "figure.run" }
            if lower.contains("cycl") || lower.contains("bike") || lower.contains("ride") { return "figure.outdoor.cycle" }
            if lower.contains("swim") { return "figure.pool.swim" }
            if lower.contains("walk") || lower.contains("hike") { return "figure.walk" }
            return "figure.strengthtraining.traditional"
        case .weighIn: return "scalemass.fill"
        case .nutrition: return "fork.knife"
        case .journal: return "note.text"
        }
    }

    private func timelineAccent(_ kind: TimelineEntry.Kind) -> Color {
        switch kind {
        case .sleep: BallastTheme.steelBlue(for: scheme)
        case .workout: BallastTheme.brass(for: scheme)
        case .weighIn: BallastTheme.seafoam(for: scheme)
        case .nutrition: BallastTheme.coral(for: scheme)
        case .journal: .secondary
        }
    }

    private func formatVitalValue(_ value: Double, metric: String, unit: String) -> String {
        let digits = metric == "wrist_temperature" ? 2 : 1
        let num = value.formatted(.number.precision(.fractionLength(0...digits)))
        return formatMetricUnit(num, unit: unit)
    }

    private func formatHours(_ hours: Double) -> String {
        let mins = Int((hours * 60).rounded())
        let h = mins / 60
        let m = mins % 60
        return h > 0 ? "\(h)h \(m)m" : "\(m)m"
    }

    private static func canonicalVitalKey(_ raw: String, checks: [BiomarkerCheck]) -> String {
        if checks.contains(where: { $0.metric == raw }) { return raw }
        if raw == "hrv", let match = checks.first(where: { $0.metric.hasPrefix("hrv") }) {
            return match.metric
        }
        return checks.first?.metric ?? raw
    }

    static func shortMetricName(_ metric: String) -> String {
        switch metric {
        case "hrv", "hrv_native_rmssd", "hrv_rmssd", "hrv_sdnn": "HRV"
        case "resting_heart_rate": "RHR"
        case "respiratory_rate": "RR"
        case "spo2": "SpO₂"
        case "wrist_temperature": "Temp"
        case "sleeping_breathing_disturbances": "Breathing"
        case "hypertension_event": "BP Alert"
        case "sleep_performance": "Sleep"
        default: metric.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    static func fullMetricName(_ metric: String) -> String {
        switch metric {
        case "hrv", "hrv_native_rmssd", "hrv_rmssd", "hrv_sdnn": "Resting HRV"
        case "resting_heart_rate": "Resting Heart Rate"
        case "respiratory_rate": "Respiratory Rate"
        case "spo2": "Blood Oxygen"
        case "wrist_temperature": "Wrist Temperature"
        case "sleeping_breathing_disturbances": "Breathing Disturbances"
        case "hypertension_event": "Hypertension Alert"
        case "sleep_performance": "Sleep Performance"
        default: metric.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    static func metricIcon(_ metric: String) -> String {
        switch metric {
        case "hrv", "hrv_native_rmssd", "hrv_rmssd", "hrv_sdnn": "waveform.path.ecg"
        case "resting_heart_rate": "heart.fill"
        case "respiratory_rate", "sleeping_breathing_disturbances": "lungs.fill"
        case "spo2": "drop.fill"
        case "wrist_temperature": "thermometer.medium"
        case "hypertension_event": "heart.text.clipboard.fill"
        case "sleep_performance": "moon.fill"
        default: "waveform.path.ecg"
        }
    }
}

// MARK: - Reusable Visual Cards & Push Submenus (Shared with Train & Biology)

struct TrainingLoadVisualCard: View {
    let load: EWMAACWRAssessment
    @Environment(\.colorScheme) private var scheme

    private var accent: Color {
        switch load.status {
        case .sweetSpot: BallastTheme.seafoam(for: scheme)
        case .taper, .calibrating: BallastTheme.steelBlue(for: scheme)
        case .overreaching: BallastTheme.brass(for: scheme)
        case .spike: BallastTheme.coral(for: scheme)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Cardio Training Load")
                    .font(.headline.weight(.bold))
                Spacer()
                Text("\(load.calibratedDays)d window")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 14) {
                SegmentedTickDial(
                    title: "ACWR",
                    valueText: String(format: "%.2f×", load.ratio),
                    subtitle: load.status.displayLabel,
                    progress: min(1.0, load.ratio / 2.0),
                    tint: accent,
                    targetRange: 0.40...0.65,
                    diameter: 136
                )

                VStack(alignment: .leading, spacing: 10) {
                    DualComparisonBar(
                        primaryLabel: "7d Acute",
                        primaryValue: load.acuteLoadEWMA,
                        primaryText: String(format: "%.1f", load.acuteLoadEWMA),
                        primaryColor: accent,
                        secondaryLabel: "28d Chronic",
                        secondaryValue: load.chronicLoadEWMA,
                        secondaryText: String(format: "%.1f", load.chronicLoadEWMA),
                        secondaryColor: BallastTheme.steelBlue(for: scheme)
                    )
                    Text("Sweet spot: 0.80× – 1.30×")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(BallastTheme.seafoam(for: scheme))
                }
            }
        }
        .ballastCard(cornerRadius: 20, padding: 16)
    }
}

struct SleepRegularityVisualCard: View {
    let score: Double
    @Environment(\.colorScheme) private var scheme

    private var label: String {
        if score >= 80 { return "Highly Consistent" }
        if score >= 65 { return "Steady" }
        return "Variable"
    }

    private var accent: Color {
        if score >= 80 { return BallastTheme.seafoam(for: scheme) }
        if score >= 65 { return BallastTheme.steelBlue(for: scheme) }
        return BallastTheme.brass(for: scheme)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Sleep Regularity")
                    .font(.headline.weight(.bold))
                Spacer()
                Text(label)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(accent)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(accent.opacity(0.14), in: Capsule())
            }

            HStack(alignment: .lastTextBaseline, spacing: 6) {
                Text("\(Int(score.rounded()))")
                    .font(.system(.title, design: .rounded, weight: .bold))
                    .monospacedDigit()
                Text("/ 100 · 14-day index")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            TargetZoneGaugeBar(
                valueFraction: score / 100.0,
                zoneRange: 0.75...1.0,
                tint: accent,
                leftLabel: "0",
                centerLabel: "Target 75+",
                rightLabel: "100"
            )
        }
        .ballastCard(cornerRadius: 20, padding: 16)
    }
}

struct TrainingLoadDetailView: View {
    let load: EWMAACWRAssessment
    let points: [DailyTrendPoint]
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                TrainingLoadVisualCard(load: load)

                let strainSeries = points.compactMap { pt -> MetricSeriesPoint? in
                    guard let date = BulkheadHealthCodec.date(fromDayString: pt.day) else { return nil }
                    return MetricSeriesPoint(day: pt.day, date: date, value: Double(pt.strainScore))
                }
                if !strainSeries.isEmpty {
                    BaselineRangeChart(
                        title: "Daily Training Load",
                        icon: "flame.fill",
                        unit: "pts",
                        points: strainSeries,
                        tint: BallastTheme.brass(for: scheme),
                        yDomainOverride: 0...100,
                        precision: 0
                    )
                }
            }
            .padding(16)
        }
        .background(BallastTheme.canvas(for: scheme))
        .navigationTitle("Training Load")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                MethodologyInfoButton(
                    title: "ACWR Training Load",
                    notes: [
                        load.guidance,
                        "Compares 7-day acute vs 28-day chronic exponentially weighted workload averages (Williams et al., 2017) with a floor of 20 on chronic load and 14 days of calibration."
                    ]
                )
            }
        }
    }
}

struct SleepRegularityDetailView: View {
    let score: Double
    let points: [DailyTrendPoint]
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                VStack(spacing: 14) {
                    SegmentedTickDial(
                        title: "Regularity",
                        valueText: "\(Int(score.rounded()))",
                        subtitle: score >= 80 ? "Highly Consistent" : (score >= 65 ? "Steady" : "Variable"),
                        progress: score / 100.0,
                        tint: score >= 80 ? BallastTheme.seafoam(for: scheme) : BallastTheme.steelBlue(for: scheme),
                        targetRange: 0.75...1.0
                    )
                    TargetZoneGaugeBar(
                        valueFraction: score / 100.0,
                        zoneRange: 0.75...1.0,
                        tint: score >= 80 ? BallastTheme.seafoam(for: scheme) : BallastTheme.steelBlue(for: scheme),
                        leftLabel: "0 Irregular",
                        centerLabel: "75+ Optimal",
                        rightLabel: "100 Clockwork"
                    )
                }
                .ballastCard(cornerRadius: 22, padding: 16)

                SleepScheduleChart(points: points)

                let durationSeries = points.compactMap { pt -> MetricSeriesPoint? in
                    guard let date = BulkheadHealthCodec.date(fromDayString: pt.day), let h = pt.sleepHours else { return nil }
                    return MetricSeriesPoint(day: pt.day, date: date, value: h)
                }
                if !durationSeries.isEmpty {
                    BaselineRangeChart(
                        title: "Sleep Duration",
                        icon: "moon.fill",
                        unit: "h",
                        points: durationSeries,
                        tint: BallastTheme.steelBlue(for: scheme),
                        normalBand: 7.0...8.5,
                        precision: 1,
                        higherIsBetter: true
                    )
                }
            }
            .padding(16)
        }
        .background(BallastTheme.canvas(for: scheme))
        .navigationTitle("Sleep Regularity")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                MethodologyInfoButton(
                    title: "Sleep Regularity Index",
                    notes: [
                        "The Sleep Regularity Index (Phillips et al., 2017) measures whether you were asleep or awake at the same minute on consecutive days.",
                        "Computed over up to 14 days (requiring at least 4 day pairs) and scaled 0–100."
                    ]
                )
            }
        }
    }
}
