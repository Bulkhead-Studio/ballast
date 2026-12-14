// WorkoutHistoryView — Unified Workout History (Hevy set logs + Apple Watch cardio) with detail inspection and delete.
// INVARIANT: Displays Apple Health workouts enriched with synced Hevy sets/tonnage and Ballast supplements;
// deleting removes from Ballast local cache/supplements cleanly without misrepresenting Apple Health deletion rights.
// WHY: Moves workout logs off Train's primary planning canvas into a fast, scannable review & management screen.

import SwiftUI
import BulkheadUI
import BulkheadHealth

struct WorkoutHistoryView: View {
    @Bindable var state: BallastAppState
    @Environment(\.colorScheme) private var scheme

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case strength = "Strength"
        case cardio = "Cardio"
        var id: String { rawValue }
    }

    struct HistoryItem: Identifiable {
        let id: String
        let start: Date
        let end: Date
        let durationSeconds: Double
        let title: String
        let activityType: String
        let isStrength: Bool
        let healthWorkout: WorkoutDeltaRecord?
        let hevyWorkout: HevyWorkoutRecord?
        let legacyLift: LiftRecord?
        let supplement: WorkoutSupplement?
    }

    @State private var filter: Filter = .all
    @State private var selectedItem: HistoryItem?
    @State private var pendingDelete: HistoryItem?
    @State private var loadedHealthWorkouts: [WorkoutDeltaRecord]?

    private var items: [HistoryItem] {
        var result: [HistoryItem] = []
        var consumedHevyIDs = Set<String>()
        let healthWorkouts = (loadedHealthWorkouts ?? state.recentWorkouts).filter(state.features.includes)

        for workout in healthWorkouts {
            let isStrength = WorkoutActivityCatalog.isStrength(workout.activityType)
            let hevy = state.hevyWorkout(forHealthID: workout.externalUUID)
            if let hevy { consumedHevyIDs.insert(hevy.id) }
            let linkedEntry = state.training.entries.first {
                $0.workoutID == workout.externalUUID || $0.lift?.id == workout.externalUUID
            }
            let sup = state.workoutSupplements[workout.externalUUID]
            let descriptor = WorkoutActivityCatalog.descriptor(for: workout.activityType)
            let title = sup?.title ?? hevy?.title ?? linkedEntry?.slot.title ?? workout.brandName ?? descriptor.displayName

            result.append(HistoryItem(
                id: "hk-\(workout.externalUUID.uuidString)",
                start: workout.start,
                end: workout.end,
                durationSeconds: workout.durationSeconds,
                title: title,
                activityType: workout.activityType,
                isStrength: isStrength,
                healthWorkout: workout,
                hevyWorkout: hevy,
                legacyLift: linkedEntry?.lift,
                supplement: sup
            ))
        }

        if state.features.strength {
            for hevy in state.hevyWorkouts where !consumedHevyIDs.contains(hevy.id) {
                result.append(HistoryItem(
                    id: "hevy-\(hevy.id)",
                    start: hevy.startTime,
                    end: hevy.endTime,
                    durationSeconds: hevy.durationSeconds,
                    title: hevy.title,
                    activityType: "strength_training",
                    isStrength: true,
                    healthWorkout: nil,
                    hevyWorkout: hevy,
                    legacyLift: nil,
                    supplement: nil
                ))
            }
        }

        return result
            .filter { item in
                switch filter {
                case .all: true
                case .strength: item.isStrength
                case .cardio: !item.isStrength
                }
            }
            .sorted { $0.start > $1.start }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Filter", selection: $filter) {
                ForEach(Filter.allCases) { f in
                    Text(f.rawValue).tag(f)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(BallastTheme.canvas(for: scheme))

            if items.isEmpty {
                ContentUnavailableView(
                    "No Workouts Yet",
                    systemImage: filter == .strength ? "dumbbell" : "figure.run",
                    description: Text(emptyDescription)
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(BallastTheme.canvas(for: scheme))
            } else {
                List {
                    ForEach(items) { item in
                        Button {
                            selectedItem = item
                        } label: {
                            historyRow(item)
                        }
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button("Delete", systemImage: "trash", role: .destructive) {
                                pendingDelete = item
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(BallastTheme.canvas(for: scheme))
                .refreshable {
                    await state.syncNow()
                    if state.isHevyConnected {
                        await state.syncHevyNow(syncRoutines: false, syncWorkouts: true)
                    }
                    loadedHealthWorkouts = await state.loadHealthWorkoutsForHistory(limit: 120)
                }
            }
        }
        .task(id: state.reportRevision) {
            loadedHealthWorkouts = await state.loadHealthWorkoutsForHistory(limit: 120)
        }
        .background(BallastTheme.canvas(for: scheme))
        .navigationTitle("Workout History")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if state.isHevyConnected {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Sync Hevy", systemImage: "arrow.clockwise") {
                        Task {
                            await state.syncHevyNow(syncRoutines: false, syncWorkouts: true)
                            loadedHealthWorkouts = await state.loadHealthWorkoutsForHistory(limit: 120)
                        }
                    }
                    .symbolEffect(.rotate, isActive: state.isHevySyncing)
                    .disabled(state.isHevySyncing)
                }
            }
        }
        .sheet(item: $selectedItem) { item in
            WorkoutHistoryDetailSheet(state: state, item: item) {
                loadedHealthWorkouts?.removeAll { $0.externalUUID == item.healthWorkout?.externalUUID }
            }
        }
        .confirmationDialog(
            "Remove workout from Ballast?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { item in
            Button("Remove from Ballast", role: .destructive) {
                Task {
                    await state.deleteWorkoutFromBallast(
                        healthWorkoutID: item.healthWorkout?.externalUUID,
                        hevyWorkoutID: item.hevyWorkout?.id
                    )
                    loadedHealthWorkouts?.removeAll { $0.externalUUID == item.healthWorkout?.externalUUID }
                }
            }
        } message: { item in
            if item.healthWorkout != nil {
                Text("Removes this workout from Ballast’s history and unlinks it from your plan. To delete the original record in Apple Health, open the Health app.")
            } else {
                Text("Removes this synced Hevy workout from Ballast’s local history.")
            }
        }
    }

    private var emptyDescription: String {
        switch filter {
        case .all:
            return "Finished Hevy lifts and Apple Watch workouts appear here automatically."
        case .strength:
            return state.isHevyConnected
                ? "Pull to refresh or finish a workout in Hevy to see sets and volume here."
                : "Connect Hevy in Settings or finish a strength workout in Apple Health."
        case .cardio:
            return "Runs, rides, walks, and swims recorded in Apple Health appear here."
        }
    }

    private func historyRow(_ item: HistoryItem) -> some View {
        let accent = item.isStrength ? BallastTheme.brass(for: scheme) : BallastTheme.seafoam(for: scheme)
        let muscles: [MuscleVolumeEntry] = if let hevy = item.hevyWorkout {
            MuscleVolumeEngine.workoutVolume(hevy: hevy, templates: state.hevyState.templatesByID, library: state.training.strengthLibrary)
        } else if let lift = item.legacyLift {
            MuscleVolumeEngine.workoutVolume(lift: lift, library: state.training.strengthLibrary)
        } else {
            []
        }

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: trainingIcon(for: item.activityType))
                    .font(.body.weight(.semibold))
                    .foregroundStyle(accent)
                    .frame(width: 40, height: 40)
                    .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(item.title)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(formatDuration(item.durationSeconds))
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                    }
                    HStack(spacing: 6) {
                        Text(item.start.formatted(date: .abbreviated, time: .shortened))
                        if item.hevyWorkout != nil {
                            Text("·")
                            Text("Hevy")
                                .fontWeight(.semibold)
                                .foregroundStyle(BallastTheme.brass(for: scheme))
                        } else if let src = item.healthWorkout?.sourceName, !src.isEmpty {
                            Text("·")
                            Text(src)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }

                Image(systemName: "chevron.right")
                    .font(.caption2.bold())
                    .foregroundStyle(.tertiary)
            }

            HStack(spacing: 12) {
                if let hevy = item.hevyWorkout {
                    statChip("\(hevy.exercises.count) exercises", icon: "list.bullet")
                    statChip("\(hevy.workingSetCount) sets", icon: "checkmark.circle")
                    if hevy.totalTonnageKg > 0 {
                        statChip(formatTonnage(hevy.totalTonnageKg), icon: "scalemass")
                    }
                } else if let hw = item.healthWorkout {
                    if let dist = hw.distanceMeters, dist > 0 {
                        statChip(String(format: "%.2f km", dist / 1000.0), icon: "point.topleft.down.curvedto.point.bottomright.up")
                    }
                    if let pace = hw.paceSecondsPerKilometer, WorkoutActivityCatalog.isRunning(hw.activityType) {
                        statChip(formatPace(pace), icon: "speedometer")
                    }
                    if let hr = hw.averageHeartRateBPM {
                        statChip("\(Int(hr.rounded())) bpm", icon: "heart.fill")
                    }
                }
            }

            if !muscles.isEmpty {
                Text(muscles.prefix(4).map {
                    "\($0.muscle.displayName) \($0.effectiveSets.formatted(.number.precision(.fractionLength(0...1))))"
                }.joined(separator: " · "))
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
        }
        .ballastCard(cornerRadius: 18, padding: 14)
    }

    private func statChip(_ text: String, icon: String) -> some View {
        Label(text, systemImage: icon)
            .font(.caption.weight(.medium).monospacedDigit())
            .foregroundStyle(.secondary)
    }

    private func formatDuration(_ seconds: Double) -> String {
        let total = Int(max(0, seconds).rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        return h > 0 ? "\(h)h \(m)m" : "\(m) min"
    }

    private func formatTonnage(_ kg: Double) -> String {
        kg >= 1000 ? String(format: "%.1ft", kg / 1000.0) : "\(Int(kg.rounded())) kg"
    }

    private func formatPace(_ secPerKm: Double) -> String {
        let total = Int(secPerKm.rounded())
        return String(format: "%d:%02d/km", total / 60, total % 60)
    }
}

