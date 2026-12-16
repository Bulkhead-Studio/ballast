// MacBridge — The single local authority for the menu, the receiver and every MCP worker.
// INVARIANT: Resolve exactly the signed build's container and check the pairing for each command.
// WHY: The Mac may be offline or paused while the phone revokes access.
import BallastMCPCore
import BulkheadHealth
import Foundation
import Synchronization

struct BridgeStatus: Sendable {
    var link: RipplePairing = .unpaired
    var enabled = false
    var grants: [AgentGrant] = []
    var lastSync: Date?
    var request: UUID?

    var pairing: UUID? {
        if case .paired(let id) = link { return id }
        return nil
    }

    var active: UUID? { enabled ? pairing : nil }
}

final class AccessGate: Sendable {
    private let generation = Mutex<UUID?>(nil)

    func setOpen(_ open: Bool) {
        generation.withLock { $0 = open ? UUID() : nil }
    }
    var ticket: UUID? { generation.withLock { $0 } }
}

actor MacBridge {
    enum Action { case inspect, invite, cancelInvitation(UUID), unpair, refresh, cancel(UUID) }

    let root: URL
    private let access: AccessGate
    private var session: (pairing: UUID, ticket: UUID, drafts: TrainingDrafts)?

    init(root: URL, access: AccessGate) {
        self.root = root
        self.access = access
    }

    private enum SetupError: Error { case waitingForConfig }

    private static func enabled(root: URL) throws -> Bool {
        guard let config = try RippleSnapshot.emptyStore(root: root).loadConfig() else {
            throw SetupError.waitingForConfig
        }
        return config.scopes.ballastMCP && config.scopes.macHealthBridge
    }

    private func verified(_ id: UUID) throws {
        guard try RippleLink.state(root: root) == .paired(id), try Self.enabled(root: root) else { throw RippleLinkError.changed }
    }

    func perform(_ action: Action) throws -> BridgeStatus {
        switch action {
        case .invite:
            if try RippleLink.state(root: root) == .unpaired {
                try RippleSnapshot.clear()
                try RippleLink.invite(root: root)
            }
        case .cancelInvitation(let id): try RippleLink.cancelInvitation(root: root, id: id)
        case .unpair:
            try RippleLink.unpair(root: root)
            try RippleSnapshot.clear()
        case .inspect, .refresh, .cancel: break
        }

        let link = try RippleLink.state(root: root)
        var status = BridgeStatus(link: link)
        guard case .paired(let id) = link else {
            if link == .unpaired || link == .otherDevice { try RippleSnapshot.clear() }
            return status
        }
        status.enabled = try Self.enabled(root: root)
        guard status.enabled else {
            try RippleSnapshot.clear()
            return status
        }
        let router = BallastCommandRouter(store: RippleSnapshot.emptyStore(root: root))
        let calendar = try router.trainingCalendar()
        let config = try router.getConfig()
        status.grants = (calendar.agentGrants ?? [:]).keys.compactMap { name in
            calendar.effectiveAgentGrant(name, config: config)
        }.sorted { $0.agentID.localizedStandardCompare($1.agentID) == .orderedAscending }
        switch action {
        case .refresh: try RippleRefresh.request(root: root, pairing: id)
        case .cancel(let request): try RippleRefresh.complete(root: root, pairing: id, request: request)
        default: break
        }
        status.request = try RippleRefresh.pending(root: root, pairing: id)
        status.lastSync = try RippleSnapshot.lastSuccess(pairing: id)
        return status
    }

    func receive(_ data: Data, pairing: UUID, includeRuns: Bool) throws -> (Date, [WorkoutFinish]) {
        try verified(pairing)
        let snapshot = try RippleSnapshot.receive(data, pairing: pairing)
        try verified(pairing)
        guard includeRuns, access.ticket != nil else { return (snapshot.lastSuccessAt, []) }
        let workouts = try snapshot.store(root: root).loadWorkouts(since: Date().addingTimeInterval(-86400))
        return (snapshot.lastSuccessAt, workouts.compactMap { WorkoutFinish($0) }.filter { $0.sport == .run })
    }

    func listen(pairing: UUID) throws -> AsyncThrowingStream<RippleDelivery, Error> {
        try verified(pairing)
        return try RippleLink.listen(root: root)
    }

    func runSummary(pairing: UUID, grant: AgentGrant, ids: [UUID]) throws -> String {
        try verified(pairing)
        guard let ticket = access.ticket, (1...16).contains(ids.count), grant.allows(.workoutsRead),
              let snapshot = try RippleSnapshot.load(pairing: pairing) else { throw RippleLinkError.changed }
        let store = snapshot.store(root: root)
        let router = BallastCommandRouter(store: store)
        guard router.agentGrant(agentID: grant.agentID) == grant else { throw RippleLinkError.changed }
        let rows = try ids.map { id in
            guard let record = try store.loadWorkout(matchingID: id), record.activityType == "running",
                  record.durationSeconds > 0, record.durationSeconds.isFinite,
                  record.end > Date().addingTimeInterval(-86400), record.end <= .now else { throw RippleLinkError.changed }
            var components = ["elapsed seconds \(record.durationSeconds.rounded())"]
            if let distance = record.distanceMeters, distance > 0, distance.isFinite {
                components.append("meters \(distance.rounded())")
                components.append("seconds per km \((record.durationSeconds * 1000 / distance).rounded())")
            }
            return components.joined(separator: ", ")
        }
        try verified(pairing)
        guard access.ticket == ticket, router.agentGrant(agentID: grant.agentID) == grant else { throw RippleLinkError.changed }
        return rows.joined(separator: "\n")
    }

    func respond(_ call: RippleCall) async -> MCPResponse? {
        guard let ticket = access.ticket,
              case .paired(let pairing) = try? RippleLink.state(root: root), (try? Self.enabled(root: root)) == true else {
            return call.unavailable
        }
        // A missing or expired snapshot must never prevent calendar access or a refresh request.
        let snapshot = try? RippleSnapshot.load(pairing: pairing)
        let store = snapshot?.store(root: root) ?? RippleSnapshot.emptyStore(root: root)
        guard access.ticket == ticket else { return call.unavailable }
        // A pause/resume or new pairing must never restore an earlier draft.
        if session?.pairing != pairing || session?.ticket != ticket {
            session = (pairing, ticket, TrainingDrafts { [access, root] in
                access.ticket == ticket && (try? RippleLink.state(root: root)) == .paired(pairing)
                    && (try? Self.enabled(root: root)) == true
            })
        }
        guard let session else { return call.unavailable }
        let result = await call.answer(store: store, hasHealth: snapshot != nil, drafts: session.drafts)
        guard access.ticket == ticket, (try? verified(pairing)) != nil else { return call.unavailable }
        return result
    }
}
