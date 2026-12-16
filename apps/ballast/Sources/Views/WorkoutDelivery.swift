// WorkoutDelivery — Distinguish accepted plans from confirmed WorkoutKit occurrences.
// INVARIANT: Approval is bound to the revision and digest the person inspected.
// WHY: The Apple preview shows the prescribed workout without a second editor.
import SwiftUI
import WorkoutKit
import BulkheadHealth

struct DeliveryRow: View {
    let session: TrainingSession

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: session.status == .scheduled ? "checkmark.circle.fill" : "clock")
                .foregroundStyle(session.status == .scheduled ? Color.accentColor : Color.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(session.title).font(.headline).foregroundStyle(Color.primary)
                if let time = session.id.minute {
                    Text(session.slot?.time == nil && session.slot != nil ? session.slot?.day ?? "" :
                         time.formatted(date: .abbreviated, time: .shortened))
                        .font(.subheadline).foregroundStyle(Color.secondary)
                }
            }
            Spacer()
            Text(session.deliveryLabel).font(.caption.weight(.medium))
                .foregroundStyle(Color.secondary).multilineTextAlignment(.trailing)
        }.padding(.vertical, 4).contentShape(Rectangle())
    }
}

struct ChangeReview: View {
    let state: BallastAppState
    let request: TrainingRequest
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var failure: String?

    private var current: Bool {
        state.ownsCalendar && state.config.scopes.ballastMCP &&
            state.training.revision == request.batch.baseRevision &&
            state.trainingRequests.contains { $0.id == request.id && $0.digest == request.digest }
    }

    var body: some View {
        List {
            Section {
                LabeledContent("From", value: request.agentID)
                LabeledContent("Submitted", value: request.submittedAt.formatted(date: .abbreviated, time: .shortened))
            }
            if current, let proposal = try? TrainingProposal(request, in: state.training) {
                ForEach(Array(proposal.actions.enumerated()), id: \.offset) { _, action in
                    let id = action.slot?.id ?? action.id
                    let original = state.training.entries.first { $0.id == id }?.slot
                    Section(action.kind == .put ? (original == nil ? "Add" : "Replace") : action.kind.rawValue.capitalized) {
                        if let program = action.program {
                            Text(program.name).font(.headline)
                            Text("\(program.startDay) · \(program.weeks) weeks · \(program.timeZone)")
                        }
                        if let original {
                            Text(original.when).font(.footnote).foregroundStyle(.secondary)
                        }
                        if let id, let next = proposal.proposed[id] {
                            Text(next.when).font(.headline)
                            if let notes = next.notes { Text(notes).font(.subheadline) }
                            if let plan = state.workoutPlan(for: next) {
                                WorkoutPreviewButton(plan: plan) { Label("Preview workout", systemImage: "applewatch") }
                            }
                        }
                    }
                }
                Button("Approve changes") { decide(true) }
            } else {
                Text("This request is out of date. Ask the agent for a new preview.")
            }
            Button("Decline", role: .destructive) { decide(false) }
        }
        .disabled(busy)
        .navigationTitle("Review changes").navigationBarTitleDisplayMode(.inline)
        .alert("Couldn’t apply change", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(failure ?? "") }
    }

    private func decide(_ approve: Bool) {
        guard !busy, !approve || current else { return }
        busy = true
        Task {
            defer { busy = false }
            do { try await state.review(request, approve: approve); dismiss() }
            catch { failure = error.localizedDescription }
        }
    }
}

private extension TrainingSlot {
    var when: String {
        [title, day, time, timeZone].compactMap { $0 }.joined(separator: " · ")
    }
}

struct WatchSchedule: View {
    let state: BallastAppState

    var body: some View {
        let plans = state.upcoming
        List {
            if state.ownsCalendar, state.config.scopes.ballastMCP, !state.trainingRequests.isEmpty {
                Section("Needs approval") {
                    ForEach(state.trainingRequests) { request in
                        NavigationLink { ChangeReview(state: state, request: request) } label: {
                            LabeledContent(request.agentID, value: "\(request.batch.actions.count) changes")
                        }
                    }
                }
            }
            if state.config.watchDeliveryEnabled == false {
                Button("Resume Watch scheduling", systemImage: "play.circle") {
                    Task { await state.updateConfig(.init(watchDeliveryEnabled: true)) }
                }.disabled(state.isSaving || !state.ownsCalendar)
            }
            if plans.isEmpty {
                Label("No upcoming workouts", systemImage: "calendar")
                    .font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 5)
            }
            ForEach(plans) { session in
                if let plan = state.previewPlan(for: session) {
                    WorkoutPreviewButton(plan: plan) { DeliveryRow(session: session) }
                } else {
                    DeliveryRow(session: session)
                }
            }
        }
        .refreshable { await state.refreshTraining() }
        .navigationTitle("Watch schedule").navigationBarTitleDisplayMode(.inline)
    }
}

struct BridgeActivity: View {
    let state: BallastAppState
    @State private var undo: Int?

    var body: some View {
        List {
            if state.ownsCalendar && state.training.canUndo(for: .bridge) {
                Button("Undo last schedule change", systemImage: "arrow.uturn.backward") { undo = state.training.revision }
                    .confirmationDialog("Undo the last schedule change?", isPresented: Binding(
                        get: { undo != nil }, set: { if !$0 { undo = nil } }), titleVisibility: .visible, presenting: undo
                    ) { revision in
                        Button("Undo") {
                            Task {
                                do { try await state.undoTraining(revision) }
                                catch { state.statusMessage = error.localizedDescription }
                            }
                        }
                    }
            }
            if state.activity.isEmpty && state.training.receipts.isEmpty {
                Label("No requests yet", systemImage: "clock").foregroundStyle(.secondary)
            }
            Section("Decisions") {
                ForEach(state.training.receipts.suffix(24).reversed()) { receipt in
                    VStack(alignment: .leading, spacing: 3) {
                        LabeledContent(receipt.agentID, value: receipt.status.capitalized)
                        if let message = receipt.message { Text(message).font(.footnote).foregroundStyle(.secondary) }
                    }
                }
            }
            Section("Agent requests") {
                ForEach(state.activity) { action in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(action.item.action.title)
                        Text("\(action.agent) · \(action.item.date.formatted())")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("Activity").navigationBarTitleDisplayMode(.inline)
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
