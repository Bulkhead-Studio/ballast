// TrainingCoordinator — Single iPhone writer for manual edits, agent changes and Apple delivery.
// INVARIANT: Serialize across suspension points and persist decisions before external effects.
// WHY: Foreground refresh, CloudKit and HealthKit can all wake the same coordinator together.

import Foundation
import WorkoutKit

public actor WorkoutInboxProcessor {
    private let router: BallastCommandRouter
    private let scheduler: any WatchWorkoutScheduling
    private let deviceID: UUID?
    private var tail: Task<Void, Never>?

    private enum Command: Sendable {
        case sync
        case save(TrainingBatch)
        case review(UUID, String, Bool)
        case undo(Int)
        case grant(TrainingGrant?)
        case statusAccess(String, Bool)
        case agentGrant(String, TelegraphGrant?)
        case claim
    }

    public init(store: any HealthContainerStore, scheduler: any WatchWorkoutScheduling, deviceID: UUID? = nil) {
        router = BallastCommandRouter(store: store)
        self.scheduler = scheduler
        self.deviceID = deviceID
    }

    public func processInbox(now: Date = Date()) async throws -> InboxSyncReport {
        try await perform(.sync, now: now)
    }

    public func save(_ actions: [TrainingAction], baseRevision: Int, now: Date = Date()) async throws {
        let batch = TrainingBatch(id: UUID(), baseRevision: baseRevision, actions: actions)
        _ = try await perform(.save(batch), now: now)
    }

    public func review(_ id: UUID, digest: String, approve: Bool, now: Date = Date()) async throws {
        _ = try await perform(.review(id, digest, approve), now: now)
    }

    public func setGrant(_ grant: TrainingGrant?) async throws {
        _ = try await perform(.grant(grant), now: Date())
    }

    /// Allow one agent to check its own change status for 24 hours, or revoke access.
    public func setStatusAccess(agentID: String, allowed: Bool, now: Date = Date()) async throws {
        _ = try await perform(.statusAccess(agentID, allowed), now: now)
    }

    /// The managing iPhone issues a fresh ID on every save, even after revoking and reusing a draft.
    @discardableResult
    public func setAgentGrant(agentID: String, grant: TelegraphGrant?, now: Date = Date()) async throws -> TelegraphGrant? {
        let issued = grant.map {
            TelegraphGrant(agentID: $0.agentID, capabilities: $0.capabilities, expiresAt: $0.expiresAt)
        }
        _ = try await perform(.agentGrant(agentID, issued), now: now)
        return issued
    }

    public func revert(baseRevision: Int) async throws {
        _ = try await perform(.undo(baseRevision), now: Date())
    }

    public func claimCalendar() async throws {
        _ = try await perform(.claim, now: Date())
    }

    private func perform(_ command: Command, now: Date) async throws -> InboxSyncReport {
        let previous = tail
        let task = Task {
            await previous?.value
            try Task.checkCancellation()
            return try await execute(command, now: now)
        }
        tail = Task { _ = await task.result }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private func grantOwner(_ agentID: String, enabling: Bool) throws -> UUID {
        guard let deviceID, TrainingCalendar.validAgentID(agentID) else {
            throw TrainingError.invalid("agentID", "Choose a valid Telegraph agent on the managing iPhone.")
        }
        if enabling {
            if let config = try router.store.loadConfig() {
                guard config.scopes.telegraphMCP else {
                    throw TrainingError.invalid("access", "Enable Telegraph in Ballast Settings.")
                }
            } else {
                // Persist the phone's initial switch value. A Mac without a synced config must deny access.
                try router.store.saveConfig(BallastConfig())
            }
        }
        return deviceID
    }

    private func execute(_ command: Command, now: Date) async throws -> InboxSyncReport {
        var calendar = try router.trainingCalendar()
        let initial = calendar
        if case .claim = command {
            calendar.ownerID = deviceID
            calendar.grant = nil
            calendar.agentGrants = nil
            calendar.statusAccessGrantedAt = nil
            calendar.revision += 1
        } else if let owner = calendar.ownerID, owner != deviceID {
            throw TrainingError.conflict("owner", "Another iPhone manages this schedule. Change the device in Training Options.")
        }
        // INVARIANT: Changing agent access never processes a proposal or schedules a workout.
        if case .agentGrant(let agentID, let grant) = command {
            if let grant {
                let scopes = grant.capabilities
                guard grant.agentID == agentID, grant.expiresAt.map({ now < $0 }) ?? true,
                      !scopes.subtracting([.privateAccess]).isEmpty,
                      !scopes.contains(.trainingWrite) || scopes.contains(.trainingRead),
                      !scopes.contains(.settingsWrite) || scopes.contains(.settingsRead) else {
                    throw TrainingError.invalid("grant", "Check the agent, permissions and expiration.")
                }
            }
            calendar.ownerID = try grantOwner(agentID, enabling: grant != nil)
            var grants = calendar.agentGrants ?? [:]
            grants[agentID] = grant
            calendar.agentGrants = grants.isEmpty ? nil : grants
            // A superseded status check or programme permission must never outlive a revocation.
            calendar.statusAccessGrantedAt?[agentID] = nil
            if calendar.grant?.agentID == agentID { calendar.grant = nil }
            try router.persist(calendar)
            return InboxSyncReport()
        }
        if case .statusAccess(let agentID, let allowed) = command {
            guard !allowed || calendar.agentGrants?[agentID] == nil else {
                throw TrainingError.invalid("agentID", "Manage this agent in Agents.")
            }
            calendar.ownerID = try grantOwner(agentID, enabling: allowed)
            let active = calendar.statusExpirations(now: now)
            var grants = (calendar.statusAccessGrantedAt ?? [:]).filter { active[$0.key] != nil }
            grants[agentID] = allowed ? now : nil
            calendar.statusAccessGrantedAt = grants.isEmpty ? nil : grants
            try router.persist(calendar)
            return InboxSyncReport()
        }
        let old = try router.store.loadPlannedWorkouts(status: nil)
        for plan in old where !calendar.entries.contains(where: { $0.id == plan.id }) {
            var entry = TrainingEntry(slot: TrainingSlot(watchPlan: plan))
            if plan.status == .cancelled { entry.status = .cancelled }
            if plan.status == .completed { entry.status = .completed; entry.watchCompleted = true }
            if plan.status != .pending { calendar.submitted[plan.id.uuidString] = plan }
            calendar.entries.append(entry)
        }
        if calendar.entries.count != initial.entries.count { calendar.revision += 1 }
        let access = await scheduler.authorizationState()
        let rows = access == .authorized ? await scheduler.scheduledPlans() : []
        let workouts = calendar.entries.isEmpty ? [] : try router.store.loadWorkouts(since: nil, activityType: nil, limit: nil)
        calendar.recordCompletions(rows: rows, workouts: workouts)
        if calendar != initial {
            calendar.ownerID = deviceID
            try router.persist(calendar)
        }
        for plan in old { try router.store.deletePlannedWorkout(id: plan.id) }

        let requests = try router.trainingRequests()
        var decision: (id: UUID, approve: Bool)?
        switch command {
        case .save(let batch):
            calendar = try calendar.applying(batch, agentID: nil, now: now, workouts: workouts).calendar
        case .review(let id, let digest, let approve):
            guard requests.contains(where: { $0.id == id && $0.digest == digest }) else {
                throw TrainingError.conflict("id", "This request has changed. Refresh Train.")
            }
            decision = (id, approve)
        case .undo(let revision):
            try calendar.revert(baseRevision: revision)
        case .grant(let grant):
            if let grant {
                guard calendar.agentGrants?[grant.agentID] == nil,
                      !grant.agentID.isEmpty, grant.agentID.count <= 80, TrainingDay.date(grant.throughDay) != nil,
                      calendar.programs.contains(where: { $0.id == grant.programID }),
                      !grant.actions.isEmpty, grant.actions.allSatisfy(["put","move","skip","cancel"].contains) else {
                    throw TrainingError.invalid("grant", "Choose an agent, programme, end date and actions.")
                }
            }
            calendar.grant = grant
        case .sync, .claim, .statusAccess, .agentGrant: break
        }

        var resolved: [UUID] = []
        var reviewFailure: TrainingError?
        let enabled = try router.store.loadConfig()?.scopes.telegraphMCP
        for request in requests {
            let selected = request.id == decision?.id
            let denied = selected && decision?.approve == false
            var failure: String?
            do {
                guard !denied, enabled ?? (request.grantID == nil) else {
                    throw TrainingError.invalid("request", denied ? "Declined in Train." : "Telegraph is disabled.")
                }
                let result = try calendar.applying(request.batch, agentID: request.agentID, now: now,
                                                   grantID: request.grantID)
                guard result.preview.digest == request.digest else {
                    throw TrainingError.conflict("digest", "The preview has changed.")
                }
                guard selected || !result.preview.requiresApproval else { continue }
                calendar = result.calendar
            } catch let error as TrainingError {
                failure = error.message
                if selected && !denied { reviewFailure = error }
            }
            calendar.receipts.append(TrainingReceipt(id: request.id, status: failure == nil ? "accepted" : "rejected",
                revision: calendar.revision, message: failure, digest: request.digest, agentID: request.agentID))
            resolved.append(request.id)
        }
        if calendar != initial || !calendar.entries.isEmpty { calendar.ownerID = deviceID }
        if calendar != initial { try router.persist(calendar) }
        for id in resolved { try? router.removeRequest(id) }
        let report = try await TrainingWindow(router: router, scheduler: scheduler)
            .reconcile(calendar, access: access, rows: rows, now: now)
        if let reviewFailure { throw reviewFailure }
        return report
    }
}

private extension TrainingCalendar {
    mutating func recordCompletions(rows: [ScheduledWatchPlanSummary], workouts: [WorkoutDeltaRecord]) {
        let done = Set(rows.filter { $0.isComplete && manages($0) }.map(\.id))
        let recorded = Dictionary(grouping: workouts.filter { $0.trainingPlanID != nil }, by: \.trainingPlanID)
        var linked = Set(entries.compactMap(\.workoutID))
        var changed = false
        for i in entries.indices {
            var entry = entries[i]
            guard entry.status == .planned || entry.status == .completed else { continue }
            if done.contains(entry.id) { entry.watchCompleted = true }
            if !entry.suppressAutoLink, entry.workoutID == nil, let matches = recorded[entry.id],
               matches.count == 1, let workout = matches.first, linked.insert(workout.id).inserted {
                entry.workoutID = workout.id
            }
            if entry.watchCompleted || entry.workoutID != nil { entry.status = .completed }
            if entries[i] != entry { entries[i] = entry; changed = true }
        }
        if changed { revision += 1 }
    }
}