// MARK: - Full Workout Review Sheet (Hevy Sets + Apple Health Zones/Splits + Notes + Delete)

struct WorkoutHistoryDetailSheet: View {
    @Bindable var state: BallastAppState
    let item: WorkoutHistoryView.HistoryItem
    let onDidDelete: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var editingNotes = false
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    summaryCard

                    if let hevy = item.hevyWorkout {
                        hevyExercisesSection(hevy)
                    } else if let lift = item.legacyLift {
                        legacyLiftSection(lift)
                    }

                    if let hw = item.healthWorkout {
                        healthTelemetrySection(hw)
                    }

                    if let hw = item.healthWorkout {
                        notesCard(hw)
                    }

                    Button(role: .destructive) {
                        confirmDelete = true
                    } label: {
                        Label("Remove from Ballast History", systemImage: "trash")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .tint(BallastTheme.coral(for: scheme))
                    .padding(.top, 6)
                }
                .padding(16)
            }
            .background(BallastTheme.canvas(for: scheme))
            .navigationTitle(item.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog(
                "Remove workout from Ballast?",
                isPresented: $confirmDelete,
                titleVisibility: .visible
            ) {
                Button("Remove from Ballast", role: .destructive) {
                    Task {
                        await state.deleteWorkoutFromBallast(
                            healthWorkoutID: item.healthWorkout?.externalUUID,
                            hevyWorkoutID: item.hevyWorkout?.id
                        )
                        onDidDelete()
                        dismiss()
                    }
                }
            } message: {
                if item.healthWorkout != nil {
                    Text("Removes this workout from Ballast’s history and unlinks it from your plan. To delete the original record in Apple Health, open the Health app.")
                } else {
                    Text("Removes this synced Hevy workout from Ballast’s local history.")
                }
            }
            .sheet(isPresented: $editingNotes) {
                if let hw = item.healthWorkout {
                    WorkoutSupplementEditor(
                        workout: hw,
                        existing: state.workoutSupplements[hw.externalUUID]
                    ) { supplement in
                        try await state.saveWorkoutSupplement(supplement)
                    }
                }
            }
        }
    }

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(item.start.formatted(date: .complete, time: .shortened))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if item.hevyWorkout != nil {
                    Text("HEVY")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(BallastTheme.brass(for: scheme))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(BallastTheme.brass(for: scheme).opacity(0.14), in: Capsule())
                }
            }

            HStack(spacing: 16) {
                metricBox("Duration", value: "\(Int((item.durationSeconds / 60.0).rounded())) min")
                if let hevy = item.hevyWorkout {
                    metricBox("Working Sets", value: "\(hevy.workingSetCount)")
                    metricBox("Tonnage", value: hevy.totalTonnageKg >= 1000
                        ? String(format: "%.2ft", hevy.totalTonnageKg / 1000.0)
                        : "\(Int(hevy.totalTonnageKg.rounded())) kg")
                } else if let hw = item.healthWorkout {
                    if let dist = hw.distanceMeters, dist > 0 {
                        metricBox("Distance", value: String(format: "%.2f km", dist / 1000.0))
                    }
                    if let hr = hw.averageHeartRateBPM {
                        metricBox("Avg HR", value: "\(Int(hr.rounded())) bpm")
                    }
                    if let kcal = hw.activeEnergyKcal {
                        metricBox("Active", value: "\(Int(kcal.rounded())) kcal")
                    }
                }
            }
        }
        .ballastCard(cornerRadius: 20, padding: 16)
    }

    private func metricBox(_ label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.headline.weight(.bold).monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func hevyExercisesSection(_ hevy: HevyWorkoutRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Exercises & Sets")
                .font(.headline.weight(.bold))
                .padding(.horizontal, 2)

            ForEach(Array(hevy.exercises.enumerated()), id: \.offset) { _, exercise in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(exercise.title)
                            .font(.subheadline.weight(.bold))
                        Spacer()
                        if let best = exercise.best1RMKg {
                            Text("e1RM \(Int(best.rounded())) kg")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(BallastTheme.seafoam(for: scheme))
                        }
                    }

                    if let notes = exercise.notes, !notes.isEmpty {
                        Text(notes).font(.caption).foregroundStyle(.secondary)
                    }

                    ForEach(numberedHevySets(exercise.sets), id: \.offset) { row in
                        let set = row.set
                        HStack(spacing: 10) {
                            Text(row.badge)
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .foregroundStyle(set.type == .warmup ? BallastTheme.brass(for: scheme) : .primary)
                                .frame(width: 24, height: 24)
                                .background(
                                    (set.type == .warmup ? BallastTheme.brass(for: scheme).opacity(0.16) : BallastTheme.well(for: scheme)),
                                    in: Circle()
                                )

                            Text(formatHevySet(set))
                                .font(.subheadline.weight(.medium).monospacedDigit())

                            Spacer()

                            if let rpe = set.rpe {
                                Text("RPE \(rpe.formatted(.number.precision(.fractionLength(0...1))))")
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .ballastCard(cornerRadius: 18, padding: 14)
            }
        }
    }

    private func legacyLiftSection(_ lift: LiftRecord) -> some View {
        let logged = lift.rows.filter { $0.performance != nil }
        return Group {
            if !logged.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Logged Sets")
                        .font(.headline.weight(.bold))
                        .padding(.horizontal, 2)
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(logged) { row in
                            HStack {
                                Text(row.exercise.name).font(.subheadline.weight(.medium))
                                Spacer()
                                if let seg = row.performance?.segments.first {
                                    let load = seg.load.map { "\(Int($0.rounded())) \(row.exercise.unit) × " } ?? ""
                                    Text("\(load)\(seg.count)")
                                        .font(.subheadline.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .ballastCard(cornerRadius: 18, padding: 14)
                }
            }
        }
    }

    private func healthTelemetrySection(_ hw: WorkoutDeltaRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if hw.averageHeartRateBPM != nil || hw.activeEnergyKcal != nil || !hw.heartRateZones.isEmpty || !hw.segments.isEmpty {
                Text("Apple Health Telemetry")
                    .font(.headline.weight(.bold))
                    .padding(.horizontal, 2)

                WorkoutRow(
                    workout: hw,
                    supplement: state.workoutSupplements[hw.externalUUID],
                    isExpanded: true,
                    onToggle: {}
                )
                .ballastCard(cornerRadius: 18, padding: 14)
            }
        }
    }

    private func notesCard(_ hw: WorkoutDeltaRecord) -> some View {
        let sup = state.workoutSupplements[hw.externalUUID]
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Ballast Notes")
                    .font(.subheadline.weight(.bold))
                Spacer()
                Button(sup == nil ? "Add Notes" : "Edit") { editingNotes = true }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(BallastTheme.seafoam(for: scheme))
            }
            if let notes = sup?.notes, !notes.isEmpty {
                Text(notes).font(.subheadline).foregroundStyle(.primary)
            } else {
                Text("Add session notes, tags, or perceived difficulty for your AI coach.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let tags = sup?.tags, !tags.isEmpty {
                Text(tags.map { "#\($0)" }.joined(separator: " "))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(BallastTheme.brass(for: scheme))
            }
        }
        .ballastCard(cornerRadius: 18, padding: 14)
    }

    private struct NumberedHevySet {
        let offset: Int
        let set: HevyLoggedSet
        let badge: String
    }

    private func numberedHevySets(_ sets: [HevyLoggedSet]) -> [NumberedHevySet] {
        var workingIndex = 0
        return sets.enumerated().map { idx, set in
            let badge: String
            if set.type == .normal {
                workingIndex += 1
                badge = "\(workingIndex)"
            } else {
                badge = set.type.badgeLabel
            }
            return NumberedHevySet(offset: idx, set: set, badge: badge)
        }
    }

    private func formatHevySet(_ set: HevyLoggedSet) -> String {
        if let w = set.weightKg, w > 0, let r = set.reps {
            let wStr = w.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(w))" : String(format: "%.1f", w)
            return "\(wStr) kg × \(r)"
        }
        if let r = set.reps {
            return "\(r) reps"
        }
        if let d = set.durationSeconds {
            return "\(d)s"
        }
        return "Completed"
    }
}
