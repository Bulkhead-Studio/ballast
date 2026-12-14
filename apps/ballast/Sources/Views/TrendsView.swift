// TrendsView — Unified Biology view: Healthspan arc, Medical Conditions, Body & Physiology sparklines, and Sleep Regularity.
// INVARIANT: Pure Biology domain (no Cardio PRs or Training Load — those belong in Train).
// WHY: Surfaces Weight, Lean Mass, Body Fat, Recovery, HRV, RHR, and Healthspan in one Bevel-grade Biology dashboard.

import SwiftUI
import Charts
import BulkheadUI
import BulkheadHealth

struct TrendsView: View {
    @Bindable var state: BallastAppState
    @State private var selectedWindowDays: Int = 30
    @State private var scrubbedRecoveryDate: Date?
    @State private var scrubbedHRVDate: Date?
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        NavigationStack {
            Group {
                if let report = state.trendsReport, !report.points.isEmpty || report.bodyTrends?.lastDay != nil {
                    ScrollView {
                        VStack(spacing: 16) {
                            Picker("Window", selection: $selectedWindowDays) {
                                Text("7D").tag(7)
                                Text("30D").tag(30)
                                Text("60D").tag(60)
                            }
                            .pickerStyle(.segmented)

                            if let healthspan = report.healthspan {
                                healthspanHeroCard(healthspan)
                            }

                            MedicalConditionsCard(state: state)

                            if let body = report.bodyTrends, !body.metrics.filter({ $0.latest != nil }).isEmpty {
                                bodyBiomarkersSection(body)
                            }

                            if !report.points.isEmpty {
                                physiologyBiomarkersSection(report)
                            }

                            if let sri = report.sleepRegularityIndex {
                                NavigationLink {
                                    SleepRegularityDetailView(score: sri, points: report.points)
                                } label: {
                                    HStack {
                                        Image(systemName: "bed.double.fill")
                                            .font(.title3)
                                            .foregroundStyle(BallastTheme.steelBlue(for: scheme))
                                            .frame(width: 40, height: 40)
                                            .background(BallastTheme.steelBlue(for: scheme).opacity(0.14), in: .circle)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("Sleep Regularity")
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.primary)
                                            Text("14-day schedule consistency")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Text("\(Int(sri.rounded())) / 100")
                                            .font(.headline.monospacedDigit())
                                            .foregroundStyle(.primary)
                                        Image(systemName: "chevron.right")
                                            .font(.caption.bold())
                                            .foregroundStyle(.tertiary)
                                    }
                                    .ballastCard(cornerRadius: 18, padding: 14)
                                }
                                .buttonStyle(.plain)
                            }

                            if !report.points.isEmpty {
                                recoveryAndStrainChart(report.points)
                                hrvChart(report)
                            }

                            if state.config.vitalsOutlierDiscovery, let vitals = report.vitals {
                                VitalsPatternsCard(report: vitals)
                            }
                        }
                        .padding(16)
                    }
                    .background(BallastTheme.canvas(for: scheme))
                } else if state.trendsReport == nil && !state.trendsUnavailable && state.snapshotError == nil {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(BallastTheme.canvas(for: scheme))
                } else {
                    ScrollView {
                        VStack(spacing: 16) {
                            MedicalConditionsCard(state: state)
                            ContentUnavailableView(
                                "No Trend History Yet",
                                systemImage: "heart.fill",
                                description: Text("Sync Apple Health from Today to see your biomarkers and trends.")
                            )
                            .padding(.top, 24)
                        }
                        .padding(16)
                    }
                    .background(BallastTheme.canvas(for: scheme))
                }
            }
            .navigationTitle("Biology")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", systemImage: "gearshape") { state.openSettings() }
                }
            }
            .task(id: [selectedWindowDays, state.reportRevision]) { await state.reloadTrends(days: selectedWindowDays) }
        }
    }

    // MARK: - Precision Marine 3-Zone Aging Pace Gauge & Pillars

    private func healthspanHeroCard(_ healthspan: HealthspanAssessment) -> some View {
        // paceIndex in [-1, +1]: negative = slower aging (favorable), 0 = chronological 1.0x, positive = faster aging.
        let paceMultiplier = max(0.50, min(1.50, 1.0 + healthspan.paceIndex * 0.5))
        let fraction = max(0.04, min(0.96, (paceMultiplier - 0.50) / 1.0))
        let accent = paceColor(healthspan.paceIndex)
        let seafoam = BallastTheme.seafoam(for: scheme)
        let brass = BallastTheme.brass(for: scheme)
        let coral = BallastTheme.coral(for: scheme)
        let directionLabel: String = if healthspan.paceIndex <= -0.25 {
            "Slower Aging"
        } else if healthspan.paceIndex >= 0.25 {
            "Faster Aging"
        } else {
            "Steady Pace"
        }

        return VStack(spacing: 14) {
            VStack(spacing: 6) {
                HStack {
                    Text("AGING PACE")
                        .font(.caption.weight(.bold))
                        .tracking(1.0)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(healthspan.daysAnalyzed)d baseline")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                ZStack {
                    Canvas { context, size in
                        let center = CGPoint(x: size.width / 2, y: size.height * 0.66)
                        let r = min(size.width * 0.42, size.height * 0.58)
                        guard r > 24 else { return }
                        let startDeg = 160.0
                        let spanDeg = 220.0

                        func angle(_ f: Double) -> Angle { .degrees(startDeg + f * spanDeg) }

                        // Graduated marine instrument bezel ticks
                        for i in 0...40 {
                            let f = Double(i) / 40.0
                            let rad = angle(f).radians
                            let isCenter = i == 20
                            let isMajor = i.isMultiple(of: 10)
                            let inner = r - (isCenter ? 13 : (isMajor ? 10 : 7))
                            var tick = Path()
                            tick.move(to: CGPoint(x: center.x + inner * cos(rad), y: center.y + inner * sin(rad)))
                            tick.addLine(to: CGPoint(x: center.x + r * cos(rad), y: center.y + r * sin(rad)))
                            context.stroke(
                                tick,
                                with: .color(isCenter ? Color.primary.opacity(0.65) : Color.primary.opacity(isMajor ? 0.30 : 0.13)),
                                style: StrokeStyle(lineWidth: isCenter ? 2.2 : 1.2, lineCap: .round)
                            )
                        }

                        // Three semantic calibration bands: Slower (seafoam) · Baseline (brass) · Faster (coral)
                        let bandRadius = r - 20
                        let segments: [(Double, Double, Color)] = [
                            (0.00, 0.38, seafoam),
                            (0.41, 0.59, brass),
                            (0.62, 1.00, coral)
                        ]
                        for (a, b, col) in segments {
                            var arc = Path()
                            arc.addArc(center: center, radius: bandRadius, startAngle: angle(a), endAngle: angle(b), clockwise: false)
                            context.stroke(arc, with: .color(col.opacity(scheme == .dark ? 0.85 : 0.80)), style: StrokeStyle(lineWidth: 9, lineCap: .round))
                        }

                        // Live pointer jewel with outer halo
                        let pRad = angle(fraction).radians
                        let pt = CGPoint(x: center.x + bandRadius * cos(pRad), y: center.y + bandRadius * sin(pRad))
                        context.fill(Path(ellipseIn: CGRect(x: pt.x - 10, y: pt.y - 10, width: 20, height: 20)), with: .color(accent.opacity(0.32)))
                        context.fill(Path(ellipseIn: CGRect(x: pt.x - 6, y: pt.y - 6, width: 12, height: 12)), with: .color(BallastTheme.card(for: scheme)))
                        context.fill(Path(ellipseIn: CGRect(x: pt.x - 4.2, y: pt.y - 4.2, width: 8.4, height: 8.4)), with: .color(accent))
                    }
                    .frame(height: 162)

                    VStack(spacing: 4) {
                        Text(String(format: "%.2f×", paceMultiplier))
                            .font(.system(size: 38, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.primary)

                        Text(directionLabel)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3)
                            .background(accent.opacity(0.14), in: Capsule())
                    }
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    .offset(y: 16)
                }

                Text(String(format: "Index %+.2f · 1.00× is baseline", healthspan.paceIndex))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.top, -4)

                HStack {
                    Label("SLOWER", systemImage: "arrow.down.right")
                        .foregroundStyle(seafoam)
                    Spacer()
                    Text("1.0×")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Label("FASTER", systemImage: "arrow.up.right")
                        .foregroundStyle(coral)
                }
                .font(.caption2.weight(.bold).monospacedDigit())
                .padding(.horizontal, 14)
                .padding(.top, 2)
            }
            .frame(maxWidth: .infinity)
            .ballastCard(cornerRadius: 22, padding: 16)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Aging Pace")
            .accessibilityValue(String(format: "%.2f times chronological baseline, %@, %d day baseline", paceMultiplier, directionLabel, healthspan.daysAnalyzed))

            if !healthspan.pillars.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Healthspan Pillars")
                        .font(.headline.weight(.bold))
                        .padding(.horizontal, 2)

                    ForEach(healthspan.pillars) { pillar in
                        pillarRow(pillar)
                    }
                }
            }
        }
    }

    private func pillarRow(_ pillar: HealthspanPillar) -> some View {
        let color: Color = switch pillar.direction {
        case .positive: BallastInk.emerald(for: scheme)
        case .negative: BallastInk.amber(for: scheme)
        case .neutral: .secondary
        }
        let ringProgress: Double = switch pillar.direction {
        case .positive: 0.78
        case .neutral: 0.50
        case .negative: 0.30
        }

        return DisclosureGroup {
            VStack(alignment: .leading, spacing: 10) {
                if let prior = pillar.prior60d, prior > 0 || pillar.current30d > 0 {
                    DualComparisonBar(
                        primaryLabel: "Last 30 days",
                        primaryValue: pillar.current30d,
                        primaryText: formatPillarValue(pillar.current30d, pillar: pillar),
                        primaryColor: color,
                        secondaryLabel: "Prior 60 days",
                        secondaryValue: prior,
                        secondaryText: formatPillarValue(prior, pillar: pillar),
                        secondaryColor: .secondary.opacity(0.65)
                    )
                }
                Text(pillar.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.top, 8)
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .stroke(Color.primary.opacity(0.10), lineWidth: 4.5)
                    Circle()
                        .trim(from: 0, to: ringProgress)
                        .stroke(color, style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Image(systemName: pillarIcon(pillar.name))
                        .font(.caption.bold())
                        .foregroundStyle(color)
                }
                .frame(width: 40, height: 40)

                VStack(alignment: .leading, spacing: 2) {
                    Text(pillarDisplayName(pillar.name))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    if let delta = pillar.deltaPercent {
                        Text(String(format: "%+.1f%% vs prior baseline", delta))
                            .font(.caption.weight(.medium).monospacedDigit())
                            .foregroundStyle(color)
                    } else {
                        Text(formatPillarValue(pillar.current30d, pillar: pillar))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
            }
        }
        .tint(.secondary)
        .ballastCard(cornerRadius: 18, padding: 13)
    }

    // MARK: - Body Biomarkers Section (Weight, Lean Mass, Body Fat, Waist — IMG_8818, #7)

    private func bodyBiomarkersSection(_ snapshot: BodyTrendSnapshot) -> some View {
        let order = ["weight", "leanMass", "bodyFat", "waist", "bmi"]
        let metrics = snapshot.metrics
            .filter { $0.latest != nil }
            .sorted { (order.firstIndex(of: $0.id) ?? 99) < (order.firstIndex(of: $1.id) ?? 99) }

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Body Biomarkers")
                    .font(.headline.weight(.bold))
                Spacer()
                if state.tabs.contains(.weight) {
                    Button("Open Weight") { state.selectedTab = .weight }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(BallastInk.emerald(for: scheme))
                }
            }
            .padding(.horizontal, 2)

            ForEach(metrics) { metric in
                if let latest = metric.latest {
                    let values = metric.points.map(\.trendValue)
                    let delta = (values.last ?? 0) - (values.first ?? 0)
                    let (statusText, icon, color) = trendBadge(delta: delta, threshold: metric.id == "weight" ? 0.15 : 0.2)
                    Button {
                        if state.tabs.contains(.weight) { state.selectedTab = .weight }
                    } label: {
                        BiomarkerSparklineRow(
                            title: metric.label,
                            valueText: metric.formatted(latest.trendValue),
                            statusText: statusText,
                            statusIcon: icon,
                            statusColor: color,
                            values: values,
                            lineColor: bodyMetricColor(metric.id)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Physiology Biomarkers Sparklines (Recovery, HRV, RHR, Sleep — IMG_8806)

    private func physiologyBiomarkersSection(_ report: BallastTrendsReport) -> some View {
        let recValues = report.points.compactMap { $0.recoveryScore.map(Double.init) }
        let hrvValues = report.points.compactMap(\.hrvMs)
        let rhrValues = report.points.compactMap(\.restingHeartRateBPM)
        let sleepValues = report.points.compactMap(\.sleepHours)

        return VStack(alignment: .leading, spacing: 10) {
            Text("Physiology Biomarkers")
                .font(.headline.weight(.bold))
                .padding(.horizontal, 2)

            if let last = recValues.last {
                let avg = recValues.reduce(0, +) / Double(recValues.count)
                let (status, icon, col) = levelBadge(value: last, baseline: avg, higherIsBetter: true, tolerance: 8)
                let series = report.points.compactMap { pt -> MetricSeriesPoint? in
                    guard let d = BulkheadHealthCodec.date(fromDayString: pt.day), let v = pt.recoveryScore else { return nil }
                    return MetricSeriesPoint(day: pt.day, date: d, value: Double(v), isFlagged: v < 34)
                }
                NavigationLink {
                    BiologyMetricDetailView(
                        title: "Recovery Score",
                        icon: "gauge.with.dots.needle.67percent",
                        unit: "%",
                        points: series,
                        tint: BallastTheme.seafoam(for: scheme),
                        normalBand: 50...85,
                        yDomain: 0...100,
                        precision: 0,
                        higherIsBetter: true,
                        defaultWindowDays: selectedWindowDays
                    )
                } label: {
                    BiomarkerSparklineRow(
                        title: "Recovery Score",
                        valueText: "\(Int(last.rounded()))%",
                        statusText: status,
                        statusIcon: icon,
                        statusColor: col,
                        values: recValues,
                        lineColor: BulkheadPalette.gaugeEmerald,
                        normalBandFraction: 0.35...0.75
                    )
                }
                .buttonStyle(.plain)
            }

            if let last = hrvValues.last {
                let avg = hrvValues.reduce(0, +) / Double(hrvValues.count)
                let hrvCheck = state.cockpit?.healthMonitor.checks.first { $0.metric.hasPrefix("hrv") }
                let (status, icon, col) = hrvCheck.map { monitorStatusBadge($0.status) }
                    ?? levelBadge(value: last, baseline: avg, higherIsBetter: true, tolerance: max(3, avg * 0.15))
                let series = report.points.compactMap { pt -> MetricSeriesPoint? in
                    guard let d = BulkheadHealthCodec.date(fromDayString: pt.day), let v = pt.hrvMs else { return nil }
                    return MetricSeriesPoint(day: pt.day, date: d, value: v)
                }
                let hrvBand: ClosedRange<Double>? = avg > 0
                    ? (avg * 0.85)...(avg * 1.15)
                    : nil
                NavigationLink {
                    BiologyMetricDetailView(
                        title: "Resting HRV",
                        icon: "waveform.path.ecg",
                        unit: "ms",
                        points: series,
                        tint: BallastTheme.seafoam(for: scheme),
                        normalBand: hrvBand,
                        precision: 1,
                        higherIsBetter: true,
                        defaultWindowDays: selectedWindowDays
                    )
                } label: {
                    BiomarkerSparklineRow(
                        title: "Resting HRV",
                        valueText: String(format: "%.1f ms", last),
                        statusText: status,
                        statusIcon: icon,
                        statusColor: col,
                        values: hrvValues,
                        lineColor: .teal,
                        normalBandFraction: 0.30...0.72
                    )
                }
                .buttonStyle(.plain)
            }

            if let last = rhrValues.last {
                let avg = rhrValues.reduce(0, +) / Double(rhrValues.count)
                let rhrCheck = state.cockpit?.healthMonitor.checks.first { $0.metric == "resting_heart_rate" }
                let (status, icon, col) = rhrCheck.map { monitorStatusBadge($0.status) }
                    ?? levelBadge(value: last, baseline: avg, higherIsBetter: false, tolerance: 2.5)
                let series = report.points.compactMap { pt -> MetricSeriesPoint? in
                    guard let d = BulkheadHealthCodec.date(fromDayString: pt.day), let v = pt.restingHeartRateBPM else { return nil }
                    return MetricSeriesPoint(day: pt.day, date: d, value: v)
                }
                NavigationLink {
                    BiologyMetricDetailView(
                        title: "Resting HR",
                        icon: "heart.fill",
                        unit: "bpm",
                        points: series,
                        tint: BallastTheme.coral(for: scheme),
                        normalBand: (avg - 2.5)...(avg + 2.5),
                        precision: 1,
                        higherIsBetter: false,
                        defaultWindowDays: selectedWindowDays
                    )
                } label: {
                    BiomarkerSparklineRow(
                        title: "Resting HR",
                        valueText: String(format: "%.1f bpm", last),
                        statusText: status,
                        statusIcon: icon,
                        statusColor: col,
                        values: rhrValues,
                        lineColor: .pink,
                        normalBandFraction: 0.28...0.68
                    )
                }
                .buttonStyle(.plain)
            }

            if let last = sleepValues.last {
                let goal = state.config.sleepGoalHours
                let (status, icon, col) = levelBadge(value: last, baseline: goal, higherIsBetter: true, tolerance: 0.5)
                let mins = Int((last * 60).rounded())
                let series = report.points.compactMap { pt -> MetricSeriesPoint? in
                    guard let d = BulkheadHealthCodec.date(fromDayString: pt.day), let v = pt.sleepHours else { return nil }
                    return MetricSeriesPoint(day: pt.day, date: d, value: v)
                }
                NavigationLink {
                    BiologyMetricDetailView(
                        title: "Sleep Duration",
                        icon: "moon.fill",
                        unit: "h",
                        points: series,
                        tint: BallastTheme.steelBlue(for: scheme),
                        normalBand: (goal - 0.5)...(goal + 0.75),
                        precision: 1,
                        higherIsBetter: true,
                        defaultWindowDays: selectedWindowDays
                    )
                } label: {
                    BiomarkerSparklineRow(
                        title: "Sleep Duration",
                        valueText: "\(mins / 60)h \(mins % 60)m",
                        statusText: status,
                        statusIcon: icon,
                        statusColor: col,
                        values: sleepValues,
                        lineColor: .indigo,
                        normalBandFraction: 0.40...0.80
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func trendBadge(delta: Double, threshold: Double) -> (String, String, Color) {
        if delta < -threshold { return ("Decreasing", "arrow.down.circle.fill", .secondary) }
        if delta > threshold { return ("Increasing", "arrow.up.circle.fill", .secondary) }
        return ("Steady", "equal.circle.fill", BallastInk.emerald(for: scheme))
    }

    private func monitorStatusBadge(_ status: BiomarkerRangeStatus) -> (String, String, Color) {
        switch status {
        case .inRange: ("Normal", "checkmark.circle.fill", BallastInk.emerald(for: scheme))
        case .cycleExpected: ("Cycle", "checkmark.circle.fill", BallastInk.emerald(for: scheme))
        case .elevated: ("Higher", "arrow.up.circle.fill", BallastInk.amber(for: scheme))
        case .depressed: ("Lower", "arrow.down.circle.fill", BallastInk.amber(for: scheme))
        }
    }

    private func formatPillarValue(_ value: Double, pillar: HealthspanPillar) -> String {
        if pillar.name.lowercased() == "weekly_exercise" {
            return "\(Int(value.rounded())) \(pillar.unit)"
        }
        return formatMetricUnit(String(format: "%.1f", value), unit: pillar.unit)
    }

    private func levelBadge(value: Double, baseline: Double, higherIsBetter: Bool, tolerance: Double) -> (String, String, Color) {
        let diff = value - baseline
        if abs(diff) <= tolerance { return ("Normal", "checkmark.circle.fill", BallastInk.emerald(for: scheme)) }
        let favorable = higherIsBetter ? diff > 0 : diff < 0
        let positive = BallastInk.emerald(for: scheme)
        let warning = BallastInk.amber(for: scheme)
        if diff > 0 {
            return ("Above normal", "arrow.up.circle.fill", favorable ? positive : warning)
        }
        return ("Below normal", "arrow.down.circle.fill", favorable ? positive : warning)
    }

    private func bodyMetricColor(_ id: String) -> Color {
        switch id {
        case "weight": BallastTheme.seafoam(for: scheme)
        case "leanMass": BallastTheme.steelBlue(for: scheme)
        case "bodyFat": BallastTheme.brass(for: scheme)
        case "waist": BallastTheme.coral(for: scheme)
        default: BallastTheme.seafoam(for: scheme)
        }
    }

    // MARK: - Multi-Day Charts

    private func chartKey(_ name: String, color: Color, dashed: Bool) -> some View {
        HStack(spacing: 6) {
            Path { line in
                line.move(to: CGPoint(x: 0, y: 2))
                line.addLine(to: CGPoint(x: 20, y: 2))
            }
            .stroke(color, style: StrokeStyle(lineWidth: 3, dash: dashed ? [4, 3] : []))
            .frame(width: 20, height: 4)
            Text(name).font(.subheadline.weight(.semibold))
        }
    }

    private func recoveryAndStrainChart(_ points: [DailyTrendPoint]) -> some View {
        let dated: [(point: DailyTrendPoint, date: Date)] = points.compactMap { pt in
            guard let d = BulkheadHealthCodec.date(fromDayString: pt.day) else { return nil }
            return (pt, d)
        }
        let scrubbed = scrubbedRecoveryDate.flatMap { sel in
            dated.min { abs($0.date.timeIntervalSince(sel)) < abs($1.date.timeIntervalSince(sel)) }
        }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                let legend = textSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                    : AnyLayout(HStackLayout(spacing: 18))
                legend {
                    chartKey("Recovery", color: BulkheadPalette.gaugeEmerald, dashed: false)
                    chartKey("Strain", color: BulkheadPalette.marineBrass, dashed: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                if let scrubbed {
                    let recTxt = scrubbed.point.recoveryScore.map { "\($0)%" } ?? "—"
                    Text("\(scrubbed.date.formatted(.dateTime.month(.abbreviated).day())) · \(recTxt) / \(scrubbed.point.strainScore)")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(BallastTheme.seafoam(for: scheme))
                }
            }

            let xTicks = balancedDateAxisTicks(dates: dated.map(\.date), maxCount: 4)
            let xDomain = paddedDateDomain(for: dated.map(\.date), fraction: 0.04)
            Chart {
                ForEach(dated, id: \.point.id) { item in
                    if let rec = item.point.recoveryScore {
                        AreaMark(
                            x: .value("Date", item.date),
                            y: .value("Recovery", rec)
                        )
                        .foregroundStyle(
                            LinearGradient(
                                colors: [BulkheadPalette.gaugeEmerald.opacity(0.28), BulkheadPalette.gaugeEmerald.opacity(0.02)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .interpolationMethod(.monotone)

                        LineMark(
                            x: .value("Date", item.date),
                            y: .value("Recovery", rec),
                            series: .value("Metric", "Recovery")
                        )
                        .foregroundStyle(BulkheadPalette.gaugeEmerald)
                        .lineStyle(StrokeStyle(lineWidth: 2.2))
                        .interpolationMethod(.monotone)
                    }

                    LineMark(
                        x: .value("Date", item.date),
                        y: .value("Strain", item.point.strainScore),
                        series: .value("Metric", "Strain")
                    )
                    .foregroundStyle(BulkheadPalette.marineBrass)
                    .lineStyle(StrokeStyle(lineWidth: 1.8, dash: [4, 3]))
                    .interpolationMethod(.monotone)
                }

                if let scrubbed {
                    RuleMark(x: .value("Selected", scrubbed.date))
                        .foregroundStyle(Color.primary.opacity(0.35))
                        .lineStyle(StrokeStyle(lineWidth: 1.2, dash: [3, 3]))
                }
            }
            .chartPlotStyle { $0.clipped() }
            .chartYScale(domain: 0...100)
            .chartXScale(domain: xDomain)
            .chartXSelection(value: $scrubbedRecoveryDate)
            .chartXAxis {
                AxisMarks(values: xTicks) { value in
                    AxisGridLine()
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
            .frame(height: 180)
        }
        .ballastCard(cornerRadius: 20, padding: 14)
    }

    private func hrvChart(_ report: BallastTrendsReport) -> some View {
        let hrvPoints: [(point: DailyTrendPoint, date: Date, hrv: Double)] = report.points.compactMap { pt in
            guard let d = BulkheadHealthCodec.date(fromDayString: pt.day), let v = pt.hrvMs else { return nil }
            return (pt, d, v)
        }
        let scrubbed = scrubbedHRVDate.flatMap { sel in
            hrvPoints.min { abs($0.date.timeIntervalSince(sel)) < abs($1.date.timeIntervalSince(sel)) }
        }
        let series = state.config.vitalsOutlierDiscovery ? report.vitals?.series ?? [] : []
        let markedDays = Set(series.filter { $0.metric.hasPrefix("hrv_") }.flatMap { signal in
            signal.markers.map { signal.metric + $0.day }
        })
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Nocturnal HRV", systemImage: "waveform.path.ecg")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if let scrubbed {
                    Text("\(scrubbed.date.formatted(.dateTime.month(.abbreviated).day())) · \(Int(scrubbed.hrv.rounded())) ms")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(.cyan)
                } else if let latestHRV = hrvPoints.last?.hrv {
                    Text("\(Int(latestHRV.rounded())) ms")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(BallastInk.emerald(for: scheme))
                }
            }

            if hrvPoints.isEmpty {
                Text("No HRV samples in window.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                let hrvXTicks = balancedDateAxisTicks(dates: hrvPoints.map(\.date), maxCount: 4)
                let hrvXDomain = paddedDateDomain(for: hrvPoints.map(\.date), fraction: 0.04)
                Chart {
                    ForEach(hrvPoints, id: \.point.id) { item in
                        let marked = markedDays.contains((item.point.hrvSeries ?? "") + item.point.day)
                        LineMark(
                            x: .value("Date", item.date),
                            y: .value("HRV (ms)", item.hrv),
                            series: .value("Source", item.point.hrvSeries ?? "HRV")
                        )
                        .foregroundStyle(Color.cyan)
                        .lineStyle(StrokeStyle(lineWidth: 2.2))
                        .interpolationMethod(.monotone)

                        PointMark(
                            x: .value("Date", item.date),
                            y: .value("HRV (ms)", item.hrv)
                        )
                        .foregroundStyle(marked ? Color.orange : Color.cyan)
                        .symbolSize(marked ? 48 : 16)
                    }
                    if let scrubbed {
                        RuleMark(x: .value("Selected", scrubbed.date))
                            .foregroundStyle(Color.cyan.opacity(0.45))
                            .lineStyle(StrokeStyle(lineWidth: 1.2, dash: [3, 3]))
                    }
                }
                .chartPlotStyle { $0.clipped() }
                .chartXScale(domain: hrvXDomain)
                .chartXSelection(value: $scrubbedHRVDate)
                .chartXAxis {
                    AxisMarks(values: hrvXTicks) { value in
                        AxisGridLine()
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
                .frame(height: 150)
                if !markedDays.isEmpty {
                    Label("Unusual nights", systemImage: "circle.fill")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
        }
        .ballastCard(cornerRadius: 20, padding: 14)
    }

    private func paceColor(_ pace: Double) -> Color {
        if pace <= -0.25 { return BallastTheme.seafoam(for: scheme) }
        if pace >= 0.25 { return BallastTheme.coral(for: scheme) }
        return BallastTheme.brass(for: scheme)
    }

    private func pillarDisplayName(_ raw: String) -> String {
        switch raw.lowercased() {
        case "vo2max": return "VO₂ Max"
        case "resting_heart_rate": return "Resting Heart Rate"
        case "weekly_exercise": return "Weekly Exercise"
        case "sleep_duration": return "Sleep Duration"
        case "body_fat": return "Body Fat"
        default: return raw.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    private func pillarIcon(_ raw: String) -> String {
        switch raw.lowercased() {
        case "vo2max": return "heart.fill"
        case "resting_heart_rate": return "waveform.path.ecg"
        case "weekly_exercise": return "figure.run"
        case "sleep_duration": return "moon.fill"
        case "body_fat": return "scalemass.fill"
        default: return "sparkles"
        }
    }
}

struct BiologyMetricDetailView: View {
    let title: String
    let icon: String
    let unit: String
    let points: [MetricSeriesPoint]
    let tint: Color
    var normalBand: ClosedRange<Double>? = nil
    var yDomain: ClosedRange<Double>? = nil
    var precision: Int = 1
    var higherIsBetter: Bool? = nil
    var defaultWindowDays: Int = 30
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let validPoints = points.filter { $0.value.isFinite }
        let options = validPoints.count > 30 ? [7, 30, 60] : [7, 14, 30]
        let resolvedDefault = options.contains(defaultWindowDays) ? defaultWindowDays : (options.last ?? 30)
        ScrollView {
            VStack(spacing: 16) {
                BaselineRangeChart(
                    title: title,
                    icon: icon,
                    unit: unit,
                    points: validPoints,
                    tint: tint,
                    normalBand: normalBand,
                    yDomainOverride: yDomain,
                    precision: precision,
                    higherIsBetter: higherIsBetter,
                    windowOptions: options,
                    defaultWindowDays: resolvedDefault,
                    chartHeight: 210
                )

                if validPoints.count >= 10 {
                    let recent7 = Array(validPoints.suffix(7))
                    let prior7 = Array(validPoints.dropLast(7).suffix(7))
                    if recent7.count >= 3 && prior7.count >= 3 {
                        let recentAvg = recent7.map(\.value).reduce(0, +) / Double(recent7.count)
                        let priorAvg = prior7.map(\.value).reduce(0, +) / Double(prior7.count)
                        let delta = recentAvg - priorAvg
                        let pct = priorAvg > 0.001 ? (delta / priorAvg) * 100.0 : nil
                        let shiftGood: Bool? = higherIsBetter.map { $0 ? delta >= 0 : delta <= 0 }
                        let shiftTint: Color = switch shiftGood {
                        case true?: BallastTheme.seafoam(for: scheme)
                        case false?: BallastTheme.brass(for: scheme)
                        case nil: tint
                        }
                        let fmt: (Double) -> String = { v in
                            guard v.isFinite else { return "—" }
                            let num = precision == 0
                                ? (Int(exactly: v.rounded()).map(String.init) ?? String(format: "%.0f", v))
                                : String(format: "%.\(precision)f", v)
                            return formatMetricUnit(num, unit: unit)
                        }
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text("7-Day Shift")
                                    .font(.headline.weight(.bold))
                                Spacer()
                                let sign = delta >= 0 ? "+" : "−"
                                let deltaCore = formatMetricUnit(
                                    precision == 0 ? (Int(exactly: abs(delta).rounded()).map(String.init) ?? String(format: "%.0f", abs(delta))) : String(format: "%.\(precision)f", abs(delta)),
                                    unit: unit
                                )
                                let pctPart = pct.map { p in
                                    let ps = p >= 0 ? "+" : "−"
                                    return " (\(ps)\(String(format: "%.1f%%", abs(p))))"
                                } ?? ""
                                Text("\(sign)\(deltaCore)\(pctPart)")
                                    .font(.caption2.weight(.bold).monospacedDigit())
                                    .foregroundStyle(shiftTint)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(shiftTint.opacity(0.14), in: Capsule())
                            }
                            DualComparisonBar(
                                primaryLabel: "Last 7 days",
                                primaryValue: recentAvg,
                                primaryText: fmt(recentAvg),
                                primaryColor: tint,
                                secondaryLabel: "Prior 7 days",
                                secondaryValue: priorAvg,
                                secondaryText: fmt(priorAvg),
                                secondaryColor: .secondary.opacity(0.65)
                            )
                        }
                        .ballastCard(cornerRadius: 20, padding: 16)
                    }
                }

                if let latest = validPoints.last?.value,
                   let band = normalBand,
                   band.lowerBound.isFinite,
                   band.upperBound.isFinite,
                   band.upperBound > band.lowerBound {
                    let vals = validPoints.map(\.value)
                    let minV = min(vals.min() ?? band.lowerBound, band.lowerBound)
                    let maxV = max(vals.max() ?? band.upperBound, band.upperBound)
                    let span = max(0.01, maxV - minV)
                    let fmt: (Double) -> String = { v in
                        guard v.isFinite else { return "—" }
                        let num = precision == 0
                            ? (Int(exactly: v.rounded()).map(String.init) ?? String(format: "%.0f", v))
                            : String(format: "%.\(precision)f", v)
                        return formatMetricUnit(num, unit: unit)
                    }
                    let inBand = band.contains(latest)
                    let statusCol = inBand ? BallastTheme.seafoam(for: scheme) : BallastTheme.brass(for: scheme)
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("Personal Range")
                                .font(.headline.weight(.bold))
                            Spacer()
                            Text(inBand ? "Within Normal" : (latest > band.upperBound ? "Above Normal" : "Below Normal"))
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(statusCol)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(statusCol.opacity(0.14), in: Capsule())
                        }
                        TargetZoneGaugeBar(
                            valueFraction: (latest - minV) / span,
                            zoneRange: ((band.lowerBound - minV) / span)...((band.upperBound - minV) / span),
                            tint: statusCol,
                            leftLabel: fmt(minV),
                            centerLabel: "Normal \(fmt(band.lowerBound))–\(fmt(band.upperBound))",
                            rightLabel: fmt(maxV)
                        )
                    }
                    .ballastCard(cornerRadius: 20, padding: 16)
                }
            }
            .padding(16)
        }
        .background(BallastTheme.canvas(for: scheme))
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
