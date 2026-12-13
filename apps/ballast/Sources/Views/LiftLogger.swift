// LiftLogger — Confirm the active target, resume rest and correct individual efforts.
// INVARIANT: The displayed revision travels with each tap. A draft never commits on dismissal.
// WHY: Make an ordinary set one explicit action and keep exceptions behind a second control.

import SwiftUI
import BulkheadHealth
import BulkheadUI

struct LiftLogger: View {
    let state: BallastAppState
    let sessionID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var finishing = false
    @State private var editing: SetDraft?
    @State private var change: LiftChange?
    @State private var endedRest: Date?
    private struct SwapPrompt: Identifiable {
        let id = UUID()
        let revision: Int
    }

    @State private var swapPrompt: SwapPrompt?
    @State private var busy = false
    @State private var finishingLift = false
    @State private var failure: String?
    @State private var workoutEffort: Int?
    private var library: StrengthLibrary { state.training.strengthLibrary }
    private var log: LiftRecord? { state.training.entries.first { $0.id == sessionID }?.lift }

    var body: some View {
        let revision = state.training.revision
        let entry = state.training.entries.first { $0.id == sessionID }
        let log = entry?.lift
        let remaining = log?.remaining ?? []
        let next = remaining.first
        let count = log?.rows.count { $0.performance != nil } ?? 0
        let recorder = LiftHealthRecorder.shared
        return NavigationStack {
            ScrollViewReader { reader in
                ScrollView {
                    if let log {
                        LazyVStack(spacing: LiftTable.spacing) {
                            if log.recordsHealth == true, log.active {
                                healthRecordingBanner(for: log, recorder: recorder)
                            }
                            if let next {
                                Button {
                                    withAnimation(.snappy) { reader.scrollTo(LiftAnchor.slot(next.id), anchor: .center) }
                                } label: {
                                    context(next, log)
                                }.buttonStyle(.plain)
                            }
                            ForEach(LiftBlock.make(log, remaining: remaining)) { block in
                                LiftTable(block: block, log: log, next: next, calendar: state.training, sessionID: sessionID,
                                          edit: { line in
                                    editing = SetDraft(revision: revision, exercise: line.exercise, library: library,
                                                       row: line.row, kind: line.setKind, position: line.target?.id)
                                }, confirm: { target in
                                    let draft = SetDraft(revision: revision, exercise: target.exercise, library: library,
                                                         kind: log.pendingSetKind(for: target))
                                    commit(.recordSet(target.id, draft.result), revision)
                                }, commit: { commit($0, revision) }, swap: { swapPrompt = SwapPrompt(revision: revision) },
                                change: { change = .init(kind: $0, log: log, calendar: state.training) })
                            }
                            if log.owner == .phone, log.active, log.executionOrder.isEmpty {
                                ContentUnavailableView("Ready to lift", systemImage: "dumbbell",
                                                       description: Text("Choose your first exercise."))
                                addExercise(log).buttonStyle(.glassProminent)
                            }
                            if let effort = log.workoutEffort {
                                LabeledContent("Workout effort", value: "\(effort) / 10")
                            }
                            if log.owner == .watch {
                                Label(log.finishedAt == nil ? "Recording on Apple Watch" : "Recorded on Apple Watch",
                                      systemImage: "applewatch")
                            } else if log.finishedAt == nil && next == nil {
                                if count > 0 {
                                    LabeledContent("Workout effort") {
                                        Picker("Workout effort", selection: $workoutEffort) {
                                            Text("Unrated").tag(Int?.none)
                                            ForEach(1...10, id: \.self) { Text("\($0)").tag(Optional($0)) }
                                        }.labelsHidden()
                                    }
                                } else if !log.rows.isEmpty {
                                    Text("All sets skipped. Restore a set or close without logging a workout.")
                                    Button("Close Empty Lift") { commit(.discardEmpty, revision, close: true) }
                                }
                            }
                        }.padding(.horizontal, 16).padding(.bottom, 24)
                    }
                }
                .background(Color(uiColor: .systemGroupedBackground))
            }
            .safeAreaInset(edge: .bottom, spacing: 6) {
                if let log, log.active, !log.executionOrder.isEmpty {
                    HStack(spacing: 10) {
                        if let deadline = log.restUntil, deadline != endedRest, deadline > .now {
                            HStack {
                                Image(systemName: "timer").accessibilityHidden(true)
                                Text(timerInterval: min(Date.now, deadline)...deadline, countsDown: true)
                                    .monospacedDigit().bold().accessibilityLabel("Rest remaining")
                                Spacer(minLength: 4)
                                if log.owner == .phone {
                                    Button("End Rest") { commit(.endRest, revision) }
                                        .font(.subheadline).frame(minHeight: 44)
                                }
                            }
                            .padding(.horizontal, 14).glassEffect()
                            .task(id: deadline) {
                                try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
                                if !Task.isCancelled { endedRest = deadline }
                            }
                            if log.owner == .phone {
                                addExercise(log).labelStyle(.iconOnly).buttonStyle(.glass)
                            }
                        } else if log.owner == .phone {
                            addExercise(log).buttonStyle(.glass)
                        }
                    }
                    .frame(minHeight: 48)
                    .padding(.horizontal, 16)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Minimize", systemImage: "chevron.down") { dismiss() }
                        .accessibilityLabel("Minimize Lift")
                }
                if let log {
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 1) {
                            Text(entry?.slot.title ?? "Lift")
                                .font(.headline).lineLimit(1)
                            HStack(spacing: 5) {
                                if log.finishedAt == nil, log.owner == .phone {
                                    Text(log.startedAt, style: .timer)
                                    Text("·").accessibilityHidden(true)
                                }
                                Text("\(count) logged")
                            }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    if log.owner == .phone {
                        ToolbarItemGroup(placement: .topBarTrailing) {
                            Button("Undo", systemImage: "arrow.uturn.backward") { commit(.undo, revision) }
                                .disabled(!log.canUndo)
                                .opacity(log.canUndo ? 1 : 0.35)
                            if log.finishedAt == nil {
                                if next == nil && count > 0 {
                                    Button("Finish") { commit(.finish(effort: workoutEffort), revision, close: true) }
                                        .disabled(finishingLift)
                                        .accessibilityLabel("Finish Lift")
                                } else {
                                    Menu("Lift Options", systemImage: "ellipsis") {
                                        if count == 0 {
                                            Button("Close Empty Lift", systemImage: "xmark.circle", role: .destructive) {
                                                commit(.discardEmpty, revision, close: true)
                                            }
                                        } else {
                                            Button("Finish Early", systemImage: "flag.checkered") { finishing = true }
                                        }
                                    }
                                    .disabled(finishingLift)
                                }
                            }
                        }
                    }
                }
            }
            .confirmationDialog("Skip remaining sets and finish?", isPresented: $finishing, titleVisibility: .visible) {
                Button("Skip Remaining Sets and Finish") {
                    commit(.finishEarly(effort: workoutEffort), revision, close: true)
                }
            }
            .sheet(item: $editing) { draft in
                SetEditor(draft: draft, library: library,
                          suggestion: state.training.suggestion(for: draft.exercise, excluding: sessionID)) { action in
                    let latestRev = state.training.revision
                    let targetIntact: Bool = {
                        guard let currentLog = state.training.entries.first(where: { $0.id == sessionID })?.lift else { return false }
                        if let correcting = draft.correcting {
                            return currentLog.rows.contains(where: { $0.id == correcting && $0.performance != nil })
                        }
                        if let position = draft.position {
                            return currentLog.remaining.contains(where: { $0.id == position })
                        }
                        return currentLog.active
                    }()
                    let revToUse = targetIntact ? latestRev : draft.revision
                    try await state.performLift(.init(sessionID: sessionID, revision: revToUse, action: action))
                }
            }
            .sheet(item: $change) { draft in
                LiftChangeSheet(change: draft) { action in commit(action, draft.calendar.revision) }
            }
            .sheet(item: $swapPrompt) { prompt in
                ExercisePicker(library: .constant(library), calendar: state.training, canCreate: false) {
                    commit(.swap($0), prompt.revision)
                }
            }
            .alert("Couldn’t Update Lift", isPresented: Binding(get: { failure != nil }, set: { _ in failure = nil })) {
                Button("OK", role: .cancel) {}
            } message: { Text(failure ?? "") }
        }
        .interactiveDismissDisabled(finishingLift)
    }

