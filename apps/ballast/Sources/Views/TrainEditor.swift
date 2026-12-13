// TrainEditor — Manual, offline edits of programmes, weeks and individual prescriptions.
// INVARIANT: Commit a sheet against the calendar revision it opened on.
// WHY: A stale form must never replace a newer agent or user edit silently.

import SwiftUI
import BulkheadHealth

private struct TrainEditorForm<Fields: View>: View {
    let state: BallastAppState
    let title: String
    let revision: Int
    let canSave: Bool
    var library: StrengthLibrary? = nil
    let actions: () -> [TrainingAction]
    let onSave: () -> Void
    @ViewBuilder var fields: () -> Fields
    @State private var saving = false
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form { fields() }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            saving = true
                            let changes = actions()
                            Task {
                                defer { saving = false }
                                do {
                                    try await state.saveTraining(changes, baseRevision: revision, library: library)
                                    onSave()
                                    dismiss()
                                } catch {
                                    failure = error.localizedDescription
                                }
                            }
                        }
                        .disabled(!canSave || saving)
                    }
                }
        }
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .alert("Couldn’t Save", isPresented: Binding(
            get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: { Text(failure ?? "") }
    }
}

struct TrainProgramEditor: View {
    let state: BallastAppState
    let onSave: (TrainingProgram) -> Void
    @State private var program: TrainingProgram
    @State private var revision: Int

    init(state: BallastAppState, program: TrainingProgram, onSave: @escaping (TrainingProgram) -> Void) {
        self.state = state
        self.onSave = onSave
        _program = State(initialValue: program)
        _revision = State(initialValue: state.training.revision)
    }

    var body: some View {
        let isNew = !state.training.visiblePrograms(for: state.features).contains { $0.id == program.id }
        TrainEditorForm(state: state, title: isNew ? "New Program" : "Edit Program", revision: revision,
                        canSave: !program.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                        actions: { [.program(program)] }, onSave: { onSave(program) }) {
            TextField("Program Name", text: $program.name)
            TrainDayPicker(label: "Starts", day: $program.startDay)
            Stepper("Weeks · \(program.weeks)", value: $program.weeks, in: 1...52)
            LabeledContent("Ends", value: program.trainEndDay.trainWeekdayLabel)
            LabeledContent("Time Zone", value: program.timeZone)
        }
    }
}

struct TrainCopyEditor: View {
    let state: BallastAppState
    let onSave: () -> Void
    @State private var slots: [TrainingSlot]
    @State private var limit: Int
    @State private var revision: Int
    @State private var copies = 1

    init(state: BallastAppState, slots: [TrainingSlot], limit: Int, onSave: @escaping () -> Void) {
        self.state = state
        self.onSave = onSave
        _slots = State(initialValue: slots)
        _limit = State(initialValue: max(1, limit))
        _revision = State(initialValue: state.training.revision)
    }

    var body: some View {
        let copiesToAdd = TrainWeek.copies(of: slots, count: copies)
        let existing = state.training.entries.filter { $0.status != .cancelled }
        let duplicate = copiesToAdd.contains { item in
            existing.contains { $0.slot.day == item.day && ($0.slot.seriesID ?? $0.id) == item.seriesID }
        }
        TrainEditorForm(state: state, title: "Copy Week", revision: revision,
                        canSave: !duplicate && !slots.isEmpty, actions: { copiesToAdd.map { .put($0) } }, onSave: onSave) {
            Section {
                Stepper("Additional weeks · \(copies)", value: $copies, in: 1...limit)
                LabeledContent("New Sessions", value: "\(copiesToAdd.count)")
                if let start = copiesToAdd.first, let last = copiesToAdd.last {
                    if start.day == last.day {
                        LabeledContent("Date", value: start.day.trainWeekdayLabel)
                    } else {
                        LabeledContent("Dates", value: start.day.trainDateLabel + " – " + last.day.trainDateLabel)
                    }
                }
                if duplicate {
                    Label("A copy already exists on one of these days.", systemImage: "exclamationmark.triangle")
                }
            }
            Section("Repeating") {
                ForEach(slots) { slot in
                    LabeledContent(slot.title, value: slot.day.trainDateLabel)
                }
            }
        }
    }
}

struct TrainSessionEditor: View {
    let state: BallastAppState
    let isNew: Bool
    let onSave: (TrainingSlot) -> Void
    @State private var calendar: TrainingCalendar
    @State private var draft: TrainDraft
    @State private var library: StrengthLibrary
    @State private var allFuture = false
    @State private var occurrences = 1

    init(state: BallastAppState, slot: TrainingSlot, isNew: Bool, onSave: @escaping (TrainingSlot) -> Void) {
        self.state = state
        self.isNew = isNew
        self.onSave = onSave
        _calendar = State(initialValue: state.training)
        _draft = State(initialValue: TrainDraft(slot))
        _library = State(initialValue: state.training.strengthLibrary)
    }

    private var program: TrainingProgram? { calendar.visiblePrograms(for: state.features).first { $0.id == draft.slot.programID } }
    private var original: TrainingSlot? { calendar.entries.first { $0.id == draft.slot.id }?.slot }

    private var future: [TrainingSlot] {
        guard let original else { return [] }
        return calendar.entries.filter {
            $0.status == .planned && $0.lift == nil && !$0.pinned && $0.slot.day > original.day &&
            $0.slot.programID == original.programID && $0.slot.activity == original.activity &&
            $0.slot.kind == original.kind && $0.slot.seriesID == (original.seriesID ?? original.id)
        }.map(\.slot)
    }

