// TrainingDrafts — Keep a short-lived validated batch in the process that owns its pairing.
// INVARIANT: A handle cannot replace the agent’s current grant or the calendar revision check.
// WHY: Each Mac IPC call gets a new router. Preview and apply can arrive on different workers.
import BulkheadHealth
import Foundation

public actor TrainingDrafts {
    private struct Draft {
        let id = UUID()
        let batch: TrainingBatch
        let digest: String
        let grant: AgentGrant
        let deadline: ContinuousClock.Instant
    }

    private var entries: [Draft] = []
    private var submitting: [UUID: (grant: UUID, slots: Set<UUID>)] = [:]
    private var expiry: Task<Void, Never>?
    private let isCurrent: @Sendable () -> Bool

    public init(isCurrent: @escaping @Sendable () -> Bool = { true }) {
        self.isCurrent = isCurrent
    }

    deinit { expiry?.cancel() }

    func save(_ batch: TrainingBatch, digest: String, grant: AgentGrant,
              now: ContinuousClock.Instant = .now) throws -> UUID {
        try Task.checkCancellation()
        guard isCurrent() else { throw Self.unavailable }
        entries.removeAll { $0.deadline <= now }
        if let previous = entries.first(where: { $0.grant == grant && $0.batch.id == batch.id }) {
            guard previous.digest == digest else {
                throw ToolIssue("change_id", "Choose a new ID for a different proposal.", code: "conflict")
            }
            return previous.id
        }
        // A validated batch is limited to 1 MiB. Bound combined memory across all agents.
        if entries.count == 16 { entries.removeFirst() }
        let draft = Draft(batch: batch, digest: digest, grant: grant, deadline: now + .seconds(600))
        entries.append(draft)
        scheduleExpiry()
        return draft.id
    }

    func submit(_ id: UUID, grant: AgentGrant, router: BallastCommandRouter,
                now: ContinuousClock.Instant = .now) async throws -> TrainingReceipt {
        try Task.checkCancellation()
        guard let draft = entries.first(where: { $0.id == id }), draft.deadline > now,
              draft.grant == grant, isCurrent() else { throw Self.unavailable }
        // Reserve occurrences across the actor suspension. Replays of a submitted change
        // still go through the router's digest check, even if newer edits now exist.
        guard submitting[id] == nil else {
            throw ToolIssue("draft_id", "Submission in progress. Check the change status.", code: "conflict")
        }
        let slots = try draft.batch.sessionIDs()
        if try router.trainingReceipt(id: draft.batch.id, agentID: grant.agentID) == nil {
            let occupied = submitting.values.contains { $0.grant == grant.id && !$0.slots.isDisjoint(with: slots) }
            let queued = try router.pendingTraining(agentID: grant.agentID)
            guard !occupied, try !queued.contains(where: { try !$0.sessionIDs().isDisjoint(with: slots) }) else {
                throw ToolIssue("actions", "A change to this session is already queued. Check pending plans.", code: "conflict")
            }
        }
        submitting[id] = (grant.id, slots)
        defer { submitting[id] = nil }
        guard isCurrent() else { throw Self.unavailable }
        // The router rechecks the digest, grant and revision and returns existing receipts on retry.
        return try await router.submitTraining(draft.batch, digest: draft.digest, agentID: grant.agentID, grantID: grant.id)
    }

    private static let unavailable = ToolIssue("draft_id", "Draft unavailable. Check change_id in read_training before previewing again.", code: "not_found")

    private func scheduleExpiry() {
        expiry?.cancel()
        guard let deadline = entries.first?.deadline else { return }
        expiry = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            await self?.expire()
        }
    }

    private func expire() {
        entries.removeAll { $0.deadline <= .now }
        scheduleExpiry()
    }
}

private extension TrainingBatch {
    func sessionIDs() throws -> Set<UUID> {
        Set(try expanded().compactMap { $0.kind == .put ? $0.slot?.id : $0.id })
    }
}
