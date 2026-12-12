// LiftLink — Exchange only the current reservation and a bounded unacknowledged prefix.
// INVARIANT: WatchConnectivity delivery is never a commit. Only the persisted journal is.
// WHY: The latest context must be enough to resume after either process is suspended.

import Foundation
import WatchConnectivity
import BulkheadHealth

struct WatchReport: Codable, Sendable {
    let device: UUID
    let active: UUID?
    let batch: WatchBatch?
}

struct PhoneReport: Codable, Sendable {
    let offer: WatchOffer?
    let released: UUID?
    let running: Bool?
    let strength: Bool?
    let runs: [WatchRunPlan]?

    init(offer: WatchOffer?, released: UUID?, features: BallastFeatures = .init(running: false),
         training: TrainingCalendar = .init()) {
        self.offer = offer
        self.released = released
        running = features.running
        strength = features.strength
        runs = features.running ? WatchRunPlan.upcoming(in: training) : []
    }
}

@MainActor
final class LiftLink: NSObject, WCSessionDelegate {
    private var received: ((Data?) -> Void)?
    private let key = "ballast.lift.v1"

    func activate(_ handler: @escaping (Data?) -> Void) {
        guard WCSession.isSupported() else { return }
        received = handler
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func refresh() {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        let session = WCSession.default
        #if os(iOS)
        guard session.isPaired && session.isWatchAppInstalled else { received?(nil); return }
        #endif
        received?(session.receivedApplicationContext[key] as? Data)
    }

    func publish<T: Encodable>(_ report: T) throws {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        let session = WCSession.default
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(report)
        guard session.applicationContext[key] as? Data != data else { return }
        try session.updateApplicationContext([key: data])
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState,
                             error: (any Error)?) {
        Task { @MainActor in self.refresh() }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        Task { @MainActor in self.refresh() }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in self.refresh() }
    }

    #if os(iOS)
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in self.refresh() }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {
        Task { @MainActor in self.received?(nil) }
    }

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        Task { @MainActor in self.received?(nil); WCSession.default.activate() }
    }
    #endif
}
