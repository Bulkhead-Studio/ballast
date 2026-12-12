// TrainProposalReview — Local edits remain in this screen until a single explicit decision.
// INVARIANT: A request is bound to its original digest and revision, even when the inbox refreshes.
// WHY: Users can tune one exercise and still see the full effect of an agent's proposal.

import SwiftUI
import BulkheadHealth
import BulkheadUI

struct TrainProposalReview: View {
    let state: BallastAppState
    let request: TrainingRequest
    @Environment(\.dismiss) private var dismiss
    @State private var draft: TrainingProposal?
    @State private var editing: TrainTarget?
    @State private var busy = false
    @State private var error: String?
    @State private var invalid: String?

    private var current: Bool {
        state.ownsCalendar && state.config.scopes.ballastMCP &&
            state.training.revision == request.batch.baseRevision &&
            state.trainingRequests.contains { $0.id == request.id && $0.digest == request.digest }
    }

    var body: some View {
        List {
            if let draft, current {
                let before = Dictionary(uniqueKeysWithValues: state.training.entries.map { ($0.id, $0.slot) })
                Section {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(draft.edits.isEmpty ? "Proposed changes" : "Your revision").font(.title.bold())
                        Text("\(request.agentID) · via Ballast MCP").foregroundStyle(.secondary).font(.subheadline)
                    }
                    .listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 2, leading: 5, bottom: 4, trailing: 5))
                }
                if let definitions = request.batch.customExercises {
                    Section("Add to your exercise library") {
                        ForEach(definitions) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.name).font(.headline)
                                Text([item.family, item.kind.rawValue.capitalized,
                                      item.measure == .eachSide ? "Each side" : item.measure.rawValue.capitalized]
                                    .joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary)
                                if !item.aliases.isEmpty {
                                    Text("Aliases · " + item.aliases.joined(separator: ", ")).font(.footnote)
                                }
                            }
                        }
                    }
                }
                ForEach(Array(draft.actions.enumerated()), id: \.offset) { _, action in
                    if let program = action.program, action.kind == .program {
                        Section {
                            if let prior = state.training.programs.first(where: { $0.id == program.id }) {
                                programme(prior, label: "Previous programme")
                            }
                            programme(program, label: "Programme")
                        }
                    } else if let id = action.slot?.id ?? action.id {
                        if let proposed = draft.proposed[id] {
                            Section {
                                TrainChangeCard(prior: before[id], slot: draft.edits[id] ?? proposed,
                                                library: draft.library) { index in
                                    editing = TrainTarget(slot: draft.edits[id] ?? proposed, index: index,
                                                          revision: request.batch.baseRevision)
                                }
                                if draft.edits[id] != nil {
                                    Button("Restore Agent Target", systemImage: "arrow.uturn.backward") {
                                        revise(proposed)
                                    }
                                }
                            }
                        } else if let slot = before[id] {
                            Section {
                                Label(action.kind == .skip ? "Skip · \(slot.title)" : "Cancel · \(slot.title)",
                                      systemImage: action.kind == .skip ? "forward.end" : "calendar.badge.minus")
                                Text(slot.trainWhen).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                let days = draft.proposed.values.map(\.day)
                if let first = days.min(), let last = days.max() {
                    let range = TrainWeek(day: first, program: nil).days[0]...TrainWeek(day: last, program: nil).days[6]
                    let pins = state.training.entries.filter {
                        $0.pinned && $0.status == .planned && $0.slot.activity == "running" && range.contains($0.slot.day)
                    }
                    if !pins.isEmpty {
                        Section("Stays fixed") {
                            ForEach(pins) { pin in
                                Label("\(pin.slot.day.trainDateLabel) · \(pin.slot.title) · \(pin.slot.trainSummary)", systemImage: "pin.fill")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            } else if let invalid {
                Text(invalid).foregroundStyle(.secondary)
            } else if !current {
                Text("The calendar or access changed. Request a fresh proposal.").foregroundStyle(.secondary)
            }
        }
        .listSectionSpacing(16)
        .navigationTitle("Review").navigationBarTitleDisplayMode(.inline)
        .task {
            guard current, draft == nil else { return }
            do { draft = try TrainingProposal(request, in: state.training) }
            catch { invalid = error.localizedDescription }
        }
        .sheet(item: $editing) { target in
            TrainTargetEditor(target: target, calendar: state.training, reviewing: true, library: draft?.library) { slot in
                guard current, var value = draft else { throw TrainingError(code: "conflict", field: "id", message: "Refresh Train.") }
                try value.replaceTarget(slot, in: state.training)
                draft = value
            }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 4) {
                if let draft, current {
                    if !draft.edits.isEmpty {
                        Text("Your version replaces this proposal. Edited sessions will be pinned.")
                            .font(.footnote).multilineTextAlignment(.center).foregroundStyle(.secondary)
                    }
                    Button { decide(draft) } label: {
                        Text(draft.edits.isEmpty ? "Approve Changes" : "Apply My Version")
                            .frame(maxWidth: .infinity, minHeight: 32).font(.headline)
                    }.buttonStyle(.glassProminent).controlSize(.large)
                }
                Button("Decline Proposal", role: .destructive) { decide(nil) }
                    .frame(minHeight: 44).disabled(!state.ownsCalendar)
            }.padding(.horizontal, 20).padding(.top, 8).background(.bar)
        }
        .disabled(busy).interactiveDismissDisabled(busy)
        .alert("Couldn’t Apply Change", isPresented: Binding(get: { error != nil }, set: { _ in error = nil })) {
            Button("OK", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    private func programme(_ program: TrainingProgram, label: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            LabeledContent(label, value: program.name)
            Text("\(program.startDay) · \(program.weeks) weeks · \(program.timeZone)").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func revise(_ proposed: TrainingSlot) {
        do { try draft?.replaceTarget(proposed, in: state.training) }
        catch { self.error = error.localizedDescription }
    }

    private func decide(_ proposal: TrainingProposal?) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await state.reviewTraining(request, accepting: proposal)
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}

private extension TrainingSlot {
    var trainWhen: String {
        [day.trainWeekdayLabel, time, timeZone == TimeZone.current.identifier ? nil : timeZone]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

private struct TrainChangeCard: View {
    let prior: TrainingSlot?
    let slot: TrainingSlot
    let library: StrengthLibrary
    let edit: (Int?) -> Void

    private var changed: [Int] {
        slot.exercises.indices.filter { i in
            guard let prior, prior.exercises.indices.contains(i) else { return true }
            return prior.exercises[i] != slot.exercises[i]
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: trainingIcon(for: slot.activity))
                    .foregroundStyle(slot.isStrength ? BulkheadPalette.marineBrass : BulkheadPalette.gaugeEmerald)
                Text(slot.trainWhen).foregroundStyle(.secondary).font(.subheadline)
            }
            if let prior, prior.title != slot.title || prior.day != slot.day || prior.time != slot.time || prior.timeZone != slot.timeZone {
                Text("Previously · \(prior.title) · \(prior.trainWhen)").font(.footnote).foregroundStyle(.secondary)
            }
            if slot.isStrength {
                Text(slot.title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                ForEach(changed, id: \.self) { i in
                    let old = prior?.exercises.indices.contains(i) == true ? prior?.exercises[i] : nil
                    exerciseChange(i, from: old)
                }
                if let prior, prior.exercises.count > slot.exercises.count {
                    ForEach(slot.exercises.count..<prior.exercises.count, id: \.self) { i in
                        Text("Removed · \(prior.exercises[i].name)").foregroundStyle(.secondary)
                    }
                }
            } else {
                Text(slot.title).font(.headline)
                Button { edit(nil) } label: {
                    HStack {
                        if let prior, prior.trainSummary != slot.trainSummary {
                            Text(prior.trainSummary).foregroundStyle(.secondary)
                            Image(systemName: "arrow.right").font(.subheadline).foregroundStyle(.secondary)
                        }
                        Text(slot.trainSummary).foregroundStyle(BulkheadPalette.gaugeEmerald)
                        Spacer()
                        Image(systemName: "pencil").font(.body).foregroundStyle(.tint)
                    }.font(.title3.bold()).frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain)

            }
            if let notes = slot.notes, !notes.isEmpty { Text(notes).font(.subheadline).foregroundStyle(.secondary) }
            DisclosureGroup("Session details") {
                if let prior { details(prior, before: true) }
                details(slot, before: false)
            }.font(.subheadline)
        }.padding(.vertical, 4)
    }

    private func exerciseChange(_ i: Int, from old: StrengthExercise?) -> some View {
        let target = slot.exercises[i]
        return Button { edit(i) } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(target.name).font(.headline)
                    Spacer()
                    Image(systemName: "pencil").foregroundStyle(.tint)
                }
                if let old, old.compactTarget(library) != target.compactTarget(library) {
                    if old.name != target.name { Text("Replaces \(old.name)").foregroundStyle(.secondary) }
                    Text(old.compactTarget(library)).font(.subheadline).foregroundStyle(.secondary)
                }
                Text(target.compactTarget(library)).font(.body.weight(.semibold)).foregroundStyle(.tint)
                if let old, old.compactTarget(library) == target.compactTarget(library) {
                    Text("Prescription changed · See details").font(.footnote).foregroundStyle(.secondary)
                }
                if let note = target.inventoryNote(library) {
                    Text(note).font(.footnote).foregroundStyle(.secondary)
                }
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func details(_ value: TrainingSlot, before: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("\(before ? "Before" : "After") · \(value.title)").fontWeight(.semibold)
            Text(value.trainWhen)
            if !value.isStrength {
                Text([value.activity.capitalized, value.indoor ? "Indoor" : "Outdoor", value.trainSummary].joined(separator: " · "))
            }
            if let step = value.goal, step.displayName != nil || step.alertKind != nil { stepText(step, "Goal") }
            ForEach(value.exercises.indices, id: \.self) { i in
                let item = value.exercises[i]
                Button { edit(i) } label: {
                    Text("\(item.name) · \(item.summary(library))").multilineTextAlignment(.leading)
                }.buttonStyle(.plain).disabled(before)
                if let policy = item.policy {
                    Text("Max step \(policy.maxJumpPercent)% · \(policy.allowMoreReps ? "Rep progression" : "Fixed reps")")
                }
            }
            if let notes = value.notes { Text(notes) }
            if let step = value.warmup { stepText(step, "Warm-up") }
            ForEach(Array(value.blocks.enumerated()), id: \.offset) { _, block in
                stepText(block.work, "\(block.iterations) × work")
                if let recovery = block.recovery { stepText(recovery, "Recovery") }
            }
            if let step = value.cooldown { stepText(step, "Cooldown") }
        }.font(.footnote)
    }

    private func stepText(_ step: PlannedWorkoutStep, _ label: String) -> some View {
        Text([label, step.displayName, step.trainLabel, step.trainAlert].compactMap { $0 }.joined(separator: " · "))
    }
}
