// RunSessionView — An outdoor start and a glanceable, Watch-owned run.
// INVARIANT: Selecting a goal never starts recording. Finish is a separate confirmed action.
// WHY: The workout remains on screen through disconnects, without waiting on a phone.
import SwiftUI
import BulkheadHealth

struct RunStartView: View {
    let state: WatchState
    @AppStorage("run.route") private var route = false

    var body: some View {
        Label("Outdoor run", systemImage: "figure.run").font(.headline).foregroundStyle(.mint)
        ForEach(state.runs) { plan in
            Button(plan.title) { Task { await state.startRun(plan: plan, includeRoute: route) } }
                .buttonStyle(.borderedProminent)
        }
        Button("Open run", systemImage: "play.fill") {
            Task { await state.startRun(plan: nil, includeRoute: route) }
        }
        .buttonStyle(.borderedProminent)
        Toggle("Save route", isOn: $route).font(.footnote).padding(.horizontal, 4)
    }
}

struct RunSessionView: View {
    let recorder: RunRecorder
    @State private var confirmFinish = false
    @State private var confirmDiscard = false
    private var metrics: RunMetrics { recorder.metrics }

    var body: some View {
        ScrollView {
            if let record = recorder.record {
                if recorder.busy {
                    ProgressView(record.saving ? "Saving…" : "Starting…")
                } else {
                    metricsView
                    if let step = record.current {
                        target(step, record: record)
                    } else if record.plan != nil {
                        Label("Goal reached", systemImage: "checkmark").foregroundStyle(.mint)
                    }
                    if recorder.routeIssue {
                        Label("Route unavailable", systemImage: "location.slash").font(.caption)
                    }
                    HStack {
                        Button(metrics.paused ? "Resume" : "Pause",
                               systemImage: metrics.paused ? "play.fill" : "pause.fill") {
                            recorder.togglePause()
                        }.tint(.orange)
                        Button("Finish", systemImage: "stop.fill") { confirmFinish = true }.tint(.red)
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderedProminent)
                    .confirmationDialog("Finish and save this workout?", isPresented: $confirmFinish) {
                        Button("Save Workout") { Task { await recorder.finish() } }
                    }
                    if record.current != nil {
                        Button("Next step") { recorder.advance(manual: true) }.disabled(metrics.paused)
                    }
                    Button("Discard", role: .destructive) { confirmDiscard = true }
                        .confirmationDialog("Delete this workout?", isPresented: $confirmDiscard) {
                            Button("Discard Workout", role: .destructive) { recorder.discard() }
                        }
                }
            } else { ProgressView() }
        }
    }

    private var metricsView: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack {
                if metrics.paused {
                    Text(RunMetrics.clock(metrics.seconds)).foregroundStyle(.orange)
                } else {
                    let start = Date.now.addingTimeInterval(-metrics.seconds)
                    Text(timerInterval: start...Date.distantFuture, countsDown: false)
                }
                if let bpm = metrics.bpm {
                    Text(bpm.formatted(.number.precision(.fractionLength(0))) + " ♥")
                        .foregroundStyle(.red).fixedSize()
                }
            }.font(.body.weight(.medium))
            HStack(alignment: .firstTextBaseline) {
                if metrics.resolvedActivity == "swimming" {
                    Text("\(Int(metrics.metres.rounded()))").font(.system(.largeTitle, design: .rounded).bold())
                    Text("m")
                } else {
                    Text(metrics.distance).font(.system(.largeTitle, design: .rounded).bold())
                    Text("km")
                }
            }.foregroundStyle(.mint)
            HStack(alignment: .firstTextBaseline) {
                if metrics.resolvedActivity == "cycling" {
                    Text(metrics.speedKmh).font(.title2.bold())
                    Text("km/h").foregroundStyle(.secondary)
                } else if metrics.resolvedActivity != "swimming" {
                    Text(metrics.pace).font(.title2.bold())
                    Text("/km").foregroundStyle(.secondary)
                }
                Spacer()
                if metrics.paused { Text("Paused").font(.footnote).foregroundStyle(.orange) }
            }
        }
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.75)
    }

    private func target(_ step: PlannedWorkoutStep, record: WatchRunRecord) -> some View {
        VStack(alignment: .leading) {
            Text(step.displayName ?? "Step \(record.index + 1) of \(record.plan?.steps.count ?? 1)").fontWeight(.semibold)
            if let goal = step.goalValue {
                switch step.goalKind {
                case .distanceMeters:
                    Text("\(max(0, goal - metrics.metres + record.startMetres).formatted(.number.precision(.fractionLength(0)))) m left")
                case .timeSeconds:
                    let remaining = max(0, goal - metrics.seconds + record.startSeconds)
                    Text(RunMetrics.clock(remaining) + " left")
                default: EmptyView()
                }
            }
            if let low = step.alertMin, let high = step.alertMax {
                if step.alertKind == .paceRangeSecondsPerKm {
                    let pace = low == high ? RunMetrics.clock(low) : RunMetrics.clock(low) + "–" + RunMetrics.clock(high)
                    Text("Target " + pace + " /km")
                } else if step.alertKind == .heartRateRange {
                    Text("Target \(low.formatted())–\(high.formatted()) bpm")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .font(.footnote.monospacedDigit())
    }
}
