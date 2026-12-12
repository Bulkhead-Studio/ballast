// LiftControls — Entry points for live workouts and edits to one occurrence.
// INVARIANT: Every sheet commits against the revision captured when it opened.
// WHY: Dismissing a sheet leaves the library, workout, and template unchanged.

import SwiftUI
import BulkheadHealth

struct LiftStartButton: View {
    let state: BallastAppState
    let plannedID: UUID?
    let open: (UUID) -> Void
    @AppStorage("ballast.lift.includeHealth") private var includeHealth = false
    @State private var failure: String?
    private var title: String { plannedID == nil ? "Start Empty Lift" : "Start Lift" }

    var body: some View {
        let revision = state.training.revision
        let recorder = LiftHealthRecorder.shared
        HStack {
            Button {
                Task {
                    do {
                        let id = try await recorder.start(state: state, plannedID: plannedID,
                                                          revision: revision, health: includeHealth)
                        open(id)
                    } catch { failure = error.localizedDescription }
                }
            } label: {
                Label(title, systemImage: "play.fill").font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }
            .accessibilityLabel(title)
            .buttonStyle(.borderless)
            Menu {
                Picker("Record on iPhone", selection: $includeHealth) {
                    Label("Sets Only", systemImage: "list.bullet").tag(false)
                    Label("Sets and Apple Health", systemImage: "heart.fill").tag(true)
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: includeHealth ? "heart.fill" : "list.bullet")
                    Text(includeHealth ? "Health" : "Sets only")
                    Image(systemName: "chevron.up.chevron.down").font(.caption2)
                }.font(.footnote).frame(minHeight: 44)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Lift recording")
            .accessibilityValue(includeHealth ? "Sets and Apple Health" : "Sets Only")
        }
        .disabled(recorder.starting || state.training.entries.contains { $0.lift?.active == true })
        .alert("Couldn’t Start Lift", isPresented: Binding(get: { failure != nil }, set: { _ in failure = nil })) {
            Button("OK", role: .cancel) {}
        } message: { Text(failure ?? "") }
    }
}

struct LiftChange: Identifiable {
    enum Kind { case add, edit(Int), reorder }
    let id = UUID()
    let kind: Kind
    let log: LiftRecord
    let calendar: TrainingCalendar
}

struct LiftChangeSheet: View {
    let change: LiftChange
    let save: (LiftAction) -> Void
    @State private var library: StrengthLibrary
    @State private var target: StrengthExercise?
    @State private var order: [Int]
    @Environment(\.dismiss) private var dismiss

    init(change: LiftChange, save: @escaping (LiftAction) -> Void) {
        self.change = change
        self.save = save
        _library = State(initialValue: change.calendar.strengthLibrary)
        _order = State(initialValue: change.log.executionOrder)
        if case .edit(let index) = change.kind {
            _target = State(initialValue: change.log.liveExercises[index])
        }
    }

    private func commit(_ exercise: StrengthExercise, index: Int?) {
        let edits = library == change.calendar.strengthLibrary ? nil : LiftLibrarySelection(library)
        save(.exercise(index: index, target: exercise, library: edits))
    }

    var body: some View {
        switch change.kind {
        case .add:
            ExercisePicker(library: $library, calendar: change.calendar) { exercise in
                var exercise = exercise
                if exercise.restSeconds == nil { exercise.restSeconds = 90 }
                commit(exercise, index: nil)
            }
        case .edit(let index):
            if let value = Binding($target) {
                NavigationStack {
                    LiftPrescription(exercise: value, library: $library, calendar: change.calendar)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Save") { commit(value.wrappedValue, index: index); dismiss() }
                            }
                        }
                }
            }
        case .reorder:
            let exercises = change.log.liveExercises
            NavigationStack {
                List {
                    ForEach(order, id: \.self) { index in
                        Text(exercises[index].name)
                            .deleteDisabled(change.log.rows.contains { $0.index == index })
                    }
                    .onMove { order.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { order.remove(atOffsets: $0) }
                }
                .environment(\.editMode, .constant(.active))
                .navigationTitle("Reorder Exercises")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { save(.reorder(order)); dismiss() }
                    }
                }
            }
        }
    }
}
