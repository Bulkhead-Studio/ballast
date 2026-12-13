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
                                            .foregroundStyle(.indigo)
                                            .frame(width: 40, height: 40)
                                            .background(Color.indigo.opacity(0.14), in: .circle)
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
                    .background(Color(uiColor: .systemGroupedBackground))
                } else if state.trendsReport == nil && !state.trendsUnavailable && state.snapshotError == nil {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(uiColor: .systemGroupedBackground))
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
                    .background(Color(uiColor: .systemGroupedBackground))
                }
            }
            .navigationTitle("Biology")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Settings", systemImage: "gearshape") { state.openSettings() }
                }
            }
            .task(id: [selectedWindowDays, state.reportRevision]) { await state.reloadTrends(days: selectedWindowDays) }
        }
    }

    // MARK: - Hero Healthspan Dial + Pillar Rows (IMG_8817 / IMG_8818)

    private func healthspanHeroCard(_ healthspan: HealthspanAssessment) -> some View {
        let accent = paceColor(healthspan.paceIndex)
        let normalized = max(0.05, min(0.95, 0.5 - healthspan.paceIndex * 0.45))

        return VStack(spacing: 14) {
            VStack(spacing: 8) {
                Text("Healthspan Pace")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)

                ZStack {
                    Canvas { context, size in
                        let center = CGPoint(x: size.width / 2, y: size.height * 0.48)
                        let r = min(size.width, size.height) * 0.44
                        for i in 0...44 {
                            let f = Double(i) / 44.0
                            let deg = 140.0 + f * 260.0
                            let rad = deg * .pi / 180
                            var tick = Path()
                            tick.move(to: CGPoint(x: center.x + (r - 8) * cos(rad), y: center.y + (r - 8) * sin(rad)))
                            tick.addLine(to: CGPoint(x: center.x + r * cos(rad), y: center.y + r * sin(rad)))
                            context.stroke(
                                tick,
                                with: .color(Color.primary.opacity(i.isMultiple(of: 4) ? 0.30 : 0.12)),
                                style: StrokeStyle(lineWidth: 1.3, lineCap: .round)
                            )
                        }
                        var track = Path()
                        track.addArc(center: center, radius: r - 18, startAngle: .degrees(140), endAngle: .degrees(400), clockwise: false)
                        context.stroke(track, with: .color(Color.primary.opacity(0.10)), style: StrokeStyle(lineWidth: 9, lineCap: .round))

                        var activeArc = Path()
                        activeArc.addArc(center: center, radius: r - 18, startAngle: .degrees(140), endAngle: .degrees(140 + normalized * 260), clockwise: false)
                        context.stroke(activeArc, with: .color(accent), style: StrokeStyle(lineWidth: 9, lineCap: .round))
                    }
                    .frame(width: 196, height: 170)

                    VStack(spacing: 3) {
                        Text(String(format: "%+.2f", healthspan.paceIndex))
                            .font(.system(size: 36, weight: .bold, design: .rounded))
                            .monospacedDigit()
                        Text(healthspan.paceLabel)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(accent)
                        Text("\(healthspan.daysAnalyzed)d baseline")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .offset(y: -4)
                }
            }
            .frame(maxWidth: .infinity)
            .ballastCard(cornerRadius: 22, padding: 16)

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
        case "weight": BulkheadPalette.gaugeEmerald
        case "leanMass": .teal
        case "bodyFat": .blue
        case "waist": .indigo
        default: .cyan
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
        if pace <= -0.25 { return BallastInk.emerald(for: scheme) }
        if pace >= 0.25 { return BallastInk.amber(for: scheme) }
        return .secondary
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
