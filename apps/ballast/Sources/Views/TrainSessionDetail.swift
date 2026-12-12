// TrainSessionDetail — Session prescription, verified delivery and optional workout link.
// INVARIANT: Apple Health stays read-only. Linking matches a specific, unclaimed activity.
// WHY: A calendar slot can be overdue, marked complete by Workout or linked to an actual recording.

import SwiftUI
import WorkoutKit
import BulkheadHealth

struct TrainSessionDetail: View {
    let state: BallastAppState
    let id: UUID
    let onSave: (TrainingSlot) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var editing: TrainingSlot?
    @State private var copying: TrainingSlot?
    @State private var removalRevision: Int?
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
                        LabeledContent("Programme", value: program.name)
                    }
                    if let status = entry.trainStatus { Text(status).foregroundStyle(.secondary) }
                    if let notes = slot.notes, !notes.isEmpty { Text(notes).font(.subheadline) }
                }
                prescription(slot)
                if state.ownsCalendar {
                    if entry.status == .planned && !slot.isStrength { watchSection(entry) }
                    if entry.status == .planned || entry.status == .completed { workoutLink(entry) }
                    actions(entry)
                }
            } else {
                ContentUnavailableView("Session Removed", systemImage: "calendar.badge.minus")
            }
        }
        .navigationTitle(entry?.slot.title ?? "Session")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if state.ownsCalendar, let entry, entry.status == .planned {
                Button("Edit") { editing = entry.slot }
            }
        }
        .disabled(busy)
        .sheet(item: $editing) { slot in
            TrainSessionEditor(state: state, slot: slot, isNew: false, onSave: onSave)
        }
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

    @ViewBuilder private func prescription(_ slot: TrainingSlot) -> some View {
        if slot.isStrength {
            Section("Exercises") {
                ForEach(Array(slot.exercises.enumerated()), id: \.offset) { _, item in
                    let details = [
                        item.group.map { "Group \($0)" },
                        item.load.map { "\($0.formatted()) \(item.unit)" },
                        item.rpe.map { "RPE \($0.formatted())" },
                        item.restSeconds.map { "Rest \($0) sec" }
                    ].compactMap { $0 }
                    VStack(alignment: .leading, spacing: 3) {
                        LabeledContent(item.name, value: item.trainReps)
                        if !details.isEmpty {
                            Text(details.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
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
                if state.ownsCalendar, let plan = slot.watchPlan { WorkoutPreviewButton(plan: plan) }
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

    @ViewBuilder private func watchSection(_ entry: TrainingEntry) -> some View {
        Section("Apple Watch") {
            if entry.slot.time == nil {
                Button("Set Time for Watch", systemImage: "clock") { editing = entry.slot }
            } else if entry.delivery == .scheduled {
                Label("Start in Workout on Apple Watch", systemImage: "applewatch")
            } else if entry.isLate {
                Button("Reschedule", systemImage: "calendar") { editing = entry.slot }
            } else if entry.delivery == .outsideWindow {
                Text("Syncs when this session is within seven days.").foregroundStyle(.secondary)
            } else if state.watchAuthState == .notDetermined {
                Button("Send to Watch", systemImage: "applewatch") { Task { await state.authorizeWorkoutKit() } }
            } else if state.watchAuthState != .authorized {
                Text(state.watchAuthState == .unsupported ? "Watch scheduling unavailable" : "Allow scheduling in Watch settings.")
            } else {
                Button("Sync Watch Schedule", systemImage: "arrow.clockwise") { Task { await state.refreshTraining() } }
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
            if entry.pinned && entry.status == .planned {
                Button("Allow Agent Edits", systemImage: "pin.slash") { commit(.unlock(id), revision: revision) }
            }
            if entry.status == .planned {
                Button("Skip Session", systemImage: "forward.end") { commit(.skip(id), revision: revision) }
            } else if entry.status == .skipped {
                Button("Restore Session", systemImage: "arrow.uturn.backward") { commit(.put(entry.slot), revision: revision) }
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
        if isStrength { return exercises.count == 1 ? "1 exercise" : "\(exercises.count) exercises" }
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
        guard status == .planned, delivery != .scheduled, slot.time != nil, let date = slot.date else { return false }
        return Calendar.current.compare(date, to: .now, toGranularity: .minute) == .orderedAscending
    }

    var trainStatus: String? {
        switch status {
        case .completed: return workoutID == nil ? "Completed on Watch" : "Workout linked"
        case .cancelled: return "Cancelled"
        case .skipped: return "Skipped"
        case .planned: break
        }
        guard slot.time != nil else { return nil }
        if isLate { return "Overdue" }
        guard !slot.isStrength else { return nil }
        switch delivery {
        case .scheduled: return "Scheduled"
        case .capacity: return "Watch queue full"
        case .unconfirmed: return "Awaiting confirmation"
        case .pending: return "Pending"
        case .outsideWindow, .unavailable, .notApplicable: return nil
        }
    }
}

// WHY: WorkoutKit observes the presentation change. Install the modifier before the tap.
private struct WorkoutPreviewButton: View {
    let plan: PlannedWatchWorkout
    @State private var isPresented = false

    var body: some View {
        switch Result(catching: { try WorkoutPlanBuilder.buildWorkoutPlan(from: plan) }) {
        case .success(let workout):
            Button("Preview", systemImage: "applewatch") { isPresented = true }
                .workoutPreview(workout, isPresented: $isPresented)
        case .failure(let error):
            Label(error.localizedDescription, systemImage: "exclamationmark.triangle")
                .font(.footnote)
        }
    }
}
