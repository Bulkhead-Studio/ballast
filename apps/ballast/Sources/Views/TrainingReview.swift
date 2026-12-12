// TrainingReview — One approval for a whole proposed block, plus limited delegation.
// INVARIANT: Only the iPhone can delegate future edits, undo them or change the writer.
// WHY: Keep agent controls off the daily schedule except when a decision is waiting.

import SwiftUI
import BulkheadHealth

struct TrainingReviewButton: View {
    let state: BallastAppState

    var body: some View {
        let count = state.trainingReviewCount
        let title = state.ownsCalendar ? (count == 0 ? "Programme Changes" : "Review Changes (\(count))") : "Manage on This iPhone"
        Button(title, systemImage: "checklist") {
            state.sheet = .trainingReview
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
                    requests
                    permissions
                    if state.training.canUndo {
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
                if !state.training.receipts.isEmpty {
                    Section("Recent Decisions") {
                        ForEach(state.training.receipts.suffix(8).reversed()) { receipt in
                            VStack(alignment: .leading) {
                                LabeledContent(receipt.agentID, value: receipt.status.capitalized)
                                if let message = receipt.message { Text(message).font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                    }
                }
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
            Section {
                ForEach(Array(request.batch.actions.enumerated()), id: \.offset) { _, action in
                    proposal(action)
                }
                Button("Approve Changes") { perform { try await state.reviewTraining(request, approve: true) } }
                    .disabled(request.batch.baseRevision != state.training.revision || !state.config.scopes.telegraphMCP)
                Button("Decline", role: .destructive) { perform { try await state.reviewTraining(request, approve: false) } }
            } header: {
                Text(request.agentID)
            } footer: {
                if request.batch.baseRevision != state.training.revision {
                    Text("Your calendar changed. Request an updated proposal.")
                }
            }
        }
    }

    @ViewBuilder private func proposal(_ action: TrainingAction) -> some View {
        let prior = state.training.entries.first { $0.id == (action.slot?.id ?? action.id) }
        if let program = action.program {
            LabeledContent(program.name, value: "\(program.weeks) weeks")
            Text("From \(program.startDay) · \(program.timeZone)").font(.caption)
        } else if let slot = action.slot {
            DisclosureGroup {
                if let prior { Text("Previously · \(prior.slot.title) · \(prior.slot.day) · \(prior.slot.trainSummary)") }
                Text("\(slot.day) · \(slot.time ?? "Any time") · \(slot.timeZone)")
                Text(slot.trainSummary)
                if slot.isStrength {
                    ForEach(Array(slot.exercises.enumerated()), id: \.offset) { _, exercise in
                        let weight = exercise.load.map { " · \($0.formatted()) \(exercise.unit)" } ?? ""
                        let effort = exercise.rpe.map { " · RPE \($0.formatted())" } ?? ""
                        let rest = exercise.restSeconds.map { " · \($0) sec rest" } ?? ""
                        let group = exercise.group.map { "\($0) · " } ?? ""
                        Text("\(group)\(exercise.name) · \(exercise.trainReps)\(weight)\(effort)\(rest)")
                    }
                }
                if let warmup = slot.warmup { step("Warm-up", warmup) }
                ForEach(Array(slot.blocks.enumerated()), id: \.offset) { _, block in
                    step("\(block.iterations) × work", block.work)
                    if let recovery = block.recovery { step("Recovery", recovery) }
                }
                if let cooldown = slot.cooldown { step("Cooldown", cooldown) }
                if let notes = slot.notes { Text(notes) }
            } label: {
                VStack(alignment: .leading) {
                    Text(slot.title)
                    let count = action.repeatWeeks ?? 1
                    Text(count > 1 ? "\(slot.day) · \(count) weeks" : slot.day)
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } else {
            LabeledContent(action.kind.rawValue.capitalized, value: prior?.slot.title ?? "Session")
            if let previous = prior?.slot {
                let source = "\(previous.day) \(previous.time ?? "")"
                if let day = action.day {
                    Text("\(source) → \(day) \(action.time ?? previous.time ?? "")").font(.footnote)
                } else {
                    Text(source).font(.footnote)
                }
            }
        }
    }

    private func step(_ name: String, _ step: PlannedWorkoutStep) -> some View {
        LabeledContent(name, value: [step.displayName, step.trainLabel, step.trainAlert].compactMap { $0 }.joined(separator: " · "))
    }

    @ViewBuilder private var permissions: some View {
        Section {
            if let grant = state.training.grant {
                let name = state.training.programs.first { $0.id == grant.programID }?.name ?? "this programme"
                Text("\(grant.agentID) can edit and move sessions in \(name) through \(grant.throughDay).")
                Button("Revoke Access", role: .destructive) { perform { try await state.changeDelegation(nil) } }
            } else if !state.training.programs.isEmpty && !state.training.receipts.isEmpty {
                let agents = Set(state.training.receipts.filter { $0.status == "accepted" }.map(\.agentID))
                ForEach(agents.sorted(), id: \.self) { agent in
                    NavigationLink("Delegate to \(agent)") {
                        TrainingGrantView(state: state, agent: agent)
                    }
                }
            }
        } header: {
            Text("Agent Access")
        } footer: {
            Text("By default, each batch needs approval here. Pinned workouts always stay protected.")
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

private struct TrainingGrantView: View {
    let state: BallastAppState
    let agent: String
    @State private var programID: UUID?
    @State private var end = Date()
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Picker("Programme", selection: $programID) {
                Text("Choose").tag(UUID?.none)
                ForEach(state.training.programs) { program in
                    Text(program.name).tag(Optional(program.id))
                }
            }
            DatePicker("Through", selection: $end, in: Calendar.current.startOfDay(for: .now)..., displayedComponents: .date)
            Text("Allow \(agent) to add, edit and move future sessions in this programme. Skips and cancellations still need review.")
            Button("Allow Programme Edits") {
                guard let programID else { return }
                let grant = TrainingGrant(agentID: agent, programID: programID,
                    throughDay: BulkheadHealthCodec.dayString(from: end), actions: ["put", "move"])
                Task {
                    do {
                        try await state.changeDelegation(grant)
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }
            }
            .disabled(programID == nil)
            if let error { Text(error).foregroundStyle(.red) }
        }
        .navigationTitle("Agent Access")
    }
}
