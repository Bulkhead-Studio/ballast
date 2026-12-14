// BallastWatch — Offline lifts and live runs initiated on the wrist.
// INVARIANT: Opening a reservation does not start a workout or record a set.
// WHY: The runner can leave the phone behind and reconcile the original log later.

import SwiftUI
import HealthKit
import BulkheadHealth
import WatchKit

@MainActor
final class WatchLifecycle: NSObject, WKApplicationDelegate {
    let state = WatchState()
    func handleActiveWorkoutRecovery() { Task { await state.activate() } }
    func handle(_ workoutConfiguration: HKWorkoutConfiguration) {
        Task { await state.handlePhoneLaunchedWorkout(workoutConfiguration) }
    }
}

@main
struct BallastWatch: App {
    @WKApplicationDelegateAdaptor(WatchLifecycle.self) private var lifecycle
    private var state: WatchState { lifecycle.state }
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            NavigationStack {
                if state.run.active {
                    RunSessionView(recorder: state.run)
                } else if state.companion.active {
                    WatchCompanionLiftView(companion: state.companion)
                } else {
                    WatchLiftView(state: state).id(state.journal.offer?.execution)
                }
            }
            .tint(.mint)
            .task { await state.activate() }
            .onChange(of: phase) { _, new in
                if new == .active { Task { await state.activate() } }
            }
            .alert("Ballast", isPresented: Binding(get: { state.problem != nil || state.run.message != nil || state.companion.message != nil },
                                                     set: { _ in state.problem = nil; state.run.message = nil; state.companion.message = nil })) {
                Button("OK", role: .cancel) {}
            } message: { Text(state.problem ?? state.run.message ?? state.companion.message ?? "") }
        }
    }
}

private struct WatchLiftView: View {
    let state: WatchState
    @State private var effort: Int = 0
    @State private var returning = false
    @State private var showMenu = false
    @State private var restEndedAt: Date?
    private var book: WatchJournal { state.journal }

