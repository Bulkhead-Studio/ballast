// TrendsView — Native Swift Charts multi-day Recovery/Strain/HRV/RHR trends, Healthspan, and Cardio PRs.
// INVARIANT: Pure read view over BallastTrendsReport computed by BallastCommandRouter.
// WHY: Replaces opaque graphs with auditable 7/30/60-day trajectories and longevity pillar deltas.

import SwiftUI
import Charts
import BulkheadUI
import BulkheadHealth

struct TrendsView: View {
    @Bindable var state: BallastAppState
    @State private var selectedWindowDays: Int = 30
    @Environment(\.dynamicTypeSize) private var textSize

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

                            if report.sleepRegularityIndex != nil || report.latestACWR != nil {
                                circadianAndLoadCard(report)
                            }

                            if !report.points.isEmpty {
                                recoveryAndStrainChart(report.points)
                            }
                            if let body = report.bodyTrends, body.isRobustMode == state.config.bodyOutlierDiscovery {
                                BodyTrendsCard(snapshot: body)
                            }
                            if !report.points.isEmpty {
                                hrvChart(report)
                            }
                            if state.config.vitalsOutlierDiscovery, let vitals = report.vitals {
                                VitalsPatternsCard(report: vitals)
                            }

                            if state.config.scopes.healthspan, let healthspan = report.healthspan {
                                healthspanCard(healthspan)
                            }

                            if !report.personalRecords.isEmpty {
                                personalRecordsCard(report.personalRecords)
                            }
                        }
                        .padding(16)
                    }
                } else if state.trendsReport == nil && !state.trendsUnavailable && state.snapshotError == nil {
                    ProgressView("Loading trends…")
                } else {
                    ContentUnavailableView(
                        "No Trend History Yet",
                        systemImage: "chart.xyaxis.line",
                        description: Text("Sync Apple Health from Today to see your trends.")
                    )
                }
            }
            .navigationTitle("Trends")
            .task(id: [selectedWindowDays, state.reportRevision]) { await state.reloadTrends(days: selectedWindowDays) }
        }
    }

    private func circadianAndLoadCard(_ report: BallastTrendsReport) -> some View {
        let layout = textSize >= .xLarge ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            if let sri = report.sleepRegularityIndex {
                NavigationLink {
                    List { SleepRegularityDetails(score: sri) }
                        .navigationTitle("Sleep Regularity")
                        .navigationBarTitleDisplayMode(.inline)
                } label: {
                    metricCard("Sleep Regularity", value: String(format: "%.0f / 100", sri),
                               detail: "Last 14 days", color: .blue)
                }
            }
            if let acwr = report.latestACWR {
                NavigationLink {
                    List { TrainingLoadDetails(load: acwr) }
                        .navigationTitle("Training Load")
                        .navigationBarTitleDisplayMode(.inline)
                } label: {
                    metricCard("Training Load", value: String(format: "%.2f×", acwr.ratio),
                               detail: acwr.status.displayLabel, color: acwrColor(acwr.status))
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func metricCard(_ title: String, value: String, detail: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title).font(.footnote.weight(.medium))
                Spacer(minLength: 2)
                Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.tertiary)
            }
            Text(value).font(.title2.bold().monospacedDigit())
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(.regularMaterial, in: .rect(cornerRadius: BulkheadMetrics.cardCornerRadius))
    }

    private func acwrColor(_ status: ACWRStatus) -> Color {
        switch status {
        case .sweetSpot: BulkheadPalette.gaugeEmerald
        case .taper, .calibrating: .secondary
        case .overreaching: BulkheadPalette.marineBrass
        case .spike: .red
        }
    }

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
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: BulkheadMetrics.cardCornerRadius, style: .continuous))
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
                        .foregroundStyle(BulkheadPalette.gaugeEmerald)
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
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: BulkheadMetrics.cardCornerRadius, style: .continuous))
    }

    private func healthspanCard(_ healthspan: HealthspanAssessment) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Healthspan Velocity", systemImage: "figure.walk.motion")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(healthspan.paceLabel) (\(String(format: "%+.2f", healthspan.paceIndex)))")
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(paceColor(healthspan.paceIndex).opacity(0.18), in: Capsule())
                    .foregroundStyle(paceColor(healthspan.paceIndex))
            }

            ForEach(healthspan.pillars) { pillar in
                DisclosureGroup {
                    Text(pillar.summary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    HStack {
                        Text(pillarDisplayName(pillar.name))
                            .font(.subheadline)
                        Spacer()
                        if let delta = pillar.deltaPercent {
                            let color: Color = switch pillar.direction {
                            case .positive: BulkheadPalette.gaugeEmerald
                            case .negative: BulkheadPalette.marineBrass
                            case .neutral: .secondary
                            }
                            Text(String(format: "%+.1f%%", delta))
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .padding(.horizontal, 9).padding(.vertical, 4)
                                .background(color.opacity(0.16), in: Capsule())
                        }
                    }
                    .frame(minHeight: 38)
                    .contentShape(Rectangle())
                }
            }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: BulkheadMetrics.cardCornerRadius, style: .continuous))
    }

    private func personalRecordsCard(_ records: [CardioPersonalRecord]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Cardio Personal Records", systemImage: "trophy.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(BulkheadPalette.marineBrass)

            ForEach(records) { pr in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(recordCategoryTitle(pr.category))
                            .font(.caption.weight(.semibold))
                        Text("\(pr.activityType.capitalized) · \(pr.achievedAt.formatted(date: .abbreviated, time: .omitted))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(formatPR(pr))
                        .font(.subheadline.weight(.bold).monospacedDigit())
                }
                .padding(.vertical, 2)
            }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: BulkheadMetrics.cardCornerRadius, style: .continuous))
    }

    private func paceColor(_ pace: Double) -> Color {
        if pace <= -0.25 { return BulkheadPalette.gaugeEmerald }
        if pace >= 0.25 { return BulkheadPalette.marineBrass }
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

    private func recordCategoryTitle(_ raw: String) -> String {
        switch raw.lowercased() {
        case "fastest_5k_pace": return "Fastest 5K Pace"
        case "fastest_10k_pace": return "Fastest 10K Pace"
        case "highest_avg_power": return "Peak Running Power"
        case "longest_distance": return "Longest Distance"
        default: return raw.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    private func formatPR(_ pr: CardioPersonalRecord) -> String {
        if pr.unit == "sec/km" {
            let total = Int(pr.value.rounded())
            return String(format: "%d:%02d/km", total / 60, total % 60)
        }
        return String(format: "%.1f %@", pr.value, pr.unit)
    }
}
