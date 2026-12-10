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

    var body: some View {
        NavigationStack {
            Group {
                if let report = state.trendsReport, !report.points.isEmpty {
                    ScrollView {
                        VStack(spacing: 16) {
                            Picker("Window", selection: $selectedWindowDays) {
                                Text("7D").tag(7)
                                Text("30D").tag(30)
                                Text("60D").tag(60)
                            }
                            .pickerStyle(.segmented)
                            .onChange(of: selectedWindowDays) { _, newValue in
                                Task { await state.reloadTrends(days: newValue) }
                            }

                            if report.sleepRegularityIndex != nil || report.latestACWR != nil {
                                circadianAndLoadCard(report)
                            }

                            recoveryAndStrainChart(report.points)

                            hrvAndRHRChart(report.points)

                            if state.config.scopes.healthspan, let healthspan = report.healthspan {
                                healthspanCard(healthspan)
                            }

                            if !report.personalRecords.isEmpty {
                                personalRecordsCard(report.personalRecords)
                            }
                        }
                        .padding(16)
                    }
                } else {
                    ContentUnavailableView(
                        "No Trend History Yet",
                        systemImage: "chart.xyaxis.line",
                        description: Text("Sync Apple Health or load sample data on the Cockpit tab to view Recovery, HRV, and Healthspan trends.")
                    )
                }
            }
            .navigationTitle("Trends")
        }
    }

    private func circadianAndLoadCard(_ report: BallastTrendsReport) -> some View {
        HStack(spacing: 12) {
            if let sri = report.sleepRegularityIndex {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Sleep Regularity", systemImage: "moon.stars.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(String(format: "%.0f / 100", sri))
                        .font(.title3.weight(.bold).monospacedDigit())
                        .foregroundStyle(sri >= 75 ? BulkheadPalette.gaugeEmerald : BulkheadPalette.marineBrass)
                    Text("Phillips 14d SRI")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: BulkheadMetrics.cardCornerRadius, style: .continuous))
            }

            if let acwr = report.latestACWR {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Workload ACWR", systemImage: "flame.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(String(format: "%.2f", acwr.ratio))
                        .font(.title3.weight(.bold).monospacedDigit())
                        .foregroundStyle(acwrColor(acwr.status))
                    Text(acwr.status.displayLabel)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: BulkheadMetrics.cardCornerRadius, style: .continuous))
            }
        }
    }

    private func acwrColor(_ status: ACWRStatus) -> Color {
        switch status {
        case .sweetSpot: BulkheadPalette.gaugeEmerald
        case .taper, .calibrating: .secondary
        case .overreaching: BulkheadPalette.marineBrass
        case .spike: .red
        }
    }

    private func recoveryAndStrainChart(_ points: [DailyTrendPoint]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Recovery vs Strain", systemImage: "chart.line.uptrend.xyaxis")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                HStack(spacing: 10) {
                    Label("Rec", systemImage: "circle.fill")
                        .foregroundStyle(BulkheadPalette.gaugeEmerald)
                    Label("Strain", systemImage: "circle.fill")
                        .foregroundStyle(BulkheadPalette.marineBrass)
                }
                .font(.caption2)
            }

            Chart {
                ForEach(points) { pt in
                    if let dayDate = parseDay(pt.day) {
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

    private func hrvAndRHRChart(_ points: [DailyTrendPoint]) -> some View {
        let hrvPoints = points.filter { $0.hrvMs != nil }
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
                    if let dayDate = parseDay(pt.day), let hrv = pt.hrvMs {
                        LineMark(
                            x: .value("Date", dayDate, unit: .day),
                            y: .value("HRV (ms)", hrv)
                        )
                        .foregroundStyle(Color.cyan)
                        .lineStyle(StrokeStyle(lineWidth: 2.2))
                        .interpolationMethod(.catmullRom)

                        PointMark(
                            x: .value("Date", dayDate, unit: .day),
                            y: .value("HRV (ms)", hrv)
                        )
                        .foregroundStyle(Color.cyan)
                        .symbolSize(16)
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 5)) { _ in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                    }
                }
                .frame(height: 150)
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
                HStack {
                    Image(systemName: pillar.direction == .positive ? "arrow.up.right.circle.fill" : (pillar.direction == .negative ? "arrow.down.right.circle.fill" : "minus.circle.fill"))
                        .foregroundStyle(pillar.direction == .positive ? BulkheadPalette.gaugeEmerald : (pillar.direction == .negative ? BulkheadPalette.marineBrass : .secondary))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(pillarDisplayName(pillar.name))
                            .font(.caption.weight(.semibold))
                        Text(pillar.summary)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let delta = pillar.deltaPercent {
                        Text(String(format: "%+.1f%%", delta))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(pillar.direction == .positive ? BulkheadPalette.gaugeEmerald : .secondary)
                    }
                }
                .padding(.vertical, 2)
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

    private func parseDay(_ day: String) -> Date? {
        let parts = day.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let dayNum = Int(parts[2]) else { return nil }
        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = TimeZone(secondsFromGMT: 0)
        comps.year = year
        comps.month = month
        comps.day = dayNum
        return comps.date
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
