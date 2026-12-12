// WorkoutRow — Recorded session summary, splits, effort and heart rate zones in Train.
// INVARIANT: Only recorded HealthKit data supplies the breakdown.
// WHY: The same history works for runs and strength workouts without assuming distance.

import SwiftUI
import BulkheadUI
import BulkheadHealth

struct WorkoutRow: View {
    let workout: WorkoutDeltaRecord
    let isExpanded: Bool
    let onToggle: () -> Void

    @Environment(\.dynamicTypeSize) private var textSize

    private var metricsLayout: AnyLayout {
        textSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 10))
    }

    private var metrics: String {
        var parts: [String] = []
        if let dist = workout.distanceMeters, dist > 0 {
            parts.append(String(format: "%.2f km", dist / 1000))
        }
        if let hr = workout.averageHeartRateBPM {
            parts.append("\(Int(hr.rounded())) bpm")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: onToggle) {
                HStack(spacing: 10) {
                    Image(systemName: trainingIcon(for: workout.activityType))
                        .font(.title3)
                        .foregroundStyle(BulkheadPalette.gaugeEmerald)
                        .frame(width: 25)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(workout.brandName ?? workout.activityType.replacingOccurrences(of: "_", with: " ").capitalized)
                            Spacer(minLength: 4)
                            Text(formatDuration(workout.durationSeconds)).monospacedDigit().fixedSize()
                        }
                        .font(.subheadline.weight(.semibold))
                        metricsLayout {
                            Text(workout.start.formatted(date: .abbreviated, time: .shortened))
                            if !metrics.isEmpty {
                                if textSize < .xxLarge { Spacer(minLength: 0) }
                                Text(metrics).monospacedDigit()
                            }
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption2.bold()).foregroundStyle(.tertiary)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            .accessibilityHint("Shows or hides workout details")

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent(workout.activityType.replacingOccurrences(of: "_", with: " ").capitalized,
                                   value: workout.start.formatted(date: .omitted, time: .shortened) + " – " + workout.end.formatted(date: .omitted, time: .shortened))
                        .font(.caption.weight(.medium))
                    metricsLayout {
                        if let pace = workout.paceSecondsPerKilometer {
                            Label(formatPace(pace), systemImage: "speedometer")
                        }
                        if let power = workout.runningPowerAvgWatts {
                            Label("\(Int(power.rounded())) W", systemImage: "bolt.fill")
                        }
                        if let effort = workout.effortScore {
                            Label(String(format: "RPE %.0f/10", effort), systemImage: "flame.fill")
                        }
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                    if !workout.heartRateZones.isEmpty {
                        Divider()
                        workoutZoneBars(workout.heartRateZones)
                    }

                    if !workout.segments.isEmpty {
                        Divider()
                        ForEach(Array(workout.segments.enumerated()), id: \.offset) { index, seg in
                            metricsLayout {
                                Text("Lap \(index + 1)")
                                    .font(.caption2.weight(.semibold))
                                Text(formatDuration(seg.durationSeconds))
                                    .font(.caption2.monospacedDigit())
                                if textSize < .xxLarge { Spacer() }
                                if let dist = seg.distanceMeters, dist > 0 {
                                    Text(String(format: "%.2f km", dist / 1000.0))
                                        .font(.caption2.monospacedDigit())
                                }
                                if let pace = seg.paceSecondsPerKilometer {
                                    Text(formatPace(pace))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(BulkheadPalette.gaugeEmerald)
                                }
                            }
                        }
                    }
                }
                .padding(.top, 4)
            }
        }
    }

    private func workoutZoneBars(_ zones: [WorkoutHeartRateZoneDuration]) -> some View {
        let total = max(1.0, zones.reduce(0.0) { $0 + $1.durationSeconds })
        return VStack(alignment: .leading, spacing: 5) {
            Text("Heart Rate Zones")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            ForEach(zones, id: \.zoneIndex) { z in
                let fraction = min(1.0, max(0.0, z.durationSeconds / total))
                HStack(spacing: 8) {
                    Text("Z\(z.zoneIndex)")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(zoneColor(z.zoneIndex))
                        .fixedSize()
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.08))
                            Capsule()
                                .fill(zoneColor(z.zoneIndex))
                                .frame(width: max(4, geo.size.width * fraction))
                        }
                    }
                    .frame(height: 6)
                    Text(formatDuration(z.durationSeconds))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
        }
    }

    private func zoneColor(_ zone: Int) -> Color {
        switch zone {
        case 1: .cyan
        case 2: BulkheadPalette.gaugeEmerald
        case 3: .yellow
        case 4: BulkheadPalette.marineBrass
        default: .red
        }
    }

    private func formatDuration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    private func formatPace(_ secondsPerKm: Double) -> String {
        let total = Int(secondsPerKm.rounded())
        return String(format: "%d:%02d/km", total / 60, total % 60)
    }
}

func trainingIcon(for activity: String) -> String {
    switch activity {
    case "running": "figure.run"
    case "cycling": "figure.outdoor.cycle"
    case "swimming": "figure.pool.swim"
    case "strength_training", "functional_strength": "dumbbell.fill"
    case "walking", "hiking": "figure.walk"
    default: "figure.mixed.cardio"
    }
}
