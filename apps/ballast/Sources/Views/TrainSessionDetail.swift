// TrainSessionDetail — Session prescription, verified delivery and optional workout link.
// INVARIANT: Health recording is opt-in. Linking matches a specific, unclaimed activity.
// WHY: A calendar slot can be overdue, marked complete by Workout or linked to an actual recording.

import SwiftUI
import WorkoutKit
import BulkheadHealth

struct TrainSessionDetail: View {
    let state: BallastAppState
    let id: UUID
    let onSave: (TrainingSlot) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var setAsideRevision: Int?
    @State private var moving = false
    @State private var editing: TrainingSlot?
    @State private var copying: TrainingSlot?
    @State private var target: TrainTarget?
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
                        LabeledContent("Program", value: program.name)
                    }
                    if let status = entry.trainStatus { Text(status).foregroundStyle(.secondary) }
                    if let notes = slot.notes, !notes.isEmpty { Text(notes).font(.subheadline) }
                }
                if state.ownsCalendar && slot.isStrength && (entry.status == .planned || entry.lift != nil) {
                    liftActions(entry)
                }
                if !slot.isStrength || !slot.exercises.isEmpty { prescription(slot) }
                if state.ownsCalendar {
                    if entry.status == .planned && !slot.isStrength { watchSection(entry) }
                    if entry.status == .completed || (entry.status == .planned && entry.lift == nil) { workoutLink(entry) }
                    if entry.lift == nil || entry.status == .completed { actions(entry) }
                }
            } else {
                ContentUnavailableView("Session Removed", systemImage: "calendar.badge.minus")
            }
        }
        .navigationTitle(entry?.slot.title ?? "Session")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if state.ownsCalendar, let entry, entry.status == .planned, entry.lift == nil {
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
                ForEach(slot.exercises.indices, id: \.self) { index in
                    let item = slot.exercises[index]
                    let editable = state.ownsCalendar && entry?.status == .planned && entry?.lift == nil
                    let library = state.training.strengthLibrary
                    let revision = state.training.revision
                    Button {
                        target = TrainTarget(slot: slot, index: index, revision: revision)
                    } label: {
                        HStack(spacing: 10) {
                            if let group = item.group, !group.isEmpty {
                                let order = slot.exercises[...index].filter { $0.group == group }.count
                                Text("\(group)\(order)").font(.subheadline.bold()).foregroundStyle(.tint)
                            }
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 6) {
                                    if let kind = Equipment(item, in: library) {
                                        TrainEquipmentGlyph(kind: kind, width: 22).foregroundStyle(.secondary)
                                    }
                                    Text(item.name).font(.headline)
                                }
                                Text(item.summary(library)).font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            if editable { Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary) }
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!editable)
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

    @ViewBuilder private func liftActions(_ entry: TrainingEntry) -> some View {
        let revision = state.training.revision
        Section {
            if let log = entry.lift {
                Button(log.owner == .phone && log.finishedAt == nil ? "Resume Lift" : "View Log", systemImage: "list.bullet.clipboard") {
                    state.openActiveLift(id)
                }
                if log.owner == .watch && log.finishedAt == nil {
                    if log.setAside == true {
                        Text("Set aside. Other lifts can start while this one waits for the original Watch.")
                    } else {
                        Button("Set Aside Lost Watch Session") { setAsideRevision = revision }
                            .confirmationDialog("Keep this lift reserved and allow other lifts to start?",
                                                isPresented: Binding(get: { setAsideRevision != nil },
                                                                     set: { if !$0 { setAsideRevision = nil } }),
                                                titleVisibility: .visible, presenting: setAsideRevision) { held in
                                Button("Set Aside") {
                                    Task {
                                        do { try await state.performLift(.init(sessionID: id, revision: held, action: .setWatchAside)) }
                                        catch { failure = error.localizedDescription }
                                    }
                                }
                            } message: { _ in
                                Text("Only the original Watch can finish this lift. Its sets can still sync later.")
                            }
                    }
                    let paired = state.wrist?.active == log.id
                    Label(paired ? "On Apple Watch" : "Waiting for Apple Watch", systemImage: "applewatch")
                    Button("Retry Watch Sync", systemImage: "arrow.triangle.2.circlepath") { state.retryWatch() }
                    Text("Finish or return this session from the same Watch. This phone shows confirmed sets.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if log.finishedAt != nil {
                    ForEach(Array(log.orderedExercises.enumerated()), id: \.offset) { _, exercise in
                        if let advice = state.training.suggestion(for: exercise) {
                            VStack(alignment: .leading) {
                                Text("\(exercise.name) · \(advice.kind == .hold ? "Hold" : "Next")").font(.headline)
                                if advice.kind != .hold {
                                    let weight = advice.load.map { exercise.weight($0, state.training.strengthLibrary) + " × " } ?? ""
                                    Text("\(weight)\(advice.count) \(exercise.seconds == nil ? "reps" : "sec")")
                                }
                                Text(advice.reason).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            } else {
                if let wrist = state.wrist, wrist.active == nil {
                    Button("Prepare on Apple Watch", systemImage: "applewatch") {
                        busy = true
                        Task {
                            defer { busy = false }
                            do { try await state.prepareWatch(sessionID: id, revision: revision) }
                            catch { failure = error.localizedDescription }
                        }
                    }
                }
                LiftStartButton(state: state, plannedID: id) { startedID in state.openActiveLift(startedID) }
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
            if state.isWatchAppAvailable && LiftHealthRecorder.supportedCardioActivity(from: entry.slot.activity) != nil {
                Button("Start on Apple Watch", systemImage: "applewatch.radiowaves.left.and.right") {
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            try await state.launchCardioOnWatch(
                                entry: entry,
                                activity: entry.slot.activity,
                                title: entry.slot.title,
                                indoor: entry.slot.indoor
                            )
                        } catch {
                            failure = error.localizedDescription
                        }
                    }
                }
            }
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
                    if slot.isStrength, let log = entry.lift { slot.exercises = log.orderedExercises }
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
        guard status == .planned, delivery != .scheduled, lift == nil, let date = slot.date else { return false }
        if slot.time == nil {
            return slot.day < BulkheadHealthCodec.dayString(from: .now, timeZone: TimeZone(identifier: slot.timeZone) ?? .current)
        }
        return Calendar.current.compare(date, to: .now, toGranularity: .minute) == .orderedAscending
    }

    var trainStatus: String? {
        if let lift, workoutID == nil {
            if lift.setAside == true && lift.finishedAt == nil { return "Waiting for Watch" }
            return lift.finishedAt == nil ? "In progress" : "Logged"
        }
        switch status {
        case .completed: return workoutID == nil ? "Completed on Watch" : "Workout linked"
        case .cancelled: return "Cancelled"
        case .skipped: return "Skipped"
        case .planned: break
        }
        if isLate { return "Overdue" }
        guard slot.time != nil else { return nil }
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
