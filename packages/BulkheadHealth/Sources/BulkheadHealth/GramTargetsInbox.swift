// GramTargetsInbox — coordinated point-target edits in the existing private Gram inbox.
// INVARIANT: The Mac can propose changes. Gram commits a new revision to SwiftData before acknowledging it.
// WHY: A retry after a missed response must not replay an edit or overwrite changes made on the phone.

import Foundation

public struct GramTargetsInbox: Sendable {
    public enum Status: String, Codable, Sendable { case queued, applied, rejected }

    private struct Request: Codable, Equatable {
        let id: UUID
        let delegation: AgentDelegation
        let baseRevision: UUID
        let patch: GramTargetPatch
        var nextRevision = UUID()
        var status = Status.queued
    }

    private let files: CoordinatedContainerFileStore
    private let router: BallastCommandRouter
    private var snapshot: URL { files.rootURL.appendingPathComponent("config/gram-targets.json") }
    private var inbox: URL { files.rootURL.appendingPathComponent("inbox/gram-targets", isDirectory: true) }

    public init(store: any HealthContainerStore) {
        files = CoordinatedContainerFileStore(rootURL: store.rootURL)
        router = BallastCommandRouter(store: store)
    }

    private func url(_ caller: AgentDelegation, _ id: UUID) -> URL {
        inbox.appendingPathComponent("\(caller.grantID.uuidString)-\(id.uuidString).json")
    }

    private func read<T: Decodable>(_ type: T.Type, at path: URL) throws -> T? {
        guard let data = try files.readData(from: path) else { return nil }
        return try BulkheadHealthCodec.makeDecoder().decode(type, from: data)
    }

    private func permits(_ caller: AgentDelegation, write: Bool = false) -> Bool {
        guard let live = router.agentGrant(agentID: caller.agentID),
              caller.grantID == live.id, live.allows(.nutritionRead) else { return false }
        return !write || live.allows(.nutritionWrite)
    }

    public func targets(for caller: AgentDelegation, changeID: UUID? = nil) throws -> (GramTargets, Status?) {
        guard permits(caller) else { throw GramTargetError.disabled }
        guard let targets = try read(GramTargets.self, at: snapshot) else { throw GramTargetError.unavailable }
        guard let id = changeID else { return (targets, nil) }
        guard let request = try read(Request.self, at: url(caller, id)), request.id == id,
              request.delegation == caller else { throw GramTargetError.unknown }
        return (targets, request.status)
    }

    public func submit(_ patch: GramTargetPatch, id: UUID, baseRevision: UUID, caller: AgentDelegation) throws -> Status {
        guard permits(caller, write: true) else { throw GramTargetError.disabled }
        let path = url(caller, id)
        if let prior = try read(Request.self, at: path) {
            guard prior.id == id, prior.delegation == caller, prior.baseRevision == baseRevision,
                  prior.patch == patch else { throw GramTargetError.conflict }
            return prior.status
        }
        guard let current = try read(GramTargets.self, at: snapshot) else { throw GramTargetError.unavailable }
        guard current.revision == baseRevision else { throw GramTargetError.stale }
        let request = Request(id: id, delegation: caller, baseRevision: baseRevision, patch: patch)
        _ = try current.applying(patch, revision: request.nextRevision)
        try files.writeJSON(request, to: path, immutable: true)
        return .queued
    }

    /// Gram owns the saved revision. Publishing a local edit first invalidates earlier queued changes.
    @discardableResult
    public func reconcile(_ local: GramTargets, save: (GramTargets) throws -> Void) throws -> Bool {
        let calendar = try router.trainingCalendar()
        let config = try? router.store.loadConfig()
        let openAllowed = config.map {
            $0.scopes.ballastMCP && $0.scopes.openMCPAccess &&
                AgentGrant.openMCP(agentID: "open").limited(to: $0).allows(.nutritionRead)
        } ?? false
        let explicitAllowed = calendar.agentGrants?.values.contains(where: { permits(AgentDelegation($0)) }) ?? false
        guard openAllowed || explicitAllowed else { return false }
        var current = local
        let published = try read(GramTargets.self, at: snapshot)
        if published != current {
            if published?.revision == current.revision { current.revision = UUID() }
            try save(current)
            try files.writeJSON(current, to: snapshot)
        }
        for path in try files.listJSONFiles(in: inbox) {
            guard var request = try? read(Request.self, at: path), request.status == .queued,
                  path.lastPathComponent == url(request.delegation, request.id).lastPathComponent else { continue }
            if current.revision == request.nextRevision {
                // A previous save succeeded but the receipt had not synced yet.
                request.status = .applied
            } else if current.revision == request.baseRevision,
                      let next = try? current.applying(request.patch, revision: request.nextRevision),
                      permits(request.delegation, write: true) {
                try save(next)
                current = next
                try files.writeJSON(current, to: snapshot)
                request.status = .applied
            } else {
                request.status = .rejected
            }
            try files.writeJSON(request, to: path)
        }
        return local != current
    }
}
