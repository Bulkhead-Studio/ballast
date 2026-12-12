// TrainTargetEditor — One manual or proposed occurrence with its own cancel boundary.
// INVARIANT: A target sheet captures the original revision and never replaces dates or other exercises.
// WHY: The same controls should work on Thursday's session and on an agent's suggested Thursday.

import SwiftUI
import BulkheadHealth

struct TrainTarget: Identifiable {
    let slot: TrainingSlot
    let index: Int?
    let revision: Int
    var id: UUID { slot.id }
}

struct TrainTargetEditor: View {
    let target: TrainTarget
    let calendar: TrainingCalendar
    let reviewing: Bool
    let library: StrengthLibrary
    let save: @MainActor (TrainingSlot) async throws -> Void
    @State private var draft: TrainDraft
    @State private var saving = false
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    init(target: TrainTarget, calendar: TrainingCalendar, reviewing: Bool, library: StrengthLibrary? = nil,
         save: @escaping @MainActor (TrainingSlot) async throws -> Void) {
        self.target = target
        self.calendar = calendar
        self.reviewing = reviewing
        self.library = library ?? calendar.strengthLibrary
        self.save = save
        _draft = State(initialValue: TrainDraft(target.slot))
    }

    private var value: TrainingSlot {
        var slot = target.slot
        if let index = target.index {
            slot.exercises[index] = draft.exercises[index].target
        } else {
            slot = draft.value
            slot.title = target.slot.title
            slot.notes = target.slot.notes
        }
        return slot
    }

    var body: some View {
        NavigationStack {
            Group {
                if let index = target.index {
                    LiftPrescription(exercise: $draft.exercises[index].target, library: .constant(library),
                                     calendar: calendar, targetOnly: true)
                } else {
                    Form { TrainRunFields(draft: $draft) }
                        .navigationTitle(target.slot.title)
                }
            }
            .navigationSubtitle(target.slot.day.trainWeekdayLabel)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    Text(reviewing ? "Review before applying. Only this occurrence will be pinned." :
                            "Only this session changes. It will be pinned.")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button {
                        guard !saving else { return }
                        saving = true
                        let change = value
                        Task {
                            defer { saving = false }
                            do { try await save(change); dismiss() }
                            catch { failure = error.localizedDescription }
                        }
                    } label: {
                        Text(reviewing ? "Back to Review" : "Save This Session")
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 32)
                    }
                    .buttonStyle(.glassProminent).controlSize(.large)
                    .disabled(!reviewing && value == target.slot)
                }
                .padding(.horizontal, 20).padding(.vertical, 8).background(.bar)
            }
        }
        .disabled(saving).interactiveDismissDisabled(saving)
        .alert("Check Target", isPresented: Binding(get: { failure != nil }, set: { _ in failure = nil })) {
            Button("OK", role: .cancel) {}
        } message: { Text(failure ?? "") }
    }
}