    private var maxWeeks: Int {
        guard let program, let week = TrainWeek(day: draft.slot.day, program: program).number else { return 52 }
        return min(52, max(1, program.weeks - week + 1))
    }

    private var actions: [TrainingAction] {
        let value = draft.value
        var edits: [TrainingAction] = [.put(value, repeatWeeks: isNew && occurrences > 1 ? occurrences : nil)]
        if allFuture, let original {
            edits += future.map { .put(TrainWeek.replacing($0, original: original, with: value)) }
        }
        return edits
    }

    var body: some View {
        let newActivityTitle: String = switch draft.slot.activity {
        case "cycling": "New Ride"
        case "walking": "New Walk"
        case "swimming": "New Swim"
        case "running": "New Run"
        default: draft.slot.isStrength ? "New Lift" : "New Workout"
        }
        let title = isNew ? newActivityTitle : "Edit Session"
        TrainEditorForm(state: state, title: title, revision: calendar.revision, canSave: ready,
                        library: library == calendar.strengthLibrary ? nil : library,
                        actions: { actions }, onSave: { onSave(draft.value) }) {
            Section {
                TextField("Session Name", text: $draft.slot.title)
                if !calendar.visiblePrograms(for: state.features).isEmpty {
                    Picker("Program", selection: $draft.slot.programID) {
                        Text("Standalone").tag(UUID?.none)
                        ForEach(calendar.visiblePrograms(for: state.features)) { block in Text(block.name).tag(Optional(block.id)) }
                    }
                    .onChange(of: draft.slot.programID) { _, _ in
                        if let program {
                            draft.slot.day = min(max(draft.slot.day, program.startDay), program.trainEndDay)
                            draft.slot.timeZone = program.timeZone
                        }
                    }
                }
            }
            schedule
            if draft.slot.isStrength {
                TrainStrengthFields(exercises: $draft.exercises, library: $library, calendar: calendar)
            } else {
                TrainRunFields(draft: $draft)
            }
            Section {
                TextField("Notes", text: $draft.notes, axis: .vertical)
            }
            if !isNew && !future.isEmpty {
                Section {
                    Toggle("Also edit \(future.count) future copies", isOn: $allFuture)
                } footer: {
                    Text("Pinned, skipped and completed copies stay unchanged.")
                }
            }
        }
    }

    private var ready: Bool {
        let slot = draft.value
        guard !slot.title.isEmpty, isNew || slot != original || library != calendar.strengthLibrary else { return false }
        if slot.isStrength {
            return !slot.exercises.isEmpty && slot.exercises.allSatisfy {
                !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.minReps <= $0.maxReps
            }
        }
        return slot.kind != .custom || slot.warmup != nil || !slot.blocks.isEmpty || slot.cooldown != nil
    }

    private var schedule: some View {
        Section {
            TrainDayPicker(label: "Day", day: $draft.slot.day, program: program)
            Toggle("Set Time", isOn: Binding(
                get: { draft.slot.time != nil },
                set: { draft.slot.time = $0 ? "07:00" : nil }
            ))
            if draft.slot.time != nil {
                DatePicker("Time", selection: clock, displayedComponents: .hourAndMinute)
                    .environment(\.timeZone, .gmt)
                if draft.slot.timeZone != TimeZone.current.identifier {
                    LabeledContent("Time Zone", value: draft.slot.timeZone)
                }
            }
            if calendar.entries.contains(where: {
                $0.id != draft.slot.id && $0.status == .planned && $0.slot.day == draft.slot.day && $0.slot.time == draft.slot.time
            }) {
                Stepper("Order · \(draft.slot.order + 1)", value: $draft.slot.order, in: 0...999)
            }
            if isNew && maxWeeks > 1 {
                Stepper(occurrences == 1 ? "Once" : "Weekly · \(occurrences) weeks", value: $occurrences, in: 1...maxWeeks)
            }
        } footer: {
            if !draft.slot.isStrength {
                Text(draft.slot.time == nil ? "Set a time to schedule this workout on Apple Watch." :
                        "Watch scheduling covers the next seven days, subject to available space.")
            }
        }
        .onChange(of: maxWeeks) { _, limit in occurrences = min(limit, occurrences) }
    }

    private var clock: Binding<Date> {
        Binding(get: {
            let hour = Int(draft.slot.time?.prefix(2) ?? "") ?? 7
            let minute = Int(draft.slot.time?.suffix(2) ?? "") ?? 0
            return Date(timeIntervalSince1970: Double(hour * 3600 + minute * 60))
        }, set: { date in
            let time = TrainWeek.calendar.dateComponents([.hour, .minute], from: date)
            draft.slot.time = String(format: "%02d:%02d", time.hour ?? 0, time.minute ?? 0)
        })
    }
}

struct TrainDayPicker: View {
    let label: String
    @Binding var day: String
    var program: TrainingProgram?

    var body: some View {
        let start = program.map { TrainWeek.date($0.startDay) } ?? Date.distantPast
        let end = program.map { TrainWeek.date($0.trainEndDay) } ?? Date.distantFuture
        DatePicker(label, selection: Binding(
            get: { TrainWeek.date(day) }, set: { day = TrainWeek.key($0) }
        ), in: start...end, displayedComponents: .date)
        .environment(\.timeZone, .gmt)
        .environment(\.calendar, TrainWeek.calendar)
    }
}
