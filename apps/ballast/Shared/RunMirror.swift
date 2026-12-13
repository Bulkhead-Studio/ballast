// RunMirror — The companion displays a Watch-owned session without writing another workout.
// INVARIANT: A new mirrored session replaces the previous object. Disconnected snapshots disappear.
// WHY: Updates contain only live fields and are never used for final Health reconciliation.
import Foundation
import HealthKit
import SwiftUI

struct RunMetrics: Codable, Equatable, Sendable {
    var metres = 0.0
    var seconds = 0.0
    var bpm: Double?
    var speed: Double?
    var paused = false
    var activityType: String?

    var resolvedActivity: String { activityType ?? "running" }

    var symbolName: String {
        switch resolvedActivity {
        case "cycling": "bicycle"
        case "walking": "figure.walk"
        case "swimming": "figure.pool.swim"
        default: "figure.run"
        }
    }

    var distance: String { String(format: "%.2f", metres / 1000) }

    var pace: String {
        guard let speed, speed > 0.2 else { return "–:––" }
        return Self.clock(1000 / speed)
    }

    var speedKmh: String {
        guard let speed, speed > 0.1 else { return "–" }
        return String(format: "%.1f", speed * 3.6)
    }

    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < 1_000_000 else { return "–:––" }
        let time = Int(seconds.rounded())
        return String(format: "%d:%02d", time / 60, time % 60)
    }
}

#if os(iOS)
@MainActor @Observable
final class RunMirror: NSObject, HKWorkoutSessionDelegate {
    static let shared = RunMirror()
    private let store = HKHealthStore()
    private var session: HKWorkoutSession?
    private(set) var metrics: RunMetrics?

    func activate() {
        store.workoutSessionMirroringStartHandler = { [weak self] session in
            Task { @MainActor in
                switch session.workoutConfiguration.activityType {
                case .running, .cycling, .walking, .swimming:
                    guard let self else { return }
                    self.session = session
                    self.metrics = nil
                    session.delegate = self
                case .traditionalStrengthTraining, .functionalStrengthTraining:
                    LiftHealthRecorder.shared.attachMirroredWatchSession(session)
                default:
                    break
                }
            }
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didReceiveDataFromRemoteWorkoutSession data: [Data]) {
        guard let latest = data.last, latest.count < 2048,
              let sample = try? JSONDecoder().decode(RunMetrics.self, from: latest) else { return }
        Task { @MainActor in
            guard self.session === workoutSession else { return }
            self.metrics = sample
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
                                    from fromState: HKWorkoutSessionState, date: Date) {
        if toState == .ended || toState == .stopped { clear(workoutSession) }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: any Error) {
        clear(workoutSession)
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didDisconnectFromRemoteDeviceWithError error: (any Error)?) {
        clear(workoutSession)
    }

    nonisolated private func clear(_ workout: HKWorkoutSession) {
        Task { @MainActor in
            guard self.session === workout else { return }
            self.metrics = nil
            self.session = nil
        }
    }
}

struct RunMirrorView: View {
    var body: some View {
        if let metrics = RunMirror.shared.metrics {
            HStack(spacing: 12) {
                Label(metrics.paused ? "Paused" : "Watch", systemImage: metrics.paused ? "pause.fill" : metrics.symbolName)
                Spacer()
                if metrics.resolvedActivity == "swimming" {
                    Text("\(Int(metrics.metres.rounded())) m")
                    Text(RunMetrics.clock(metrics.seconds))
                } else if metrics.resolvedActivity == "cycling" {
                    Text(metrics.distance + " km")
                    Text(metrics.speedKmh + " km/h")
                } else {
                    Text(metrics.distance + " km")
                    Text(metrics.pace + " /km")
                }
                if let bpm = metrics.bpm { Text(bpm.formatted(.number.precision(.fractionLength(0))) + " bpm") }
            }
            .font(.subheadline.monospacedDigit().weight(.medium))
            .padding(14)
            .glassEffect(.regular, in: .rect(cornerRadius: 22))
            .padding(.horizontal)
        }
    }
}
#endif
