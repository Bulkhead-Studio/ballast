// DiscoveryCards — Visual overnight rhythm and outlier patterns for Biology.
// INVARIANT: Measured dots remain visible alongside typical averages and temporary spikes.
// WHY: Replaces nested text DisclosureGroups with scannable rhythm bars, raw-vs-typical comparisons, and outlier chips.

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
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if !report.series.isEmpty {
            let seafoam = BallastTheme.seafoam(for: scheme)
            let brass = BallastTheme.brass(for: scheme)
            let coral = BallastTheme.coral(for: scheme)

            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label("Overnight Patterns", systemImage: "waveform.path.ecg")
                        .font(.headline.weight(.bold))
                    Spacer()
                    MethodologyInfoButton(
                        title: "Overnight Patterns",
                        notes: [
                            "Typical averages omit pending and confirmed temporary outlier nights while keeping every reading in your history and alerts.",
                            "Weekly rhythms compare detrended readings across days of the week."
                        ]
                    )
                }

                if let signal = report.series.first(where: { $0.rhythm != nil }), let rhythm = signal.rhythm {
                    HStack(spacing: 12) {
                        rhythmPill(label: "PEAK", day: rhythm.peakDay, delta: rhythm.peakOffset, unit: signal.unit, color: seafoam)
                        rhythmPill(label: "TROUGH", day: rhythm.troughDay, delta: rhythm.troughOffset, unit: signal.unit, color: brass)
                    }
                }

                ForEach(report.series) { signal in
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(signal.summaries) { summary in
                                if let typical = summary.typicalMean {
                                    DualComparisonBar(
                                        primaryLabel: "\(summary.days)d Typical (\(summary.typicalCount)/\(summary.sampleCount))",
                                        primaryValue: typical,
                                        primaryText: measurement(typical, signal),
                                        primaryColor: seafoam,
                                        secondaryLabel: "\(summary.days)d Raw Mean",
                                        secondaryValue: summary.rawMean,
                                        secondaryText: measurement(summary.rawMean, signal),
                                        secondaryColor: .secondary.opacity(0.65)
                                    )
                                }
                            }
                            if !signal.markers.isEmpty {
                                VStack(spacing: 6) {
                                    ForEach(signal.markers.reversed().prefix(6)) { marker in
                                        let badgeCol = marker.confirmation == "confirmedSustained" ? coral : brass
                                        HStack {
                                            Text(marker.day)
                                                .font(.caption.monospacedDigit())
                                                .foregroundStyle(.secondary)
                                            Spacer()
                                            Text(measurement(marker.value, signal))
                                                .font(.caption.weight(.bold).monospacedDigit())
                                            Text(markerLabel(marker.confirmation))
                                                .font(.caption2.weight(.bold))
                                                .foregroundStyle(badgeCol)
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 2.5)
                                                .background(badgeCol.opacity(0.14), in: Capsule())
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(BallastTheme.well(for: scheme), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    }
                                }
                            }
                        }
                        .padding(.top, 8)
                    } label: {
                        HStack(spacing: 8) {
                            Text(signal.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Spacer()
                            if let summary = signal.summaries.first, let typical = summary.typicalMean {
                                Text(measurement(typical, signal))
                                    .font(.caption.weight(.bold).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            if !signal.markers.isEmpty {
                                Text("\(signal.markers.count)")
                                    .font(.caption2.weight(.bold).monospacedDigit())
                                    .foregroundStyle(brass)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(brass.opacity(0.14), in: Capsule())
                                    .accessibilityLabel("\(signal.markers.count) unusual readings")
                            }
                        }
                    }
                    .tint(.secondary)
                }
            }
            .ballastCard(cornerRadius: BulkheadMetrics.cardCornerRadius, padding: 16)
        }
    }

    private func rhythmPill(label: String, day: String, delta: Double, unit: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption2.weight(.bold))
                .tracking(0.6)
                .foregroundStyle(.secondary)
            HStack(alignment: .lastTextBaseline, spacing: 4) {
                Text(day)
                    .font(.subheadline.weight(.bold))
                Text(String(format: "%+.1f %@", delta, unit))
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .foregroundStyle(color)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(BallastTheme.well(for: scheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func measurement(_ value: Double, _ signal: VitalsTrendSeries) -> String {
        value.formatted(.number.precision(.fractionLength(1))) + " " + signal.unit
    }
}