    var body: some View {
        Group {
            if state.ready, !book.complete, book.started, let log = book.log, let offer = book.offer {
                activeOfflineLiftView(log: log, offer: offer)
            } else {
                ScrollView {
                    if state.ready && state.running && (!book.started || book.complete) {
                        RunStartView(state: state)
                    }
                    if !state.ready {
                        if state.busy { ProgressView() }
                        else { Button("Retry") { Task { await state.activate() } } }
                    } else if book.complete {
                        Label(book.discarded ? "Returning lift" : "Lift saved", systemImage: "checkmark.circle")
                        Text("Waiting for iPhone").font(.footnote)
                        retry
                    } else if !state.strength && !book.started {
                        if !state.running {
                            Text("Choose training features in Ballast on iPhone.").font(.footnote)
                            retry
                        }
                    } else if let log = book.log, let offer = book.offer {
                        Text(offer.title).font(.headline)
                        Text(log.plan.count == 1 ? "1 exercise" : "\(log.plan.count) exercises").foregroundStyle(.secondary)
                        Button("Start with Health") { Task { await state.start(health: true) } }.buttonStyle(.borderedProminent)
                        Button("Sets Only") { Task { await state.start(health: false) } }
                        if !log.rows.contains(where: { $0.performance != nil }) {
                            Button("Return to iPhone") { returning = true }
                                .confirmationDialog("Close this empty lift?", isPresented: $returning) {
                                    Button("Return to iPhone") { state.commit(.discardEmpty) }
                                }
                        }
                        if book.pending != nil { Text("Saved on Watch").font(.caption2).foregroundStyle(.secondary) }
                    } else {
                        if state.running {
                            Divider().padding(.vertical, 6)
                            VStack(spacing: 4) {
                                Label("Strength", systemImage: "dumbbell.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Text("Start a lift on iPhone to mirror live sets here.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                                retry
                            }
                        } else {
                            Image(systemName: "dumbbell.fill").font(.title).foregroundStyle(.mint)
                            Text("Ready for a lift").font(.headline)
                            Text("Prepare a strength session in Train on your iPhone.").font(.footnote).foregroundStyle(.secondary)
                            retry
                        }
                    }
                }
            }
        }
        .disabled(state.busy)
    }

    @ViewBuilder
    private func activeOfflineLiftView(log: LiftRecord, offer: WatchOffer) -> some View {
        if let deadline = log.restUntil, deadline != restEndedAt, deadline > .now {
            let lastRowAt = log.rows.last(where: { $0.performance != nil })?.at
            let span = lastRowAt.map { deadline.timeIntervalSince($0) } ?? deadline.timeIntervalSinceNow
            let nextDraft = log.next.map { WatchDraft($0, library: offer.library) }
            RestCountdownDial(
                deadline: deadline,
                totalDuration: max(15, span),
                bpm: nil,
                nextPreview: nextDraft.map { "\($0.shortSetLabel) · \($0.compactDetail)" },
                onSkip: { state.commit(.endRest) },
                onAdjust: { delta in state.commit(.adjustRest(seconds: delta)) }
            )
            .navigationBarBackButtonHidden(true)
            .toolbar(.hidden, for: .navigationBar)
            .task(id: deadline) {
                let delay = max(0, deadline.timeIntervalSinceNow)
                try? await Task.sleep(for: .seconds(delay))
                if !Task.isCancelled {
                    restEndedAt = deadline
                    WKInterfaceDevice.current().play(.notification)
                }
            }
        } else if let target = log.next {
            let draft = WatchDraft(target, library: offer.library)
            let display = log.display(for: target)
            let setIndex = display.kind == .warmup ? display.warmupNumber : display.workingNumber
            let setTotal = display.kind == .warmup ? display.warmupTotal : display.workingTotal
            let targetKey = "\(offer.execution.uuidString)|\(target.id.storageKey)|\(target.exercise.name)|\(target.exercise.unit)|\(draft.loaded)|\(target.exercise.seconds != nil)|\(target.exercise.load ?? -1)|\(target.exercise.seconds ?? target.exercise.minReps)"
            WatchActiveLiftEditor(
                targetKey: targetKey,
                startedAt: log.startedAt,
                bpm: nil,
                exerciseName: target.exercise.name,
                setLabel: display.label,
                setKind: display.kind,
                exerciseSetIndex: setIndex,
                exerciseSetTotal: setTotal,
                initialLoad: target.exercise.load,
                unit: target.exercise.unit,
                initialCount: max(1, target.exercise.seconds ?? target.exercise.minReps),
                isTimed: target.exercise.seconds != nil,
                isLoaded: draft.loaded,
                isBarbell: draft.isBarbell,
                disabled: state.busy,
                onLog: { editedLoad, editedCount, _ in
                    var updated = draft
                    for i in updated.performance.segments.indices {
                        updated.performance.segments[i].load = updated.loaded ? editedLoad : nil
                        updated.performance.segments[i].count = max(1, editedCount)
                    }
                    WKInterfaceDevice.current().play(.click)
                    state.commit(.recordSet(target.id, updated.performance))
                },
                onMore: { showMenu = true }
            )
            .navigationBarBackButtonHidden(true)
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showMenu) {
                NavigationStack {
                    List {
                        NavigationLink {
                            WatchAdjustment(draft: draft, state: state, onLogged: { showMenu = false })
                        } label: {
                            Label("Adjust Details", systemImage: "slider.horizontal.3")
                        }
                        Button {
                            showMenu = false
                            state.commit(.skipSet(target.id))
                        } label: {
                            Label("Skip Set", systemImage: "forward.end")
                        }
                        if log.canUndo {
                            Button {
                                showMenu = false
                                state.commit(.undo)
                            } label: {
                                Label("Undo Last", systemImage: "arrow.uturn.backward")
                            }
                        }
                        if !log.rows.contains(where: { $0.performance != nil }) {
                            Button(role: .destructive) {
                                returning = true
                            } label: {
                                Label("Return to iPhone", systemImage: "iphone")
                            }
                        }
                        Section {
                            Text(state.recordingHealth ? "Recording in Health" : "Sets only")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .confirmationDialog("Close this empty lift?", isPresented: $returning) {
                        Button("Return to iPhone") {
                            showMenu = false
                            state.commit(.discardEmpty)
                        }
                    }
                }
            }
        } else {
            ScrollView {
                VStack(spacing: 8) {
                    if log.rows.contains(where: { $0.performance != nil }) {
                        Stepper(effort == 0 ? "No rating" : "Effort \(effort)", value: $effort, in: 0...10)
                        Button("Finish Lift") { state.commit(.finish(effort: effort == 0 ? nil : effort)) }
                            .buttonStyle(.borderedProminent)
                    }
                    if log.canUndo { Button("Undo") { state.commit(.undo) } }
                    if !log.rows.contains(where: { $0.performance != nil }) {
                        Button("Return to iPhone") { returning = true }
                            .confirmationDialog("Close this empty lift?", isPresented: $returning) {
                                Button("Return to iPhone") { state.commit(.discardEmpty) }
                            }
                    }
                    if book.pending != nil { Text("Saved on Watch").font(.caption2).foregroundStyle(.secondary) }
                }
                .padding(.horizontal, 4)
            }
        }
    }

    private var retry: some View {
        Button("Sync") { Task { await state.activate() } }
    }
}

private struct WatchDraft: Identifiable {
    let target: LiftTarget
    let title: String
    let basis: String
    let loaded: Bool
    let isBarbell: Bool
    var performance: SetPerformance

    var id: String { target.id.storageKey }

    init(_ target: LiftTarget, library: StrengthLibrary) {
        self.target = target
        let e = target.exercise
        let variant = library.variant(e.variantID)
        loaded = variant?.kind != .bodyweight
        isBarbell = variant?.kind == .barbell
        let group = e.group.map { "\($0) · " } ?? ""
        title = group + (target.isWarmup ? "Warm-up \(target.round)" : "Set \(target.round) of \(e.sets)")
        basis = variant?.kind == .dumbbell ? (e.pairTotal == true ? " pair" : " each") :
            (variant?.kind == .assistance ? " assist" : "")
        let sides: [SetSegment.Side?] = variant?.measure == .eachSide ? [.left, .right] : [nil]
        performance = .init(segments: sides.map { .init(load: e.load, count: e.seconds ?? e.minReps, side: $0) },
                            warmup: target.isWarmup)
    }

    var shortSetLabel: String {
        target.isWarmup ? "Warm-up \(target.round)" : "Set \(target.round)"
    }

    var compactDetail: String {
        let e = target.exercise
        let amount = e.load.map { "\(BarbellPlateLoad.formatWeight($0)) \(e.unit) × " } ?? ""
        let suffix = e.seconds != nil ? "s" : ""
        return "\(amount)\(e.seconds ?? e.minReps)\(suffix)"
    }
}

private struct WatchAdjustment: View {
    @State var draft: WatchDraft
    let state: WatchState
    var onLogged: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            ForEach(draft.performance.segments.indices, id: \.self) { i in
                let segment = $draft.performance.segments[i]
                if let side = segment.wrappedValue.side { Text(side == .left ? "Left" : "Right") }
                if draft.loaded {
                    TextField("Load \(draft.target.exercise.unit)\(draft.basis)", value: segment.load, format: .number)
                }
                let timed = draft.target.exercise.seconds != nil
                Stepper("\(segment.wrappedValue.count) \(timed ? "sec" : "reps")", value: segment.count, in: 0...(timed ? 86400 : 1000))
                if !timed {
                    Stepper("Misses \(segment.wrappedValue.misses)", value: segment.misses, in: 0...100)
                    Stepper("Partial \(segment.wrappedValue.partials)", value: segment.partials, in: 0...100)
                }
            }
            Picker("Effort", selection: $draft.performance.effort) {
                Text("Unrated").tag(SetEffort?.none)
                ForEach(0...10, id: \.self) { n in Text("\(n) RIR").tag(Optional(SetEffort.rir(Double(n)))) }
                ForEach(1...10, id: \.self) { n in Text("RPE \(n)").tag(Optional(SetEffort.rpe(Double(n)))) }
            }
            Button("Log Set") {
                state.commit(.recordSet(draft.target.id, draft.performance))
                if state.problem == nil {
                    dismiss()
                    onLogged?()
                }
            }
        }
    }
}
