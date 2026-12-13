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
    private var book: WatchJournal { state.journal }
    var body: some View {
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
                if !book.started {
                    Text(offer.title).font(.headline)
                    Text(log.plan.count == 1 ? "1 exercise" : "\(log.plan.count) exercises").foregroundStyle(.secondary)
                    Button("Start with Health") { Task { await state.start(health: true) } }.buttonStyle(.borderedProminent)
                    Button("Sets Only") { Task { await state.start(health: false) } }
                } else if let target = log.next {
                    let draft = WatchDraft(target, library: offer.library)
                    Text(target.exercise.name).font(.headline)
                    Text(draft.title).foregroundStyle(.secondary).font(.caption)
                    Button { state.commit(.recordSet(target.id, draft.performance)) } label: {
                        Label(draft.summary, systemImage: "checkmark")
                    }.buttonStyle(.borderedProminent)
                    if let deadline = log.restUntil, deadline > .now {
                        Button { state.commit(.endRest) } label: {
                            HStack {
                                Text("Rest")
                                Text(timerInterval: min(Date.now, deadline)...deadline, countsDown: true).monospacedDigit()
                                Image(systemName: "xmark")
                            }
                        }
                    }
                    NavigationLink("Adjust") { WatchAdjustment(draft: draft, state: state) }
                    Button("Skip Set") { state.commit(.skipSet(target.id)) }
                    Text(state.recordingHealth ? "Recording in Health" : "Sets only").font(.caption2)
                } else if log.rows.contains(where: { $0.performance != nil }) {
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
        }.disabled(state.busy)
    }
    private var retry: some View {
        Button("Sync") { Task { await state.activate() } }
    }
}

private struct WatchDraft {
    let target: LiftTarget
    let title: String
    let basis: String
    let loaded: Bool
    var performance: SetPerformance

    init(_ target: LiftTarget, library: StrengthLibrary) {
        self.target = target
        let e = target.exercise
        let variant = library.variant(e.variantID)
        loaded = variant?.kind != .bodyweight
        let group = e.group.map { "\($0) · " } ?? ""
        title = group + (target.isWarmup ? "Warm-up \(target.round)" : "Set \(target.round) of \(e.sets)")
        basis = variant?.kind == .dumbbell ? (e.pairTotal == true ? " pair" : " each") :
            (variant?.kind == .assistance ? " assist" : "")
        let sides: [SetSegment.Side?] = variant?.measure == .eachSide ? [.left, .right] : [nil]
        performance = .init(segments: sides.map { .init(load: e.load, count: e.seconds ?? e.minReps, side: $0) },
                            warmup: target.isWarmup)
    }

    var summary: String {
        let e = target.exercise
        let amount = e.load.map { "\($0.formatted()) \(e.unit)\(basis) × " } ?? ""
        let unit = e.seconds != nil ? "s" : (performance.segments.count > 1 ? " per side" : " reps")
        return amount + "\(e.seconds ?? e.minReps)" + unit
    }
}

private struct WatchAdjustment: View {
    @State var draft: WatchDraft
    let state: WatchState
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
                if state.problem == nil { dismiss() }
            }
        }
    }
}
