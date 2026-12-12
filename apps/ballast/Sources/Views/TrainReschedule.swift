// TrainReschedule — Preview a civil-date shift from the existing Train week.
// INVARIANT: Commit exactly the displayed batch against the original revision.
// WHY: Moving one missed occurrence must never silently move a fixed run.

import SwiftUI
import BulkheadHealth

struct TrainReschedule: View {
    let state: BallastAppState
    let entry: TrainingEntry
    let onSave: (TrainingSlot) -> Void
    @State private var calendar: TrainingCalendar
    @State private var day: String
    @State private var shift = false
    @State private var busy = false
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    init(state: BallastAppState, entry: TrainingEntry, onSave: @escaping (TrainingSlot) -> Void) {
        self.state = state
        self.entry = entry
        self.onSave = onSave
        _calendar = State(initialValue: state.training)
        let today = BulkheadHealthCodec.dayString(from: Date(), timeZone: TimeZone(identifier: entry.slot.timeZone) ?? .current)
        let end = state.training.programs.first { $0.id == entry.slot.programID }?.trainEndDay ?? "9999-12-31"
        _day = State(initialValue: min(end, max(today, TrainWeek.shift(entry.slot.day, by: 1))))
    }

    var body: some View {
        let block = calendar.programs.first { $0.id == entry.slot.programID }
        let preview = Result { try calendar.reschedule(entry.id, to: day, shiftRemaining: shift) }
        NavigationStack {
            Form {
                Section {
                    TrainDayPicker(label: "Move to", day: $day, program: block)
                    if block != nil {
                        Toggle("Shift later unpinned lifts", isOn: $shift)
                    }
                }
                switch preview {
                case .success(let moves):
                    Section("Changes") {
                        ForEach(Array(moves.enumerated()), id: \.offset) { _, action in
                            if let session = calendar.entries.first(where: { $0.id == action.id }), let date = action.day {
                                LabeledContent(session.slot.title, value: session.slot.day.trainDateLabel + " → " + date.trainDateLabel)
                            }
                        }
                    }
                    let moving = Set(moves.compactMap(\.id))
                    let dates = Set(moves.compactMap(\.day))
                    let fixed = calendar.entries.filter {
                        dates.contains($0.slot.day) && !moving.contains($0.id) && $0.status == .planned
                    }
                    if !fixed.isEmpty {
                        Section("Already scheduled · unchanged") {
                            ForEach(fixed) { item in
                                LabeledContent(item.slot.title, value: item.slot.day.trainDateLabel)
                            }
                        }
                    }
                case .failure(let error):
                    Text(error.localizedDescription).foregroundStyle(.secondary)
                }
                if let failure { Text(failure).foregroundStyle(.red) }
            }
            .navigationTitle("Move Session")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Move") {
                        guard case .success(let moves) = preview else { return }
                        busy = true
                        Task {
                            defer { busy = false }
                            do {
                                try await state.saveTraining(moves, baseRevision: calendar.revision)
                                var slot = entry.slot
                                slot.day = day
                                onSave(slot)
                                dismiss()
                            } catch { failure = error.localizedDescription }
                        }
                    }.disabled((try? preview.get()) == nil)
                }
            }
        }
        .disabled(busy)
        .interactiveDismissDisabled(busy)
    }
}