    @ViewBuilder
    private func healthRecordingBanner(for log: LiftRecord, recorder: LiftHealthRecorder) -> some View {
        if recorder.isWatchConnected(execution: log.id) {
            HStack(spacing: 8) {
                Image(systemName: "applewatch")
                    .foregroundStyle(BulkheadPalette.gaugeEmerald)
                Text("Apple Watch")
                    .font(.footnote.weight(.semibold))
                if let bpm = recorder.liveHeartRateBPM {
                    Text("·").foregroundStyle(.tertiary)
                    Label("\(Int(bpm.rounded())) bpm", systemImage: "heart.fill")
                        .font(.footnote.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.red)
                }
                if let kcal = recorder.liveActiveKcal, kcal >= 1 {
                    Text("·").foregroundStyle(.tertiary)
                    Text("\(Int(kcal.rounded())) kcal")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.06), in: Capsule())
        } else if recorder.isWatchEndedLocally(execution: log.id) {
            Label("Saved on Apple Watch · Finish sets here", systemImage: "applewatch")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else if recorder.isWatchConnecting(execution: log.id) {
            Label("Connecting to Apple Watch…", systemImage: "applewatch")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else if recorder.execution == log.id {
            Label("Recording in Apple Health", systemImage: "heart.fill")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else {
            Label("Health recording interrupted. Your sets are still saved.", systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.orange)
        }
    }

    private func addExercise(_ log: LiftRecord) -> some View {
        Button {
            change = .init(kind: .add, log: log, calendar: state.training)
        } label: {
            Label("Add Exercise", systemImage: "plus").frame(minWidth: 36, minHeight: 36)
        }
        .accessibilityLabel("Add Exercise")
        .disabled(log.liveExercises.count >= 64)
    }

    private func context(_ next: LiftTarget, _ log: LiftRecord) -> some View {
        let e = next.exercise
        let display = log.display(for: next)
        let group = e.group.flatMap { $0.isEmpty ? nil : $0 }
        let cues = [
            e.seconds == nil && e.minReps != e.maxReps ? "\(e.minReps)–\(e.maxReps) reps" : nil,
            e.rir.map { "\($0.formatted()) RIR" }, e.rpe.map { "RPE \($0.formatted())" },
            library.station(e.stationID).map { "\($0.gym) · \($0.name)" }
        ].compactMap { $0 }
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                if group != nil { Label("Superset", systemImage: "link").font(.subheadline.weight(.semibold)) }
                Text(display.label).font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                if let rest = log.restSeconds(after: next), rest > 0 {
                    Label("\(rest)s", systemImage: "timer").font(.subheadline).foregroundStyle(.tint)
                }
            }
            if !cues.isEmpty {
                Text(cues.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary)
            }
            if display.kind != .warmup, let advice = state.training.suggestion(for: e, excluding: sessionID), advice.kind != .hold {
                Text(advice.reason).font(.footnote).foregroundStyle(.secondary)
            }
        }.padding(.horizontal, 5).frame(minHeight: 44).contentShape(Rectangle())
    }

    private func commit(_ action: LiftAction, _ revision: Int, close: Bool = false) {
        guard !busy else { return }
        busy = true
        if close { finishingLift = true }
        let original = log
        let operation = LiftOperation(sessionID: sessionID, revision: revision, action: action)
        Task {
            defer {
                busy = false
                if close { finishingLift = false }
            }
            do {
                try await state.performLift(operation)
                if close, let original {
                    let isDiscard = action == .discardEmpty
                    let endDate = log?.finishedAt
                    var companionAction: LiftHealthRecorder.CompanionEndAction = isDiscard ? .discard : .finish
                    if original.recordsHealth == true {
                        if isDiscard {
                            LiftHealthRecorder.shared.discard(original.id)
                            companionAction = .discard
                        } else if let endDate {
                            let preFinishSource = LiftHealthRecorder.shared.source
                            do {
                                companionAction = try await LiftHealthRecorder.shared.finish(original.id, at: endDate)
                            } catch {
                                state.trainingError = "Sets saved. Check Apple Health before linking a workout."
                                companionAction = (preFinishSource == .phone) ? .discard : (preFinishSource == .watchEndedLocally ? .none : .finish)
                            }
                        }
                    }
                    switch companionAction {
                    case .finish:
                        state.notifyCompanionLiftEnded(execution: original.id, finishedAt: endDate, discarded: false)
                    case .discard:
                        state.notifyCompanionLiftEnded(execution: original.id, finishedAt: nil, discarded: true)
                    case .none:
                        break
                    }
                }
                if close { dismiss() }
            } catch { failure = error.localizedDescription }
        }
    }
}

extension SetPerformance {
    func label(_ exercise: StrengthExercise, _ library: StrengthLibrary) -> String {
        var parts = segments.map { segment in
            var text = segment.side.map { $0 == .left ? "L " : "R " } ?? ""
            if let amount = segment.load { text += exercise.weight(amount, library) + " × " }
            text += "\(segment.count)" + (exercise.seconds == nil ? " reps" : " sec")
            if segment.partials > 0 { text += " + \(segment.partials) partial" }
            if segment.misses > 0 { text += " · \(segment.misses) missed" }
            return text
        }
        switch effort {
        case .rir(let n): parts.append("\(n.formatted()) RIR")
        case .rpe(let n): parts.append("RPE \(n.formatted())")
        case nil: break
        }
        return parts.joined(separator: " · ")
    }
}

private struct SetDraft: Identifiable {
    let id = UUID()
    let revision: Int
    let exercise: StrengthExercise
    var position: LiftSetID?
    let correcting: UUID?
    let isExtraWarmup: Bool
    var result: SetPerformance

