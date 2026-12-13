// DiscoveryCards — Overnight patterns and their underlying observations.
// INVARIANT: Measured dots remain visible alongside estimates and temporary spikes.
// WHY: The day view needs one trend value. Additional measurements belong under disclosure.

import SwiftUI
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
            .ballastCard(cornerRadius: BulkheadMetrics.cardCornerRadius, padding: 14)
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
