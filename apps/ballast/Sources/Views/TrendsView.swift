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
                                    List { SleepRegularityDetails(score: sri) }
                                        .navigationTitle("Sleep Regularity")
                                        .navigationBarTitleDisplayMode(.inline)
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

                        Text(String(format: "Index %+.2f · 1.00× is baseline", healthspan.paceIndex))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .offset(y: 22)
                }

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
            Text(pillar.summary)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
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
                        Text(String(format: "%.1f %@", pillar.current30d, pillar.unit))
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

            if let last = hrvValues.last {
                let avg = hrvValues.reduce(0, +) / Double(hrvValues.count)
                let (status, icon, col) = levelBadge(value: last, baseline: avg, higherIsBetter: true, tolerance: max(3, avg * 0.08))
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

            if let last = rhrValues.last {
                let avg = rhrValues.reduce(0, +) / Double(rhrValues.count)
                let (status, icon, col) = levelBadge(value: last, baseline: avg, higherIsBetter: false, tolerance: 2.0)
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

            if let last = sleepValues.last {
                let goal = state.config.sleepGoalHours
                let (status, icon, col) = levelBadge(value: last, baseline: goal, higherIsBetter: true, tolerance: 0.5)
                let mins = Int((last * 60).rounded())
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
        }
    }

    private func trendBadge(delta: Double, threshold: Double) -> (String, String, Color) {
        if delta < -threshold { return ("Decreasing", "arrow.down.circle.fill", .secondary) }
        if delta > threshold { return ("Increasing", "arrow.up.circle.fill", .secondary) }
        return ("Steady", "equal.circle.fill", BallastInk.emerald(for: scheme))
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
        VStack(alignment: .leading, spacing: 10) {
            let legend = textSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                : AnyLayout(HStackLayout(spacing: 18))
            legend {
                chartKey("Recovery", color: BulkheadPalette.gaugeEmerald, dashed: false)
                chartKey("Strain", color: BulkheadPalette.marineBrass, dashed: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            Chart {
                ForEach(points) { pt in
                    if let dayDate = BulkheadHealthCodec.date(fromDayString: pt.day) {
                        if let rec = pt.recoveryScore {
                            AreaMark(
                                x: .value("Date", dayDate, unit: .day),
                                y: .value("Recovery", rec)
                            )
                            .foregroundStyle(
                                LinearGradient(
                                    colors: [BulkheadPalette.gaugeEmerald.opacity(0.28), BulkheadPalette.gaugeEmerald.opacity(0.02)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .interpolationMethod(.catmullRom)

                            LineMark(
                                x: .value("Date", dayDate, unit: .day),
                                y: .value("Recovery", rec),
                                series: .value("Metric", "Recovery")
                            )
                            .foregroundStyle(BulkheadPalette.gaugeEmerald)
                            .lineStyle(StrokeStyle(lineWidth: 2.2))
                            .interpolationMethod(.catmullRom)
                        }

                        LineMark(
                            x: .value("Date", dayDate, unit: .day),
                            y: .value("Strain", pt.strainScore),
                            series: .value("Metric", "Strain")
                        )
                        .foregroundStyle(BulkheadPalette.marineBrass)
                        .lineStyle(StrokeStyle(lineWidth: 1.8, dash: [4, 3]))
                        .interpolationMethod(.catmullRom)
                    }
                }
            }
            .chartYScale(domain: 0...100)
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 5)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                }
            }
            .frame(height: 180)
        }
        .ballastCard(cornerRadius: 20, padding: 14)
    }

    private func hrvChart(_ report: BallastTrendsReport) -> some View {
        let hrvPoints = report.points.filter { $0.hrvMs != nil }
        let series = state.config.vitalsOutlierDiscovery ? report.vitals?.series ?? [] : []
        let markedDays = Set(series.filter { $0.metric.hasPrefix("hrv_") }.flatMap { signal in
            signal.markers.map { signal.metric + $0.day }
        })
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Nocturnal HRV", systemImage: "waveform.path.ecg")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if let latestHRV = hrvPoints.last?.hrvMs {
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
                Chart(hrvPoints) { pt in
                    if let dayDate = BulkheadHealthCodec.date(fromDayString: pt.day), let hrv = pt.hrvMs {
                        let marked = markedDays.contains((pt.hrvSeries ?? "") + pt.day)
                        LineMark(
                            x: .value("Date", dayDate, unit: .day),
                            y: .value("HRV (ms)", hrv),
                            series: .value("Source", pt.hrvSeries ?? "HRV")
                        )
                        .foregroundStyle(Color.cyan)
                        .lineStyle(StrokeStyle(lineWidth: 2.2))
                        .interpolationMethod(.catmullRom)

                        PointMark(
                            x: .value("Date", dayDate, unit: .day),
                            y: .value("HRV (ms)", hrv)
                        )
                        .foregroundStyle(marked ? Color.orange : Color.cyan)
                        .symbolSize(marked ? 48 : 16)
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 5)) { _ in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.month(.abbreviated).day())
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