    init(revision: Int, exercise: StrengthExercise, library: StrengthLibrary, row: LiftRow? = nil, kind: LiftSetKind = .normal, position: LiftSetID? = nil) {
        self.position = position
        self.revision = revision
        self.exercise = exercise
        self.correcting = row?.id
        self.isExtraWarmup = row != nil && row?.slotID == nil && row?.isWarmup == true
        let sides: [SetSegment.Side?] = library.variant(exercise.variantID)?.measure == .eachSide ? [.left, .right] : [nil]
        let parts = sides.map { SetSegment(load: exercise.load, count: exercise.seconds ?? exercise.minReps, side: $0) }
        result = row?.performance ?? SetPerformance(segments: parts, kind: kind)
    }
}

private struct SetEditor: View {
    private enum Field: Hashable { case load(Int), count(Int) }
    @State var draft: SetDraft
    @State private var loadTexts: [String]
    @State private var countTexts: [String]
    let library: StrengthLibrary
    let suggestion: LiftSuggestion?
    let save: (LiftAction) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedField: Field?
    @State private var failure: String?
    @State private var busy = false

    init(draft: SetDraft, library: StrengthLibrary, suggestion: LiftSuggestion?, save: @escaping (LiftAction) async throws -> Void) {
        _draft = State(initialValue: draft)
        _loadTexts = State(initialValue: draft.result.segments.map { $0.load?.formatted() ?? "" })
        _countTexts = State(initialValue: draft.result.segments.map { "\($0.count)" })
        self.library = library
        self.suggestion = suggestion
        self.save = save
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(draft.exercise.name) {
                    if !draft.isExtraWarmup {
                        Picker("Set Type", selection: Binding(
                            get: { draft.result.setKind },
                            set: { draft.result.setKind = $0 }
                        )) {
                            ForEach(LiftSetKind.allCases, id: \.self) { kind in
                                Text(kind.displayName).tag(kind)
                            }
                        }
                    }
                    if draft.correcting == nil, let suggestion, suggestion.kind != .hold, !draft.result.warmup {
                        let load = suggestion.load.map { draft.exercise.weight($0, library) + " × " } ?? ""
                        let suffix = draft.exercise.seconds == nil ? "reps" : "sec"
                        Button("Use suggestion · \(load)\(suggestion.count) \(suffix)") {
                            for i in draft.result.segments.indices {
                                draft.result.segments[i].count = suggestion.count
                                draft.result.segments[i].load = suggestion.load
                                if loadTexts.indices.contains(i) { loadTexts[i] = suggestion.load?.formatted() ?? "" }
                                if countTexts.indices.contains(i) { countTexts[i] = "\(suggestion.count)" }
                            }
                        }
                    }
                    Picker("Actual effort", selection: $draft.result.effort) {
                        Text("Unrated").tag(SetEffort?.none)
                        ForEach(0...10, id: \.self) { n in Text("\(n) RIR").tag(Optional(SetEffort.rir(Double(n)))) }
                        ForEach(2...20, id: \.self) { n in
                            let rating = Double(n) / 2
                            Text("RPE \(rating.formatted())").tag(Optional(SetEffort.rpe(rating)))
                        }
                    }
                }
                ForEach(draft.result.segments.indices, id: \.self) { i in
                    segment(index: i)
                }
                if draft.result.segments.count < 20, let last = draft.result.segments.last {
                    Button("Add Drop Segment", systemImage: "plus") {
                        draft.result.segments.append(last)
                        loadTexts.append(last.load?.formatted() ?? "")
                        countTexts.append("\(last.count)")
                    }
                }
                if let failure { Text(failure).foregroundStyle(.red) }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(draft.correcting == nil ? "Adjust Set" : "Correct Set")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { focusedField = nil }
                }
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(draft.correcting == nil ? "Log Set" : "Save") {
                        focusedField = nil
                        guard applyTextInputs() else { return }
                        busy = true
                        Task {
                            defer { busy = false }
                            do {
                                let action = draft.correcting.map { LiftAction.correct($0, draft.result) }
                                    ?? draft.position.map { .recordSet($0, draft.result) } ?? .record(draft.result)
                                try await save(action)
                                dismiss()
                            } catch { failure = error.localizedDescription }
                        }
                    }
                }
            }
        }
        .disabled(busy)
        .interactiveDismissDisabled(busy)
    }

    private func applyTextInputs() -> Bool {
        let isLoaded = library.variant(draft.exercise.variantID)?.kind != .bodyweight
        for i in draft.result.segments.indices {
            if isLoaded, loadTexts.indices.contains(i) {
                let raw = loadTexts[i].trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
                if raw.isEmpty {
                    draft.result.segments[i].load = nil
                } else if let parsed = Double(raw) {
                    draft.result.segments[i].load = parsed
                } else {
                    failure = "Enter a valid number for load."
                    return false
                }
            }
            if countTexts.indices.contains(i) {
                let raw = countTexts[i].trimmingCharacters(in: .whitespacesAndNewlines)
                guard let parsed = Int(raw) else {
                    failure = "Enter a whole number for \(draft.exercise.seconds == nil ? "reps" : "seconds")."
                    return false
                }
                draft.result.segments[i].count = parsed
            }
        }
        failure = nil
        return true
    }

    private func segment(index i: Int) -> some View {
        let exercise = draft.exercise
        let value = $draft.result.segments[i]
        return Section("Segment \(i + 1)") {
            if value.wrappedValue.side != nil {
                Picker("Side", selection: value.side) {
                    Text("Left").tag(Optional(SetSegment.Side.left))
                    Text("Right").tag(Optional(SetSegment.Side.right))
                }
            }
            if library.variant(exercise.variantID)?.kind != .bodyweight {
                LabeledContent("Load · \(exercise.unit) \(exercise.basis(library))") {
                    TextField("Load", text: Binding(
                        get: { loadTexts.indices.contains(i) ? loadTexts[i] : "" },
                        set: { if loadTexts.indices.contains(i) { loadTexts[i] = $0 } }
                    ))
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .focused($focusedField, equals: .load(i))
                }
            }
            LabeledContent(exercise.seconds == nil ? "Reps" : "Seconds") {
                TextField("Completed", text: Binding(
                    get: { countTexts.indices.contains(i) ? countTexts[i] : "" },
                    set: { if countTexts.indices.contains(i) { countTexts[i] = $0 } }
                ))
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .focused($focusedField, equals: .count(i))
            }
            if exercise.seconds == nil {
                Stepper("Partial · \(value.wrappedValue.partials)", value: value.partials, in: 0...100)
                Stepper("Missed · \(value.wrappedValue.misses)", value: value.misses, in: 0...100)
            }
            if draft.result.segments.count > 1 {
                Button("Remove Segment", role: .destructive) {
                    draft.result.segments.remove(at: i)
                    if loadTexts.indices.contains(i) { loadTexts.remove(at: i) }
                    if countTexts.indices.contains(i) { countTexts.remove(at: i) }
                }
            }
        }
    }
}
