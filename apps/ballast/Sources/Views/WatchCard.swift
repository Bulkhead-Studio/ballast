// WatchCard — Show the next decision or workout on the Open water screen.
// INVARIANT: Only a matched WorkoutKit occurrence is scheduled on Watch.
// WHY: The interval strip and native preview should always describe the same plan.
import SwiftUI
import WorkoutKit
import BulkheadHealth

extension BallastAppState {
    func previewPlan(for session: TrainingSession) -> WorkoutPlan? {
        if let slot = session.slot { return workoutPlan(for: slot) }
        return scheduledWatchPlans.first {
            TrainingSession.ID($0.id, $0.scheduledDate) == session.id
        }?.composition
    }
}

extension TrainingSession {
    var cardStatus: String { status == .scheduled ? "Scheduled on Watch" : deliveryLabel }

    var cardDate: String {
        if let slot, slot.time == nil { return slot.day }
        guard let date = id.minute else { return "" }
        let formatter = DateFormatter()
        formatter.doesRelativeDateFormatting = true
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

struct WatchTimeChange {
    let times: String
    let detail: String

    init?(from old: TrainingSlot, to next: TrainingSlot) {
        guard let before = old.time, let after = next.time, before != after else { return nil }
        var moved = old
        moved.time = after
        guard moved == next else { return nil }
        times = "\(before) → \(after)"
        if next.timeZone == TimeZone.current.identifier, let date = next.date {
            let formatter = DateFormatter()
            formatter.doesRelativeDateFormatting = true
            formatter.dateStyle = .medium
            detail = "\(next.title) · \(formatter.string(from: date))"
        } else {
            detail = "\(next.title) · \(next.day) · \(next.timeZone)"
        }
    }
}

enum WatchPhase: Equatable {
    case easy, work, recovery

    static func preview(_ plan: WorkoutPlan) -> [Self] {
        guard case .custom(let workout) = plan.workout, !workout.blocks.isEmpty else { return [] }
        var phases: [Self] = workout.warmup == nil ? [] : [.easy]
        for block in workout.blocks {
            // Omit oversize prescriptions rather than truncating the visible repetitions.
            guard !block.steps.isEmpty, block.iterations > 0,
                  block.iterations <= (20 - phases.count) / block.steps.count else { return [] }
            for _ in 0..<block.iterations {
                for step in block.steps {
                    switch step.purpose {
                    case .work: phases.append(.work)
                    case .recovery: phases.append(.recovery)
                    @unknown default: return []
                    }
                }
            }
        }
        if workout.cooldown != nil { phases.append(.easy) }
        return phases
    }
}

struct WatchCard: View {
    let state: BallastAppState
    @Environment(\.colorScheme) private var scheme

    private var accent: Color { scheme == .dark ? Color(red: 0.52, green: 0.92, blue: 0.8) : Color(red: 0, green: 0.47, blue: 0.4) }
    private var amber: Color { scheme == .dark ? Color(red: 0.95, green: 0.75, blue: 0.46) : Color(red: 0.60, green: 0.34, blue: 0.04) }

    var body: some View {
        Group {
            if state.ownsCalendar, state.config.scopes.ballastMCP, let request = state.trainingRequests.first {
                if state.trainingRequests.count == 1 {
                    NavigationLink { ChangeReview(state: state, request: request) } label: {
                        review(request)
                    }.id(request.digest)
                } else {
                    scheduleLink {
                        row("Review \(state.trainingRequests.count) requests", icon: "arrow.left.arrow.right", color: amber)
                    }
                }
            } else if state.config.watchDeliveryEnabled == false {
                scheduleLink { row("Watch scheduling paused", icon: "pause.circle", color: amber) }
            } else if let session = state.upcoming.first {
                if let plan = state.previewPlan(for: session) {
                    WorkoutPreviewButton(plan: plan) {
                        workout(session, phases: WatchPhase.preview(plan))
                    }
                } else {
                    scheduleLink { workout(session, phases: []) }
                }
            } else {
                scheduleLink { row("No upcoming workouts", icon: "calendar", color: .primary) }
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("bridge.watchCard")
    }

    private func scheduleLink<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        NavigationLink { WatchSchedule(state: state) } label: { label() }
    }

    @ViewBuilder private func review(_ request: TrainingRequest) -> some View {
        if request.batch.actions.count == 1, let action = request.batch.actions.first,
           action.kind == .move, let id = action.id,
           let original = state.training.entries.first(where: { $0.id == id })?.slot,
           let proposed = try? TrainingProposal(request, in: state.training),
           let next = proposed.proposed[id], let move = WatchTimeChange(from: original, to: next) {
            card("Review time change", icon: "arrow.left.arrow.right", color: amber) {
                HStack(spacing: 10) {
                    text(move.times, detail: move.detail)
                    Spacer(minLength: 0)
                    Image(systemName: "clock").font(.title2).foregroundStyle(amber)
                        .frame(width: 43, height: 43).background(amber.opacity(0.14), in: Circle())
                        .accessibilityHidden(true)
                }
            }
        } else {
            row("Review changes from \(request.agentID)", icon: "arrow.left.arrow.right", color: amber)
        }
    }

    private func workout(_ session: TrainingSession, phases: [WatchPhase]) -> some View {
        let confirmed = session.status == .scheduled
        let date = session.cardDate
        return card(session.cardStatus, icon: confirmed ? "applewatch" : "clock", color: confirmed ? accent : .secondary) {
            ViewThatFits(in: .horizontal) {
                if !phases.isEmpty {
                    HStack(spacing: 12) {
                        text(session.title, detail: date).fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 0)
                        strip(phases)
                    }
                }
                text(session.title, detail: date)
            }
        }
    }

    private func row(_ title: String, icon: String, color: Color) -> some View {
        card(title, icon: icon, color: color) { EmptyView() }
    }

    private func card<Detail: View>(_ title: String, icon: String, color: Color, @ViewBuilder detail: () -> Detail) -> some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack(spacing: 7) {
                Image(systemName: icon).font(.body).accessibilityHidden(true)
                Text(title).font(.callout.weight(.medium))
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(Color.secondary)
                    .accessibilityHidden(true)
            }.foregroundStyle(color)
            detail()
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(22)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 33))
        .contentShape(.rect(cornerRadius: 33))
    }

    private func text(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.title.weight(.semibold)).foregroundStyle(Color.primary)
            Text(detail).font(.body).foregroundStyle(Color.secondary)
        }
    }

    private func strip(_ phases: [WatchPhase]) -> some View {
        HStack(alignment: .bottom, spacing: 2.8) {
            ForEach(phases.indices, id: \.self) { index in
                let phase = phases[index]
                RoundedRectangle(cornerRadius: 3)
                    .fill(LinearGradient(colors: [accent, accent.opacity(0.62)], startPoint: .top, endPoint: .bottom))
                    .frame(width: phase == .easy ? 16 : phase == .work ? 7.4 : 4,
                           height: phase == .easy ? 21 : phase == .work ? 39 : 12)
                    .opacity(phase == .easy ? 0.68 : phase == .work ? 1 : 0.5)
            }
        }.accessibilityHidden(true)
    }
}
