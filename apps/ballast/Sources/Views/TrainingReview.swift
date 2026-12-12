// TrainingReview — One approval for a whole proposed block, plus limited delegation.
// INVARIANT: Only the iPhone can delegate future edits, undo them or change the writer.
// WHY: Keep agent controls off the daily schedule except when a decision is waiting.

import SwiftUI
import BulkheadHealth

struct TrainingReviewButton: View {
    let state: BallastAppState

    var prominent = false
    @State private var openRequest: TrainingRequest?

    var body: some View {
        let count = state.trainingRequests.reduce(0) { $0 + $1.batch.actions.count }
        let title = state.ownsCalendar ? (count == 0 ? "Programme Changes" : "Review \(count) " + (count == 1 ? "change" : "changes")) : "Manage on This iPhone"
        Button {
            if prominent && state.ownsCalendar && state.trainingRequests.count == 1 && state.trainingUnreadable == 0 {
                openRequest = state.trainingRequests.first
            } else { state.sheet = .trainingReview }
        } label: {
            if prominent {
                HStack(spacing: 12) {
                    Image(systemName: "checklist").font(.title3).foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.headline)
                        if state.ownsCalendar, let first = state.trainingRequests.first {
                            Text(state.trainingRequests.count > 1 ? "\(state.trainingRequests.count) proposals" : "\(first.agentID) · via Ballast MCP")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                }.foregroundStyle(.primary).padding(.vertical, 2).contentShape(Rectangle())
            } else { Label(title, systemImage: "checklist") }
        }
        .buttonStyle(.plain)
        .sheet(item: $openRequest) { request in
            NavigationStack {
                TrainProposalReview(state: state, request: request)
                    .toolbar { ToolbarItem(placement: .cancellationAction) {
                        Button("Close", systemImage: "xmark") { openRequest = nil }
                    } }
            }
        }
    }
}

struct TrainingReviewSheet: View {
    let state: BallastAppState
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var failure: String?
    @State private var undoRevision: Int?
    @State private var confirmClaim = false

    var body: some View {
        NavigationStack {
            List {
                if !state.ownsCalendar {
                    Button("Manage Calendar on This iPhone") { confirmClaim = true }
                        .confirmationDialog("Transfer the calendar to this iPhone and clear agent permissions?",
                                            isPresented: $confirmClaim, titleVisibility: .visible) {
                            Button("Transfer") { perform { try await state.claimTraining() } }
                        }
                } else {
                    if state.config.aiEnabled { requests }
                    if state.externalAgentsEnabled { permissions }
                    if state.training.canUndo(for: state.features) {
                        Button("Undo Last Calendar Edit", systemImage: "arrow.uturn.backward") {
                            undoRevision = state.training.revision
                        }
                        .confirmationDialog("Undo the last edit and update the Watch schedule?", isPresented: Binding(
                            get: { undoRevision != nil }, set: { if !$0 { undoRevision = nil } }
                        ), titleVisibility: .visible, presenting: undoRevision) { revision in
                            Button("Undo Edit") { perform { try await state.undoTraining(revision) } }
                        }
                    }
                }
                if state.config.aiEnabled && !state.training.receipts.isEmpty {
                    Section("Recent Decisions") {
                        ForEach(state.training.receipts.suffix(8).reversed()) { receipt in
                            VStack(alignment: .leading) {
                                LabeledContent(receipt.agentID, value: receipt.status.capitalized)
                                if let message = receipt.message { Text(message).font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                    }
                }
                if state.features.running {
                    Section("Apple Watch") {
                        if let capacity = state.training.capacity {
                            LabeledContent("Scheduled", value: "\(state.scheduledWatchPlans.count) / \(capacity)")
                        }
                        if let date = state.training.lastReconciledAt {
                            LabeledContent("Last checked", value: date.formatted(date: .abbreviated, time: .shortened))
                        }
                        Text("Timed cardio sessions sync for the next seven days. Your full calendar stays in Ballast.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(busy)
            .navigationTitle("Programme Changes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .alert("Couldn’t Apply Change", isPresented: Binding(
                get: { failure != nil }, set: { if !$0 { failure = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: { Text(failure ?? "") }
        }
    }

    @ViewBuilder private var requests: some View {
        if state.trainingUnreadable > 0 {
            Label("Couldn’t read \(state.trainingUnreadable) changes. They haven’t been applied.", systemImage: "exclamationmark.triangle")
                .font(.footnote)
        } else if state.trainingRequests.isEmpty {
            Label("No pending changes", systemImage: "checkmark.circle")
        }
        ForEach(state.trainingRequests) { request in
            NavigationLink {
                TrainProposalReview(state: state, request: request)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(request.agentID).font(.headline)
                    Text("Review changes · \(request.batch.actions.count)").font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private var permissions: some View {
        Section {
            NavigationLink("Agents") { AgentAccessView(state: state) }
            if let grant = state.training.grant {
                let name = state.training.visiblePrograms(for: state.features).first { $0.id == grant.programID }?.name ?? "this programme"
                Text("\(grant.agentID) can apply existing queued edits in \(name) through \(grant.throughDay).")
                Button("Revoke Access", role: .destructive) { perform { try await state.changeDelegation(nil) } }
            }
        } header: {
            Text("Programme Delegation")
        } footer: {
            Text("Use Agents for automatic changes across programmes. Pinned workouts always stay protected.")
        }
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do { try await operation() }
            catch { failure = error.localizedDescription }
        }
    }
}
