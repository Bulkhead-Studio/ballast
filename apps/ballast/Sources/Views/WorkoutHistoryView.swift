// WorkoutHistoryView — Unified Workout History (Hevy set logs + Apple Watch cardio) with detail inspection and delete.
// INVARIANT: Displays Apple Health workouts enriched with synced Hevy sets/tonnage and Ballast supplements;
// deleting removes from Ballast local cache/supplements cleanly without misrepresenting Apple Health deletion rights.
// WHY: Moves workout logs off Train's primary planning canvas into a fast, scannable review & management screen.

import SwiftUI
import Charts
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
    @Environment(\.dynamicTypeSize) private var textSize
    struct InspectedHevyExercise: Identifiable {
        let id: String
        let title: String
        let templateID: String
    }

    @State private var editingNotes = false
    @State private var confirmDelete = false
    @State private var inspectedExercise: InspectedHevyExercise?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    summaryCard

                    let muscles = sessionMuscleVolume
                    if !muscles.isEmpty {
                        muscleVolumeCard(muscles)
                    }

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
            .sheet(item: $inspectedExercise) { target in
                HevyExerciseProgressionSheet(
                    title: target.title,
                    templateID: target.templateID,
                    workouts: state.hevyWorkouts
                )
            }
        }
    }

    private var sessionMuscleVolume: [MuscleVolumeEntry] {
        if let hevy = item.hevyWorkout {
            return MuscleVolumeEngine.workoutVolume(hevy: hevy, templates: state.hevyState.templatesByID, library: state.training.strengthLibrary)
        }
        if let lift = item.legacyLift {
            return MuscleVolumeEngine.workoutVolume(lift: lift, library: state.training.strengthLibrary)
        }
        return []
    }

    private func muscleVolumeCard(_ muscles: [MuscleVolumeEntry]) -> some View {
        let topMuscles = Array(muscles.prefix(6))
        let peak = max(1.0, topMuscles.map(\.effectiveSets).max() ?? 1.0)
        let seafoam = BallastTheme.seafoam(for: scheme)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Muscle Volume")
                    .font(.headline.weight(.bold))
                Spacer()
                Text("Effective sets")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            ForEach(topMuscles) { entry in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(entry.muscle.displayName)
                            .font(.caption.weight(.semibold))
                        Spacer()
                        Text("\(entry.effectiveSets.formatted(.number.precision(.fractionLength(0...1)))) sets")
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(seafoam)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(scheme == .dark ? 0.10 : 0.08))
                            Capsule()
                                .fill(seafoam)
                                .frame(width: max(8, geo.size.width * min(1, entry.effectiveSets / peak)))
                        }
                    }
                    .frame(height: 7)
                }
            }
        }
        .ballastCard(cornerRadius: 20, padding: 16)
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

            HStack(spacing: 10) {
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
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.subheadline.weight(.bold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.72)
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
                    Button {
                        inspectedExercise = InspectedHevyExercise(
                            id: exercise.exerciseTemplateId.isEmpty ? exercise.title : exercise.exerciseTemplateId,
                            title: exercise.title,
                            templateID: exercise.exerciseTemplateId
                        )
                    } label: {
                        HStack {
                            Text(exercise.title)
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.leading)
                            Spacer()
                            if let best = exercise.best1RMKg {
                                Text("e1RM \(Int(best.rounded())) kg")
                                    .font(.caption2.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(BallastTheme.seafoam(for: scheme))
                            }
                            Image(systemName: "chart.xyaxis.line")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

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
        let kpis = telemetryKPIs(for: hw)
        let hasMetrics = !kpis.isEmpty || !hw.heartRateZones.isEmpty || !hw.segments.isEmpty

        return Group {
            if hasMetrics {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Apple Health Telemetry")
                        .font(.headline.weight(.bold))
                        .padding(.horizontal, 2)

                    // Compact telemetry metrics grid (3-column strip when 3 items at standard Dynamic Type)
                    if !kpis.isEmpty {
                        if kpis.count == 3 && textSize < .xxLarge {
                            HStack(spacing: 8) {
                                ForEach(kpis, id: \.label) { kpi in
                                    VStack(alignment: .leading, spacing: 5) {
                                        HStack(spacing: 5) {
                                            Image(systemName: kpi.icon)
                                                .font(.caption2.weight(.bold))
                                                .foregroundStyle(kpi.color)
                                            Text(kpi.label)
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Text(kpi.value)
                                            .font(.subheadline.weight(.bold).monospacedDigit())
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.75)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(10)
                                    .background(BallastTheme.well(for: scheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                            }
                            .ballastCard(cornerRadius: 18, padding: 14)
                        } else {
                            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                                ForEach(kpis, id: \.label) { kpi in
                                    HStack(spacing: 8) {
                                        Image(systemName: kpi.icon)
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(kpi.color)
                                            .frame(width: 26, height: 26)
                                            .background(kpi.color.opacity(0.14), in: Circle())
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(kpi.label).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                            Text(kpi.value).font(.subheadline.weight(.bold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.78)
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .padding(10)
                                    .background(BallastTheme.well(for: scheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                            }
                            .ballastCard(cornerRadius: 18, padding: 14)
                        }
                    }

                    if !hw.heartRateZones.isEmpty {
                        heartRateZonesCard(hw.heartRateZones)
                    }

                    if !hw.segments.isEmpty {
                        lapSplitsCard(hw.segments)
                    }
                }
            }
        }
    }

    private func telemetryKPIs(for hw: WorkoutDeltaRecord) -> [(label: String, value: String, icon: String, color: Color)] {
        var out: [(String, String, String, Color)] = []
        let seafoam = BallastTheme.seafoam(for: scheme)
        let brass = BallastTheme.brass(for: scheme)
        let coral = BallastTheme.coral(for: scheme)
        let blue = BallastTheme.steelBlue(for: scheme)

        // Cardio summaryCard already surfaces Avg HR & Active Energy; keep telemetry non-redundant on cardio workouts.
        let showHeaderStats = item.hevyWorkout != nil
        if showHeaderStats, let hr = hw.averageHeartRateBPM {
            out.append(("Avg HR", "\(Int(hr.rounded())) bpm", "heart.fill", coral))
        }
        if showHeaderStats, let kcal = hw.activeEnergyKcal {
            out.append(("Active", "\(Int(kcal.rounded())) kcal", "flame.fill", brass))
        }
        if let pace = hw.paceSecondsPerKilometer, WorkoutActivityCatalog.isRunning(hw.activityType) {
            let total = Int(pace.rounded())
            out.append(("Avg Pace", String(format: "%d:%02d/km", total / 60, total % 60), "speedometer", seafoam))
        }
        if let power = hw.cyclingPowerAvgWatts ?? hw.runningPowerAvgWatts {
            out.append(("Avg Power", "\(Int(power.rounded())) W", "bolt.fill", blue))
        }
        if let elev = hw.elevationAscendedMeters, elev >= 1 {
            out.append(("Elevation", "\(Int(elev.rounded())) m", "arrow.up.right", seafoam))
        }
        if let effort = hw.effortScore {
            out.append(("Effort", String(format: "%.0f / 10", effort), "gauge.high", brass))
        }
        return out
    }

    private func heartRateZonesCard(_ zones: [WorkoutHeartRateZoneDuration]) -> some View {
        let total = max(1.0, zones.reduce(0.0) { $0 + $1.durationSeconds })
        return VStack(alignment: .leading, spacing: 10) {
            Text("Heart Rate Zones")
                .font(.subheadline.weight(.bold))
            ForEach(zones, id: \.zoneIndex) { z in
                let fraction = min(1.0, max(0.0, z.durationSeconds / total))
                let pct = Int((fraction * 100).rounded())
                let tint = hrZoneColor(z.zoneIndex)
                HStack(spacing: 8) {
                    Text("Z\(z.zoneIndex)")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(tint)
                        .frame(width: 24, alignment: .leading)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(scheme == .dark ? 0.10 : 0.08))
                            if z.durationSeconds > 0 {
                                Capsule()
                                    .fill(tint)
                                    .frame(width: max(6, geo.size.width * fraction))
                            }
                        }
                    }
                    .frame(height: 9)
                    Text("\(formatSeconds(z.durationSeconds)) · \(pct)%")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 74, alignment: .trailing)
                }
            }
        }
        .ballastCard(cornerRadius: 18, padding: 14)
    }

    private func lapSplitsCard(_ segments: [WorkoutSegmentRecord]) -> some View {
        let seafoam = BallastTheme.seafoam(for: scheme)
        let pacedLaps = segments.enumerated().compactMap { idx, seg -> (lap: Int, paceSec: Double, duration: Double)? in
            guard let pace = seg.paceSecondsPerKilometer, pace.isFinite, pace > 0 else { return nil }
            return (idx + 1, pace, seg.durationSeconds)
        }
        return VStack(alignment: .leading, spacing: 10) {
            Text("Splits · \(segments.count) laps")
                .font(.subheadline.weight(.bold))

            if pacedLaps.count >= 2 {
                let chartedLaps = Array(pacedLaps.prefix(24))
                let minP = chartedLaps.map(\.paceSec).min() ?? 240
                let maxP = chartedLaps.map(\.paceSec).max() ?? 420
                let lowY = max(0, (minP - 30) / 60.0)
                let highY = max(lowY + 0.5, (maxP + 20) / 60.0)
                let lapStride = max(1, (chartedLaps.count + 5) / 6)
                let visibleLabels = chartedLaps.enumerated().compactMap { idx, lap in
                    (idx.isMultiple(of: lapStride) || idx == chartedLaps.count - 1) ? "L\(lap.lap)" : nil
                }
                Chart(chartedLaps, id: \.lap) { lap in
                    BarMark(
                        x: .value("Lap", "L\(lap.lap)"),
                        y: .value("Pace", lap.paceSec / 60.0),
                        width: .ratio(0.52)
                    )
                    .foregroundStyle(lap.paceSec <= minP + 8 ? seafoam : BallastTheme.steelBlue(for: scheme))
                    .cornerRadius(5)
                }
                .chartPlotStyle { $0.clipped() }
                .chartYScale(domain: lowY...highY)
                .chartXAxis {
                    AxisMarks(values: visibleLabels) { value in
                        if let label = value.as(String.self) {
                            AxisValueLabel {
                                Text(label)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6))
                            .foregroundStyle(Color.primary.opacity(0.08))
                        if let m = value.as(Double.self), m.isFinite {
                            let s = Int((m * 60).rounded())
                            AxisValueLabel {
                                Text(String(format: "%d:%02d", s / 60, s % 60))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .frame(height: 124)
            }

            ForEach(Array(segments.prefix(12).enumerated()), id: \.offset) { idx, seg in
                HStack {
                    Text("Lap \(idx + 1)")
                        .font(.caption.weight(.bold))
                        .frame(width: 44, alignment: .leading)
                    Text(formatSeconds(seg.durationSeconds))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let dist = seg.distanceMeters, dist > 0 {
                        Text(String(format: "%.2f km", dist / 1000.0))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    if let pace = seg.paceSecondsPerKilometer, pace.isFinite, pace > 0 {
                        let s = Int(pace.rounded())
                        Text(String(format: "%d:%02d/km", s / 60, s % 60))
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(seafoam)
                    }
                }
                .padding(.vertical, 2)
            }

            if segments.count > 12 {
                Text("+\(segments.count - 12) more laps recorded in Apple Health")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .ballastCard(cornerRadius: 18, padding: 14)
    }

    private func hrZoneColor(_ zone: Int) -> Color {
        switch zone {
        case 1: BallastTheme.steelBlue(for: scheme)
        case 2: BallastTheme.seafoam(for: scheme)
        case 3: BallastTheme.brass(for: scheme)
        case 4: .orange
        default: BallastTheme.coral(for: scheme)
        }
    }

    private func formatSeconds(_ seconds: Double) -> String {
        let total = Int(max(0, seconds).rounded())
        let m = total / 60
        let s = total % 60
        return String(format: "%d:%02d", m, s)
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

// MARK: - Hevy Exercise Progression Sheet (Interactive e1RM & Tonnage Chart)

struct HevyExerciseProgressionSheet: View {
    let title: String
    var templateID: String = ""
    let workouts: [HevyWorkoutRecord]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var textSize

    private struct SessionPoint: Identifiable {
        let id: String
        let date: Date
        let best1RM: Double?
        let bestWeight: Double?
        let peakRPE: Double?
        let tonnage: Double
        let setsSummary: String
    }

    private var sessions: [SessionPoint] {
        let trimmedTemplate = templateID.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetNorm = MergedStrengthExercise.normalizeName(title)
        return workouts.compactMap { workout -> SessionPoint? in
            let matching = workout.exercises.filter { ex in
                if !trimmedTemplate.isEmpty && !ex.exerciseTemplateId.isEmpty {
                    return ex.exerciseTemplateId == trimmedTemplate
                }
                guard !targetNorm.isEmpty else { return ex.title == title }
                return MergedStrengthExercise.normalizeName(ex.title) == targetNorm
            }
            guard !matching.isEmpty else { return nil }
            let working = matching.flatMap(\.workingSets)
            let best1RM = matching.compactMap(\.best1RMKg).max()
            let bestWeight = working.compactMap(\.weightKg).max()
            let peakRPE = working.compactMap(\.rpe).max()
            let tonnage = matching.reduce(0.0) { $0 + $1.tonnageKg }
            let summary = working.prefix(4).map { set in
                if let w = set.weightKg, w > 0, let r = set.reps {
                    let wStr = w.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(w))" : String(format: "%.1f", w)
                    return "\(wStr)kg×\(r)"
                }
                if let r = set.reps { return "\(r) reps" }
                return "\(set.durationSeconds ?? 0)s"
            }.joined(separator: " · ")
            return SessionPoint(
                id: workout.id,
                date: workout.startTime,
                best1RM: best1RM,
                bestWeight: bestWeight,
                peakRPE: peakRPE,
                tonnage: tonnage,
                setsSummary: summary
            )
        }
        .sorted { $0.date < $1.date }
    }

    var body: some View {
        let rows = sessions
        let e1rmSeries = rows.compactMap { s -> MetricSeriesPoint? in
            guard let v = s.best1RM, v.isFinite, v > 0 else { return nil }
            return MetricSeriesPoint(id: "rm-\(s.id)", day: BulkheadHealthCodec.dayString(from: s.date), date: s.date, value: v)
        }
        let seafoam = BallastTheme.seafoam(for: scheme)
        let brass = BallastTheme.brass(for: scheme)

        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if !e1rmSeries.isEmpty {
                        BaselineRangeChart(
                            title: "Estimated 1RM",
                            icon: "dumbbell.fill",
                            unit: "kg",
                            points: e1rmSeries,
                            tint: seafoam,
                            precision: 1,
                            higherIsBetter: true,
                            showWindowProgressionBadge: true,
                            allowWindowToggle: e1rmSeries.count >= 4,
                            windowOptions: [30, 90, 3650],
                            defaultWindowDays: 3650,
                            useExactTimestamps: true,
                            chartHeight: 190
                        )
                    }

                    let tonnageSeries = rows.filter { $0.tonnage.isFinite && $0.tonnage > 0 }.map {
                        MetricSeriesPoint(id: "vol-\($0.id)", day: BulkheadHealthCodec.dayString(from: $0.date), date: $0.date, value: $0.tonnage)
                    }
                    if tonnageSeries.count >= 2 {
                        BaselineRangeChart(
                            title: "Session Volume",
                            icon: "scalemass.fill",
                            unit: "kg",
                            points: tonnageSeries,
                            tint: brass,
                            precision: 0,
                            higherIsBetter: true,
                            showWindowProgressionBadge: true,
                            allowWindowToggle: false,
                            useExactTimestamps: true,
                            chartHeight: 150
                        )
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Recent Sessions · \(rows.count)")
                            .font(.headline.weight(.bold))
                            .padding(.horizontal, 2)

                        ForEach(rows.reversed().prefix(12)) { row in
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(row.date.formatted(date: .abbreviated, time: .omitted))
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(.secondary)
                                        if let rpe = row.peakRPE {
                                            Text("RPE \(rpe.formatted(.number.precision(.fractionLength(0...1))))")
                                                .font(.caption2.weight(.bold).monospacedDigit())
                                                .foregroundStyle(brass)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1.5)
                                                .background(brass.opacity(0.14), in: Capsule())
                                        }
                                    }
                                    Text(row.setsSummary.isEmpty ? "Logged" : row.setsSummary)
                                        .font(.subheadline.weight(.medium).monospacedDigit())
                                        .lineLimit(1)
                                }
                                Spacer()
                                if let rm = row.best1RM {
                                    Text("\(Int(rm.rounded())) kg")
                                        .font(.subheadline.weight(.bold).monospacedDigit())
                                        .foregroundStyle(seafoam)
                                }
                            }
                            .ballastCard(cornerRadius: 16, padding: 12)
                        }
                    }
                }
                .padding(16)
            }
            .background(BallastTheme.canvas(for: scheme))
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
    }
}
