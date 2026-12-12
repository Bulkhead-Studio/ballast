// DiscoveryCards — Compact body trends, overnight patterns and their underlying observations.
// INVARIANT: Measured dots remain visible alongside estimates and temporary spikes.
// WHY: The day view needs one trend value. Additional measurements belong under disclosure.

import SwiftUI
import Charts
import BulkheadHealth
import BulkheadUI

extension BodyTrendMetric {
    var label: String {
        switch id {
        case "weight": "Body Mass"
        case "bodyFat": "Body Fat"
        case "leanMass": "Lean Mass"
        case "waist": "Waist"
        case "bmi": "BMI"
        default: id
        }
    }

    func formatted(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(id == "weight" ? 2 : 1))) + " " + unit
    }
}

struct BodyTrendsCard: View {
    let snapshot: BodyTrendSnapshot
    @State private var selected = "weight"

    var body: some View {
        let available = snapshot.metrics.filter { $0.latest != nil }
        if let metric = available.first(where: { $0.id == selected }) ?? available.first,
           let latest = metric.latest {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 12) {
                    if available.count > 1 {
                        Picker("Measurement", selection: $selected) {
                            ForEach(available) { option in
                                Text(option.label).tag(option.id)
                            }
                        }
                        .pickerStyle(.menu)
                    }
                    Chart(metric.points) { point in
                        if let date = BulkheadHealthCodec.date(fromDayString: point.day) {
                            LineMark(x: .value("Date", date), y: .value("Trend", point.trendValue))
                                .foregroundStyle(BulkheadPalette.gaugeEmerald)
                            PointMark(x: .value("Date", date), y: .value("Daily mean", point.rawValue))
                                .foregroundStyle(point.kind == "spike" || point.kind == "dip" ? .orange : Color.secondary)
                                .symbolSize(point.kind == "spike" || point.kind == "dip" ? 42 : 14)
                        }
                    }
                    .chartYScale(domain: .automatic(includesZero: false))
                    .frame(height: 145)
                    LabeledContent("Daily mean · \(latest.day)", value: metric.formatted(latest.rawValue))
                    if metric.dayCount > 1 {
                        LabeledContent(snapshot.isRobustMode ? "Robust trend" : "7-day average",
                                       value: metric.formatted(latest.trendValue))
                    }
                    if let raw = metric.rawMean30, let typical = metric.typicalMean30 {
                        LabeledContent("30 days · raw / typical", value: "\(metric.formatted(raw)) / \(metric.formatted(typical))")
                    }
                    if snapshot.isRobustMode {
                        ForEach(metric.points.reversed().filter { $0.kind == "spike" || $0.kind == "dip" }.prefix(3)) { point in
                            LabeledContent(point.day, value: "\(metric.formatted(point.rawValue)) · \(markerLabel(point.classification))")
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text("Synced \(snapshot.generatedAt.formatted(date: .abbreviated, time: .shortened)) · \(metric.dayCount) days measured")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .font(.subheadline.monospacedDigit())
                .padding(.top, 10)
            } label: {
                HStack {
                    Label("Body Trends", systemImage: "scalemass").foregroundStyle(Color.primary)
                    Spacer()
                    if let kg = snapshot.trendWeightKg, let weight = snapshot.weight {
                        Text(weight.formatted(kg)).monospacedDigit().foregroundStyle(Color.primary)
                    }
                }
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 30)
            }
            .padding(14)
            .background(.regularMaterial, in: .rect(cornerRadius: BulkheadMetrics.cardCornerRadius))
        }
    }
}

private func markerLabel(_ confirmation: String?) -> String {
    switch confirmation {
    case "confirmedTransient": "Temporary"
    case "confirmedSustained": "Sustained"
    default: "Pending"
    }
}

struct VitalsPatternsCard: View {
    let report: VitalsTrendReport

    var body: some View {
        if !report.series.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                if let signal = report.series.first(where: { $0.rhythm != nil }), let rhythm = signal.rhythm {
                    Label("Weekly Rhythm", systemImage: "calendar")
                        .font(.subheadline.bold())
                    rhythmText(rhythm, signal: signal)
                }
                DisclosureGroup("Overnight Vitals") {
                    ForEach(report.series) { signal in
                        DisclosureGroup {
                            ForEach(signal.summaries) { summary in
                                let raw = measurement(summary.rawMean, signal)
                                let typical = summary.typicalMean.map { measurement($0, signal) } ?? "—"
                                LabeledContent("\(summary.days)d · raw / typical", value: "\(raw) / \(typical)")
                                Text("\(summary.typicalCount) of \(summary.sampleCount) readings in the typical average")
                                    .foregroundStyle(.secondary)
                            }
                            if let rhythm = signal.rhythm { rhythmText(rhythm, signal: signal) }
                            ForEach(signal.markers.reversed()) { marker in
                                LabeledContent(marker.day, value: "\(measurement(marker.value, signal)) · \(markerLabel(marker.confirmation))")
                            }
                        } label: {
                            HStack {
                                Text(signal.title)
                                Spacer()
                                if !signal.markers.isEmpty {
                                    Text("\(signal.markers.count)").foregroundStyle(.secondary)
                                        .accessibilityLabel("\(signal.markers.count) unusual readings")
                                }
                            }
                        }
                        .padding(.vertical, 5)
                    }
                    Text("Typical averages omit pending and temporary changes. Weekly patterns use every reading after removing the trend.")
                        .foregroundStyle(.secondary)
                }
                .monospacedDigit()
            }
            .font(.subheadline)
            .padding(14)
            .background(.regularMaterial, in: .rect(cornerRadius: BulkheadMetrics.cardCornerRadius))
        }
    }

    private func rhythmText(_ rhythm: VitalsWeeklyRhythm, signal: VitalsTrendSeries) -> some View {
        let gap = measurement(rhythm.peakOffset - rhythm.troughOffset, signal)
        return Text("\(signal.title) was typically \(gap) higher on \(rhythm.peakDay) than \(rhythm.troughDay) over \(rhythm.weeksAnalyzed) weeks.")
            .foregroundStyle(.secondary)
    }

    private func measurement(_ value: Double, _ signal: VitalsTrendSeries) -> String {
        value.formatted(.number.precision(.fractionLength(1))) + " " + signal.unit
    }
}
