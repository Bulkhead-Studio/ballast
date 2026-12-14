// TrainSessionDetail — Session prescription (merged top/backoff sets), Hevy handoff, Apple WorkoutKit preview, and Health linking.
// INVARIANT: Planning stays in Ballast; Hevy executes strength; Apple Watch Workout executes cardio via WorkoutKit.
// WHY: Eliminates duplicate exercise cards and gives 1-tap handoffs to the exact native tool for each sport.

import SwiftUI
import WorkoutKit
import BulkheadUI
import BulkheadHealth

struct TrainSessionDetail: View {
    let state: BallastAppState
    let id: UUID
    let onSave: (TrainingSlot) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var moving = false
    @State private var editing: TrainingSlot?
    @State private var copying: TrainingSlot?
    @State private var target: TrainTarget?
    @State private var removalRevision: Int?
    @State private var inspectedHistory: WorkoutHistoryView.HistoryItem?
    @State private var historyLookupTask: Task<Void, Never>?
    @State private var busy = false
    @State private var failure: String?

    private var entry: TrainingEntry? { state.training.entries.first { $0.id == id && $0.status != .cancelled } }

    var body: some View {
        List {
            if let entry {
                let slot = entry.slot
                Section {
                    LabeledContent(slot.day.trainWeekdayLabel, value: slot.time ?? "Any time")
                    if slot.timeZone != TimeZone.current.identifier {
                        LabeledContent("Time Zone", value: slot.timeZone)
                    }
                    if let program = state.training.programs.first(where: { $0.id == slot.programID }) {
                        LabeledContent("Program", value: program.name)
                    }
                    if let status = entry.trainStatus {
                        Text(status).foregroundStyle(.secondary)
                    }
                    if let notes = slot.notes, !notes.isEmpty {
                        Text(notes).font(.subheadline)
                    }
                }

                if slot.isStrength {
                    hevyExecutionSection(entry)
                } else if entry.status == .planned {
                    workoutKitSection(entry)
                }

                if !slot.isStrength || !slot.exercises.isEmpty {
                    prescription(slot)
                }

                if state.ownsCalendar {
                    if entry.status == .completed || entry.status == .planned {
                        workoutLink(entry)
                    }
                    actions(entry)
                }
            } else {
                ContentUnavailableView("Session Removed", systemImage: "calendar.badge.minus")
            }
        }
        .scrollContentBackground(.hidden)
        .background(BallastTheme.canvas(for: scheme))
        .navigationTitle(entry?.slot.title ?? "Session")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if state.ownsCalendar, let entry, entry.status == .planned {
                Button("Edit") { editing = entry.slot }
            }
        }
        .disabled(busy)
        .sheet(isPresented: $moving) {
            if let entry { TrainReschedule(state: state, entry: entry, onSave: onSave) }
        }
        .sheet(item: $editing) { slot in
            TrainSessionEditor(state: state, slot: slot, isNew: false, onSave: onSave)
        }
        .sheet(item: $target) { selection in
            TrainTargetEditor(target: selection, calendar: state.training, reviewing: false) { slot in
                try await state.saveTraining([.put(slot)], baseRevision: selection.revision)
                onSave(slot)
            }
        }
        .sheet(item: $inspectedHistory) { item in
            WorkoutHistoryDetailSheet(state: state, item: item) {}
        }
        .onDisappear { historyLookupTask?.cancel() }
        .sheet(item: $copying) { slot in
            TrainSessionEditor(state: state, slot: slot, isNew: true, onSave: onSave)
        }
        .confirmationDialog("Remove this session?", isPresented: Binding(
            get: { removalRevision != nil }, set: { if !$0 { removalRevision = nil } }
        ), titleVisibility: .visible, presenting: removalRevision) { revision in
            Button("Remove Session", role: .destructive) { commit(.cancel(id), revision: revision, close: true) }
        }
        .alert("Couldn’t Update Session", isPresented: Binding(
            get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: { Text(failure ?? "") }
    }

    // MARK: - Merged Strength Prescription (Eliminates Duplicate Top/Backoff Exercise Cards)

    @ViewBuilder private func prescription(_ slot: TrainingSlot) -> some View {
        if slot.isStrength {
            let merged = MergedStrengthExercise.group(slot.exercises)
            let editable = state.ownsCalendar && entry?.status == .planned
            let library = state.training.strengthLibrary
            let revision = state.training.revision
            let muscles = MuscleVolumeEngine.plannedVolume(slot: slot, library: library)

            if !muscles.isEmpty {
                let top = Array(muscles.prefix(5))
                let peak = max(1.0, top.map(\.effectiveSets).max() ?? 1.0)
                let seafoam = BallastTheme.seafoam(for: scheme)
                Section("Target Muscles") {
                    VStack(spacing: 10) {
                        ForEach(top) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(item.muscle.displayName)
                                        .font(.caption.weight(.semibold))
                                    Spacer()
                                    Text("\(item.effectiveSets.formatted(.number.precision(.fractionLength(0...1)))) sets")
                                        .font(.caption.weight(.bold).monospacedDigit())
                                        .foregroundStyle(seafoam)
                                }
                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(Color.primary.opacity(scheme == .dark ? 0.10 : 0.08))
                                        Capsule()
                                            .fill(seafoam)
                                            .frame(width: max(8, geo.size.width * min(1, item.effectiveSets / peak)))
                                    }
                                }
                                .frame(height: 7)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            Section("Exercises") {
                ForEach(merged) { group in
                    let primary = group.primary
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            if let superset = primary.group, !superset.isEmpty {
                                let order = slot.exercises[...group.primaryIndex].filter { $0.group == superset }.count
                                Text("\(superset)\(order)")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(BallastTheme.brass(for: scheme))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(BallastTheme.brass(for: scheme).opacity(0.14), in: Capsule())
                            }
                            if let kind = Equipment(primary, in: library) {
                                TrainEquipmentGlyph(kind: kind, width: 20).foregroundStyle(.secondary)
                            }
                            Text(group.name)
                                .font(.headline)
                            Spacer(minLength: 4)
                            Text("\(group.totalWorkingSets) \(group.totalWorkingSets == 1 ? "set" : "sets")")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }

                        if !group.warmups.isEmpty {
                            let warmupSummary = group.warmups.map { w in
                                let load = w.load.map { "\(Int($0.rounded())) \(primary.unit) × " } ?? ""
                                return "\(load)\(w.count)"
                            }.joined(separator: " · ")
                            Label("Warm-up: \(warmupSummary)", systemImage: "flame")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        ForEach(group.blocks, id: \.sourceIndex) { block in
                            let item = slot.exercises[block.sourceIndex]
                            Button {
                                target = TrainTarget(slot: slot, index: block.sourceIndex, revision: revision)
                            } label: {
                                HStack(spacing: 8) {
                                    if block.isBackoff {
                                        Text("BACKOFF")
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(BallastTheme.steelBlue(for: scheme))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(BallastTheme.steelBlue(for: scheme).opacity(0.14), in: Capsule())
                                    } else if group.blocks.count > 1 {
                                        Text("TOP")
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(BallastTheme.seafoam(for: scheme))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(BallastTheme.seafoam(for: scheme).opacity(0.14), in: Capsule())
                                    }
                                    Text(item.summary(library))
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                    Spacer(minLength: 4)
                                    if editable {
                                        Image(systemName: "chevron.right")
                                            .font(.caption2.bold())
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                                .frame(minHeight: 32)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(!editable)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        } else {
            Section(slot.activity.replacingOccurrences(of: "_", with: " ").capitalized) {
                if slot.kind == .custom {
                    if let step = slot.warmup { stepRow(step, fallback: "Warm-up") }
                    ForEach(Array(slot.blocks.enumerated()), id: \.offset) { _, block in
                        stepRow(block.work, fallback: "Work", count: block.iterations)
                        if let rest = block.recovery { stepRow(rest, fallback: "Recovery") }
                    }
                    if let step = slot.cooldown { stepRow(step, fallback: "Cooldown") }
                } else {
                    LabeledContent(slot.kind == .pacer ? "Pacer" : "Goal", value: slot.trainSummary)
                }
            }
        }
    }

    // MARK: - Strength Handoff: Hevy Routine + Logged Result

    @ViewBuilder private func hevyExecutionSection(_ entry: TrainingEntry) -> some View {
        let linkedHevy = state.hevyWorkout(forSessionID: entry.id)
            ?? entry.workoutID.flatMap { state.hevyWorkout(forHealthID: $0) }
        let routineURL = state.hevyRoutineURL(for: entry.slot.id)

        Section {
            if let linkedHevy {
                Button {
                    historyLookupTask?.cancel()
                    let healthID = entry.workoutID ?? linkedHevy.linkedHealthWorkoutID
                    let legacyLift = entry.lift
                    historyLookupTask = Task {
                        let hk: WorkoutDeltaRecord? = if let healthID {
                            await state.loadHealthWorkout(matchingID: healthID)
                        } else {
                            nil
                        }
                        guard !Task.isCancelled else { return }
                        inspectedHistory = WorkoutHistoryView.HistoryItem(
                            id: "hevy-\(linkedHevy.id)",
                            start: linkedHevy.startTime,
                            end: linkedHevy.endTime,
                            durationSeconds: linkedHevy.durationSeconds,
                            title: linkedHevy.title,
                            activityType: "strength_training",
                            isStrength: true,
                            healthWorkout: hk,
                            hevyWorkout: linkedHevy,
                            legacyLift: legacyLift,
                            supplement: hk.flatMap { state.workoutSupplements[$0.externalUUID] }
                        )
                    }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Logged in Hevy", systemImage: "checkmark.circle.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(BallastTheme.seafoam(for: scheme))
                            Text("\(linkedHevy.workingSetCount) working sets · \(Int(linkedHevy.totalTonnageKg.rounded())) kg tonnage · \(Int((linkedHevy.durationSeconds / 60).rounded())) min")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.bold())
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if state.isHevyConnected {
                if let routineURL {
                    Link(destination: routineURL) {
                        HStack {
                            Label("Open Routine in Hevy", systemImage: "arrow.up.right.square.fill")
                                .font(.headline)
                            Spacer()
                            Text("Ballast folder")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .foregroundStyle(BallastTheme.seafoam(for: scheme))
                }

                Button {
                    Task { await state.syncHevyNow(syncRoutines: true, syncWorkouts: true) }
                } label: {
                    Label(
                        routineURL == nil ? "Push Routine to Hevy" : "Sync Routine & Sets with Hevy",
                        systemImage: "arrow.triangle.2.circlepath"
                    )
                }
                .disabled(state.isHevySyncing)
            } else {
                Button {
                    state.openSettings()
                } label: {
                    Label("Connect Hevy in Settings", systemImage: "link.badge.plus")
                        .foregroundStyle(BallastTheme.seafoam(for: scheme))
                }
            }
        } header: {
            Text("Hevy")
        } footer: {
            if state.isHevyConnected {
                Text("Planned strength sessions sync to your \"Ballast\" folder in Hevy. Finish in Hevy and Ballast automatically pulls sets, RPE, and muscle volume via Apple Health wake.")
            } else {
                Text("Connect your Hevy Pro API key in Settings to sync routines and automatically import completed sets.")
            }
        }
    }

    // MARK: - Cardio Handoff: Native Apple Watch WorkoutKit

    @ViewBuilder private func workoutKitSection(_ entry: TrainingEntry) -> some View {
        let plan = state.workoutPlan(for: entry.slot)
        let isScheduled = state.scheduledWatchPlans.contains { $0.id == entry.id }

        if let plan {
            Section {
                WorkoutPreviewButton(plan: plan) {
                    Label("Preview & Send to Apple Watch", systemImage: "applewatch.radiowaves.left.and.right")
                        .font(.headline)
                        .foregroundStyle(BallastTheme.seafoam(for: scheme))
                }

                if state.watchAuthState == .notDetermined {
                    Button {
                        Task { await state.requestWatchSchedulingAccess() }
                    } label: {
                        Label("Enable Automatic Watch Sync", systemImage: "checkmark.shield")
                    }
                } else {
                    HStack {
                        Label(
                            isScheduled ? "Scheduled in Apple Workout" : "Ready for Apple Workout",
                            systemImage: isScheduled ? "checkmark.circle.fill" : "applewatch"
                        )
                        .foregroundStyle(isScheduled ? BallastTheme.seafoam(for: scheme) : .secondary)
                        Spacer()
                        Button("Sync") {
                            Task { await state.refreshTraining() }
                        }
                        .font(.caption.weight(.semibold))
                    }
                }
            } header: {
                Text("Apple Watch Workout")
            } footer: {
                Text("Syncs directly into Apple’s native Watch Workout app (7-day window) with full GPS, heart rate zones, and interval alerts.")
            }
        }
    }

    private func stepRow(_ step: PlannedWorkoutStep, fallback: String, count: Int = 1) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            LabeledContent(step.displayName ?? fallback,
                           value: count > 1 ? "\(count) × \(step.trainLabel)" : step.trainLabel)
            if let alert = step.trainAlert {
                Text(alert).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func workoutLink(_ entry: TrainingEntry) -> some View {
        let revision = state.training.revision
        if let workoutID = entry.workoutID {
            Section("Apple Health") {
                if let recording = state.recentWorkouts.first(where: { $0.id == workoutID }) {
                    Text(recording.start.formatted(date: .abbreviated, time: .shortened))
                }
                Button("Unlink Workout", systemImage: "minus.circle") { commit(.unlink(id), revision: revision) }
            }
        } else {
            let ids = Set(state.training.entries.compactMap(\.workoutID))
            let choices = state.recentWorkouts.filter { workout in
                !ids.contains(workout.id) && (entry.slot.activity == workout.activityType ||
                    (entry.slot.isStrength && ["strength_training", "functional_strength"].contains(workout.activityType)))
            }
            if !choices.isEmpty {
                Section {
                    Menu("Link Recorded Workout", systemImage: "link") {
                        ForEach(choices) { workout in
                            let date = workout.start.formatted(date: .abbreviated, time: .shortened)
                            Button("\(date) · \(Int(workout.durationSeconds / 60)) min") {
                                commit(.link(id, workoutID: workout.id), revision: revision)
                            }
                        }
                    }
                }
            }
        }
    }

    private func actions(_ entry: TrainingEntry) -> some View {
        let revision = state.training.revision
        return Section {
            if entry.status != .completed {
                Button("Move Session", systemImage: "calendar.badge.clock") { moving = true }
            }
            if entry.status == .planned {
                Button("Skip Session", systemImage: "forward.end") { commit(.skip(id), revision: revision) }
            } else if entry.status == .skipped {
                Button("Restore Session", systemImage: "arrow.uturn.backward") { commit(.put(entry.slot), revision: revision) }
            }
            Menu("Session Options", systemImage: "ellipsis.circle") {
                if entry.status != .completed && state.externalAgentsEnabled {
                    ShareLink(item: "Use Ballast MCP to preview a revised week around session \(id.uuidString). Read the current revision, preserve fixed runs, pins and completed work. Show me the changes before submitting.") {
                        Label("Ask My Agent to Revise Week", systemImage: "square.and.arrow.up")
                    }
                }
                if entry.pinned && entry.status == .planned && state.externalAgentsEnabled {
                    Button("Allow Agent Edits", systemImage: "pin.slash") { commit(.unlock(id), revision: revision) }
                }
                Button("Use as Template", systemImage: "doc.on.doc") {
                    var slot = entry.slot
                    slot.id = UUID()
                    slot.seriesID = nil
                    slot.programID = nil
                    slot.day = BulkheadHealthCodec.dayString(from: Date())
                    slot.timeZone = TimeZone.current.identifier
                    copying = slot
                }
                if entry.status != .completed {
                    Button("Remove Session", systemImage: "trash", role: .destructive) { removalRevision = revision }
                }
            }
        }
    }

    private func commit(_ action: TrainingAction, revision: Int, close: Bool = false) {
        busy = true
        Task {
            defer { busy = false }
            do {
                try await state.saveTraining([action], baseRevision: revision)
                if close { dismiss() }
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

extension TrainingSlot {
    var trainSummary: String {
        if isStrength {
            let count = MergedStrengthExercise.group(exercises).count
            return count == 1 ? "1 exercise" : "\(count) exercises"
        }
        switch kind {
        case .custom:
            guard let first = blocks.first else { return "Intervals" }
            return blocks.count > 1 ? "\(blocks.count) blocks" : "\(first.iterations) × \(first.work.trainLabel)"
        case .singleGoal: return goal?.trainLabel ?? "Open"
        case .pacer:
            let distance = PlannedWorkoutStep(goalKind: .distanceMeters, goalValue: distanceMeters).trainLabel
            let time = PlannedWorkoutStep(goalKind: .timeSeconds, goalValue: durationSeconds).trainLabel
            return distance + " · " + time
        }
    }
}

extension TrainingEntry {
    var isLate: Bool {
        guard status == .planned, lift == nil, let date = slot.date else { return false }
        if slot.time == nil {
            return slot.day < BulkheadHealthCodec.dayString(from: .now, timeZone: TimeZone(identifier: slot.timeZone) ?? .current)
        }
        return Calendar.current.compare(date, to: .now, toGranularity: .minute) == .orderedAscending
    }

    var trainStatus: String? {
        if let lift, workoutID == nil {
            return lift.finishedAt == nil ? "In progress" : "Logged"
        }
        switch status {
        case .completed: return workoutID == nil ? "Completed" : "Workout linked"
        case .cancelled: return "Cancelled"
        case .skipped: return "Skipped"
        case .planned: break
        }
        return isLate ? "Overdue" : nil
    }
}

// WHY: WorkoutKit observes the false -> true transition on an already-mounted `.workoutPreview(plan, isPresented:)`.
struct WorkoutPreviewButton<Label: View>: View {
    let plan: WorkoutPlan
    @ViewBuilder let label: () -> Label
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented = true
        } label: {
            label()
        }
        .workoutPreview(plan, isPresented: $isPresented)
    }
}
