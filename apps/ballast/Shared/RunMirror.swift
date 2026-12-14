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
    var avgSpeed: Double?
    var currentLapPaceSecondsPerKm: Double?
    var activeKcal: Double?
    var cadenceSPM: Double?
    var powerWatts: Double?
    var strideLengthMeters: Double?
    var verticalOscillationCm: Double?
    var groundContactTimeMs: Double?
    var elevationGainMeters: Double?
    var hrZone: Int?
    var hrZoneProgress: Double?
    var avgBPM: Double?
    var currentZoneSeconds: Double?
    var powerHistory: [Double]?
    var elevationHistory: [Double]?
    var completedLaps: Int?
    var lastSplitPaceSecondsPerKm: Double?
    var lastSplitSpeedMetersPerSecond: Double?
    var lastSplitDurationSeconds: Double?
    var lastSplitIndex: Int?
    var lastSplitIsManual: Bool?
    var stepTitle: String?
    var stepRemaining: String?
    var targetRange: String?
    var guidance: String?
    var gaugePosition: Double?
    var autoPaused: Bool?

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

    var pace: String { Self.paceString(fromSpeed: speed) }
    var avgPace: String { Self.paceString(fromSpeed: avgSpeed) }

    var lapPace: String {
        guard let sec = currentLapPaceSecondsPerKm, sec.isFinite, sec > 0 else { return "–:––" }
        return Self.clock(sec)
    }

    var speedKmh: String {
        guard let speed, speed > 0.1 else { return "–" }
        return String(format: "%.1f", speed * 3.6)
    }

    var avgSpeedKmh: String {
        guard let avgSpeed, avgSpeed > 0.1 else { return "–" }
        return String(format: "%.1f", avgSpeed * 3.6)
    }

    static func paceString(fromSpeed speed: Double?) -> String {
        guard let speed, speed > 0.2 else { return "–:––" }
        return clock(1000 / speed)
    }

    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < 1_000_000 else { return "–:––" }
        let time = Int(seconds.rounded())
        return String(format: "%d:%02d", time / 60, time % 60)
    }

    static func durationClock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < 1_000_000 else { return "0:00" }
        let total = Int(seconds.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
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
        guard let latest = data.last, latest.count < 4096,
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
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Label(
                        metrics.paused ? (metrics.autoPaused == true ? "Auto-Paused" : "Paused") : "Watch",
                        systemImage: metrics.paused ? "pause.fill" : metrics.symbolName
                    )
                    .foregroundStyle(metrics.paused ? .orange : .mint)
                    Spacer()
                    Text(RunMetrics.durationClock(metrics.seconds))
                        .foregroundStyle(.secondary)
                    if let bpm = metrics.bpm {
                        HStack(spacing: 4) {
                            Text(bpm.formatted(.number.precision(.fractionLength(0))) + " bpm")
                                .foregroundStyle(.red)
                            if let zone = metrics.hrZone {
                                Text("Z\(zone)")
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Self.zoneColor(zone).opacity(0.22), in: Capsule())
                                    .foregroundStyle(Self.zoneColor(zone))
                            }
                        }
                    }
                }
                HStack(spacing: 12) {
                    if metrics.resolvedActivity == "swimming" {
                        Text("\(Int(metrics.metres.rounded())) m").fontWeight(.semibold)
                    } else if metrics.resolvedActivity == "cycling" {
                        Text(metrics.distance + " km").fontWeight(.semibold)
                        Text(metrics.speedKmh + " km/h").foregroundStyle(.secondary)
                    } else {
                        Text(metrics.distance + " km").fontWeight(.semibold)
                        Text(metrics.pace + " /km").foregroundStyle(.secondary)
                    }
                    if let cadence = metrics.cadenceSPM {
                        let unit = metrics.resolvedActivity == "cycling" ? "rpm" : "spm"
                        Text("\(Int(cadence.rounded())) \(unit)").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let step = metrics.stepTitle {
                        Text(metrics.stepRemaining.map { "\(step) · \($0)" } ?? step)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .font(.subheadline.monospacedDigit().weight(.medium))
            .padding(14)
            .glassEffect(.regular, in: .rect(cornerRadius: 22))
            .padding(.horizontal)
        }
    }

    private static func zoneColor(_ zone: Int) -> Color {
        switch zone {
        case 1: .blue
        case 2: .mint
        case 3: .yellow
        case 4: .orange
        default: .red
        }
    }
}
#endif
