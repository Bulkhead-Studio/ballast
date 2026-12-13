// WorkoutRow — Recorded session summary, splits, effort and heart rate zones in Train.
// INVARIANT: Only recorded HealthKit data supplies the breakdown.
// WHY: The same history works for runs and strength workouts without assuming distance.

import SwiftUI
import BulkheadUI
import BulkheadHealth

struct WorkoutRow: View {
    let workout: WorkoutDeltaRecord
    var supplement: WorkoutSupplement? = nil
    var muscleVolume: [MuscleVolumeEntry] = []
    let isExpanded: Bool
    let onToggle: () -> Void
    var onEditNotes: (() -> Void)? = nil

    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.colorScheme) private var colorScheme

    private var descriptor: WorkoutActivityDescriptor {
        WorkoutActivityCatalog.descriptor(for: workout.activityType)
    }

    private var displayTitle: String {
        supplement?.title ?? workout.brandName ?? descriptor.displayName
    }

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
        if let power = workout.cyclingPowerAvgWatts ?? workout.runningPowerAvgWatts {
            parts.append("\(Int(power.rounded())) W")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: onToggle) {
                HStack(spacing: 10) {
                    Image(systemName: trainingIcon(for: workout.activityType))
                        .font(.title3)
                        .foregroundStyle(BallastInk.emerald(for: colorScheme))
                        .frame(width: 25)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(displayTitle)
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
                    LabeledContent(descriptor.displayName,
                                   value: workout.start.formatted(date: .omitted, time: .shortened) + " – " + workout.end.formatted(date: .omitted, time: .shortened))
                        .font(.caption.weight(.medium))
                    metricsLayout {
                        if let pace = workout.paceSecondsPerKilometer, WorkoutActivityCatalog.isRunning(workout.activityType) {
                            Label(formatPace(pace), systemImage: "speedometer")
                        }
                        if let power = workout.cyclingPowerAvgWatts ?? workout.runningPowerAvgWatts {
                            Label("\(Int(power.rounded())) W", systemImage: "bolt.fill")
                        }
                        if let cadence = workout.cyclingCadenceRPM {
                            Label("\(Int(cadence.rounded())) rpm", systemImage: "metronome")
                        }
                        if let elevation = workout.elevationAscendedMeters, elevation >= 1 {
                            Label("\(Int(elevation.rounded())) m", systemImage: "arrow.up.right")
                        }
                        if let strokes = workout.swimmingStrokeCount, strokes >= 1 {
                            Label("\(Int(strokes.rounded())) strokes", systemImage: "figure.pool.swim")
                        }
                        if let effort = workout.effortScore ?? supplement?.perceivedDifficulty.map(Double.init) {
                            Label(String(format: "RPE %.0f/10", effort), systemImage: "flame.fill")
                        }
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                    if !muscleVolume.isEmpty {
                        Text(muscleVolume.prefix(5).map {
                            "\($0.muscle.displayName) \($0.effectiveSets.formatted(.number.precision(.fractionLength(0...1))))"
                        }.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if let supplement, !supplement.isEmpty {
                        if let notes = supplement.notes, !notes.isEmpty {
                            Text(notes).font(.caption).foregroundStyle(.primary)
                        }
                        if !supplement.tags.isEmpty {
                            Text(supplement.tags.map { "#\($0)" }.joined(separator: " "))
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(BallastInk.amber(for: colorScheme))
                        }
                    }

                    if let onEditNotes {
                        Button(supplement == nil ? "Add Notes & Tags" : "Edit Notes & Tags", systemImage: "note.text", action: onEditNotes)
                            .font(.caption.weight(.medium))
                            .buttonStyle(.borderless)
                    }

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
                                        .foregroundStyle(BallastInk.emerald(for: colorScheme))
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
        case 1: colorScheme == .dark ? .cyan : Color(red: 0.06, green: 0.44, blue: 0.66)
        case 2: BallastInk.emerald(for: colorScheme)
        case 3: colorScheme == .dark ? .yellow : Color(red: 0.62, green: 0.45, blue: 0.04)
        case 4: BallastInk.amber(for: colorScheme)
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
    WorkoutActivityCatalog.descriptor(for: activity).symbolName
}

struct WorkoutSupplementEditor: View {
    let workout: WorkoutDeltaRecord
    let existing: WorkoutSupplement?
    let onSave: (WorkoutSupplement) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var notes: String
    @State private var tagsText: String
    @State private var difficulty: Int
    @State private var saving = false
    @State private var error: String?

    init(
        workout: WorkoutDeltaRecord,
        existing: WorkoutSupplement?,
        onSave: @escaping (WorkoutSupplement) async throws -> Void
    ) {
        self.workout = workout
        self.existing = existing
        self.onSave = onSave
        _title = State(initialValue: existing?.title ?? "")
        _notes = State(initialValue: existing?.notes ?? "")
        _tagsText = State(initialValue: (existing?.tags ?? []).joined(separator: ", "))
        _difficulty = State(initialValue: existing?.perceivedDifficulty ?? 0)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Workout") {
                    LabeledContent("Activity", value: WorkoutActivityCatalog.descriptor(for: workout.activityType).displayName)
                    LabeledContent("Date", value: workout.start.formatted(date: .abbreviated, time: .shortened))
                    TextField("Custom Title (optional)", text: $title)
                }
                Section("Notes") {
                    TextField("How did it feel, cues, gear, terrain...", text: $notes, axis: .vertical)
                        .lineLimit(3...8)
                    TextField("Tags (comma separated)", text: $tagsText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Picker("Perceived Difficulty", selection: $difficulty) {
                        Text("Not set").tag(0)
                        ForEach(1...10, id: \.self) { Text("RPE \($0)").tag($0) }
                    }
                }
            }
            .navigationTitle("Workout Notes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        saving = true
                        let parsedTags = tagsText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        let supplement = WorkoutSupplement(
                            workoutID: workout.externalUUID,
                            title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : title,
                            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : notes,
                            tags: parsedTags,
                            perceivedDifficulty: difficulty == 0 ? nil : difficulty,
                            sportDetails: existing?.sportDetails,
                            updatedAt: Date()
                        )
                        Task {
                            defer { saving = false }
                            do {
                                try await onSave(supplement)
                                dismiss()
                            } catch {
                                self.error = error.localizedDescription
                            }
                        }
                    }
                    .disabled(saving)
                }
            }
            .alert("Couldn’t Save Notes", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(error ?? "") }
        }
    }
}
