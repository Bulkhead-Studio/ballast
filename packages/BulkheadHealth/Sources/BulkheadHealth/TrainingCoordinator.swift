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
    private var activeLift: LiftCommit?

    private enum Command: Sendable {
        case sync
        case save(TrainingBatch, StrengthLibrary?, Bool)
        case watch(WatchBatch)
        case review(UUID, String, Bool, TrainingProposal?)
        case undo(Int)
        case agentGrant(String, AgentGrant?)
        case deletedWorkouts(Set<UUID>)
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

    public func save(_ actions: [TrainingAction], baseRevision: Int, library: StrengthLibrary? = nil,
                     pinNew: Bool = false, now: Date = Date()) async throws {
        let batch = TrainingBatch(id: UUID(), baseRevision: baseRevision, actions: actions)
        _ = try await perform(.save(batch, library, pinNew), now: now)
    }

    @discardableResult
    public func performLift(_ operation: LiftOperation, now: Date = Date()) async throws -> TrainingCalendar {
        try await serialized { try $0.commitLift(operation, now: now) }
    }

    public func receive(_ batch: WatchBatch) async throws {
        _ = try await perform(.watch(batch), now: Date())
    }

    public func review(_ id: UUID, digest: String, approve: Bool, now: Date = Date()) async throws {
        _ = try await perform(.review(id, digest, approve, nil), now: now)
    }

    public func approve(_ proposal: TrainingProposal, now: Date = Date()) async throws {
        let request = proposal.request
        _ = try await perform(.review(request.id, request.digest, true, proposal), now: now)
    }

    /// Retry on the managing phone if iCloud delivered settings before the calendar.
    public func prepareBridgeGrants(now: Date = Date()) async throws {
        try await serialized { phone in
            let snapshot = try phone.router.calendarData()
            let calendar = try phone.router.decodeCalendar(snapshot)
            try phone.checkOwner(calendar)
            _ = try phone.prepareBridgeGrants(calendar, snapshot: snapshot, now: now)
        }
    }

    private func prepareBridgeGrants(_ calendar: TrainingCalendar, snapshot: Data?, now: Date,
                                     bridgeOnly: Bool = false) throws -> Bool {
        // A missing calendar may arrive later. An owned calendar with no agents is a revocation.
        let previous = calendar.agentGrants ?? [:]
        guard calendar.ownerID != nil, var config = try router.store.loadConfig() else {
            if previous.isEmpty { return false }
            throw TrainingError.conflict("grant", "Wait for the iPhone settings and calendar to sync.")
        }
        let published = config.features == .bridge
        guard !bridgeOnly || published, let ceiling = config.priorGrantFeatures else { return false }
        // Use a temporary copy to narrow valid grants even while MCP is paused.
        config.features = ceiling
        config.scopes.ballastMCP = true
        var prepared: [String: AgentGrant] = [:]
        for (id, saved) in previous {
            if published, saved.bridgePrepared == true {
                prepared[id] = saved
                continue
            }
            guard var grant = calendar.effectiveAgentGrant(id, config: config, now: now) else { continue }
            // A single all-sports permission cannot preserve a partial recording grant.
            if !ceiling.readsAllSports { grant.capabilities.remove(.workoutsRead) }
            if !grant.capabilities.contains(.trainingRead) { grant.capabilities.remove(.trainingWrite) }
            guard !grant.capabilities.subtracting([.privateAccess]).isEmpty else { continue }
            grant.bridgePrepared = true
            prepared[id] = grant
        }
        try Task.checkCancellation()
        if prepared != previous {
            var updated = calendar
            updated.agentGrants = prepared.isEmpty ? nil : prepared
            try router.persist(updated, replacingData: snapshot)
        }
        // Commit the marker after the calendar so an interrupted migration remains retryable.
        try finishGrantMigration(now: now)
        return prepared != previous
    }

    private func finishGrantMigration(now: Date) throws {
        var patch = BallastConfigPatch()
        patch.finishGrantMigration = true
        _ = try router.updateConfig(patch, now: now)
    }

    // An explicit access decision supersedes any combined-app calendar still in transit.
    private func closePendingMigration(now: Date) throws {
        guard let config = try router.store.loadConfig(), config.features == .bridge,
              config.priorGrantFeatures != nil else { return }
        try finishGrantMigration(now: now)
    }

    /// The managing iPhone issues a fresh ID on every save, even after revoking and reusing a draft.
    @discardableResult
    public func setAgentGrant(agentID: String, grant: AgentGrant?, now: Date = Date()) async throws -> AgentGrant? {
        var issued = grant.map {
            AgentGrant(agentID: $0.agentID, capabilities: $0.capabilities, expiresAt: $0.expiresAt)
        }
        issued?.bridgePrepared = true
        _ = try await perform(.agentGrant(agentID, issued), now: now)
        return issued
    }

    public func revert(baseRevision: Int) async throws {
        _ = try await perform(.undo(baseRevision), now: Date())
    }

    public func claimCalendar() async throws {
        _ = try await perform(.claim, now: Date())
    }

    /// Pairing an empty installation can establish ownership, never transfer it or alter grants.
    public func adoptUnownedCalendar() async throws {
        try await serialized { phone in
            let data = try phone.router.calendarData()
            var calendar = try phone.router.decodeCalendar(data)
            try phone.checkOwner(calendar)
            guard calendar.ownerID == nil else { return }
            guard let id = phone.deviceID else { throw TrainingError.invalid("owner", "Missing managing device.") }
            calendar.ownerID = id
            try phone.router.persist(calendar, replacingData: data)
        }
    }

    /// Reconciles explicit Apple Health workout deletions without discarding user-logged sets.
    public func handleDeletedWorkouts(_ ids: Set<UUID>, now: Date = Date()) async throws {
        guard !ids.isEmpty else { return }
        _ = try await perform(.deletedWorkouts(ids), now: now)
    }

    private func perform(_ command: Command, now: Date) async throws -> InboxSyncReport {
        try await serialized { try await $0.execute(command, now: now) }
    }

    private func serialized<T: Sendable>(
        _ work: @escaping @Sendable (isolated WorkoutInboxProcessor) async throws -> T
    ) async throws -> T {
        let previous = tail
        let task = Task {
            await previous?.value
            try Task.checkCancellation()
            return try await work(self)
        }
        tail = Task { _ = await task.result }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private func checkOwner(_ calendar: TrainingCalendar) throws {
        if let owner = calendar.ownerID, owner != deviceID {
            throw TrainingError.conflict("owner", "Another iPhone manages this schedule. Select the managing device in Ballast.")
        }
    }

    private func commitLift(_ operation: LiftOperation, now: Date) throws -> TrainingCalendar {
        // Reuse only an exact match for the coordinated file, including grants and ownership.
        let data = try router.calendarData()
        if activeLift?.data != data { activeLift = nil }
        var calendar = try activeLift?.calendar ?? router.decodeCalendar(data)
        try checkOwner(calendar)
        guard try router.getConfig().features?.strength != false else { throw TrainingError.sportDisabled }
        let revision = calendar.revision
        // Match the calendar's ISO 8601 precision so a relaunch yields the identical set and rest deadline.
        try calendar.performLift(operation, now: Date(timeIntervalSince1970: floor(now.timeIntervalSince1970)))
        try Task.checkCancellation()
        guard calendar.revision != revision else { return calendar }
        if let entry = calendar.entries.first(where: { $0.id == operation.sessionID }), entry.lift?.matches(entry) == false {
            throw TrainingError.conflict("lift", "The set log conflicts with its plan. The file was left untouched.")
        }
        calendar.ownerID = deviceID
        let saved = try LiftCommit(calendar, reusing: activeLift)
        try router.persistLift(saved, replacing: data)
        activeLift = calendar.entries.contains { $0.lift?.active == true } ? saved : nil
        return calendar
    }

    private func grantOwner(_ agentID: String, enabling: Bool) throws -> UUID {
        guard let deviceID, TrainingCalendar.validAgentID(agentID), !enabling || agentID != AgentGrant.builtInID else {
            throw TrainingError.invalid("agentID", "Choose a valid Ballast MCP agent on the managing iPhone.")
        }
        if enabling {
            if let config = try router.store.loadConfig() {
                guard config.permitsAgent(agentID) else {
                    throw TrainingError.invalid("access", "Enable Ballast MCP on the managing iPhone.")
                }
            } else {
                // Persist the phone's initial switch value. A Mac without a synced config must deny access.
                try router.store.saveConfig(BallastConfig(scopes: .init(ballastMCP: true)))
            }
        }
        return deviceID
    }

    private func execute(_ command: Command, now: Date) async throws -> InboxSyncReport {
        var snapshot = try router.calendarData()
        var calendar = try router.decodeCalendar(snapshot)
        let initial: TrainingCalendar
        if case .claim = command {
            try closePendingMigration(now: now)
            initial = calendar
            calendar.ownerID = deviceID
            calendar.grant = nil
            calendar.agentGrants = nil
            calendar.statusAccessGrantedAt = nil
            calendar.revision += 1
        } else {
            try checkOwner(calendar)
            if calendar.agentGrants?.values.contains(where: { $0.bridgePrepared != true }) == true,
               try prepareBridgeGrants(calendar, snapshot: snapshot, now: now, bridgeOnly: true) {
                snapshot = try router.calendarData()
                calendar = try router.decodeCalendar(snapshot)
                try checkOwner(calendar)
            }
            initial = calendar
        }
        if case .watch(let batch) = command {
            // A previous reservation is still owned by that wrist after a switch change.
            // receive checks the original execution, device and contiguous event positions.
            try calendar.receive(batch)
            try Task.checkCancellation()
            if calendar != initial {
                calendar.ownerID = deviceID
                try router.persist(calendar, replacingData: snapshot)
            }
            return InboxSyncReport()
        }
        if case .deletedWorkouts(let deletedIDs) = command {
            var changed = false
            for i in calendar.entries.indices {
                guard let linked = calendar.entries[i].workoutID, deletedIDs.contains(linked) else { continue }
                calendar.entries[i].workoutID = nil
                // Preserve performed sets and Watch completion; revert to planned only if Health was sole completion proof.
                if calendar.entries[i].status == .completed && calendar.entries[i].lift?.finishedAt == nil && !calendar.entries[i].watchCompleted {
                    calendar.entries[i].status = .planned
                }
                changed = true
            }
            if changed {
                calendar.revision += 1
                calendar.ownerID = deviceID
                try router.persist(calendar, replacingData: snapshot)
            }
            return InboxSyncReport()
        }
        // INVARIANT: Changing agent access never processes a proposal or schedules a workout.
        if case .agentGrant(let agentID, let grant) = command {
            if let grant {
                let scopes = grant.capabilities
                guard grant.agentID == agentID, grant.expiresAt.map({ now < $0 }) ?? true,
                      scopes.isSubset(of: AgentCapability.bridge),
                      !scopes.subtracting([.privateAccess]).isEmpty,
                      !scopes.contains(.trainingWrite) || scopes.contains(.trainingRead) else {
                    throw TrainingError.invalid("grant", "Check the agent, permissions and expiration.")
                }
            }
            calendar.ownerID = try grantOwner(agentID, enabling: grant != nil)
            try closePendingMigration(now: now)
            var grants = calendar.agentGrants ?? [:]
            grants[agentID] = grant
            calendar.agentGrants = grants.isEmpty ? nil : grants
            // A superseded status check or programme permission must never outlive a revocation.
            calendar.statusAccessGrantedAt?[agentID] = nil
            if calendar.grant?.agentID == agentID { calendar.grant = nil }
            try router.persist(calendar, replacingData: snapshot)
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
        let shouldQueryWatch = scheduler.isSupported() || !calendar.submitted.isEmpty
        let access = shouldQueryWatch ? await scheduler.authorizationState() : .unsupported
        let rows = access == .authorized ? await scheduler.scheduledPlans() : []
        // Authorization can suspend while another iPhone transfers ownership or revokes a grant.
        guard try router.calendarData() == snapshot else {
            throw TrainingError.conflict("calendar", "The calendar changed. Refresh before continuing.")
        }
        let agentConfig = try router.store.loadConfig()
        let features = agentConfig?.features ?? BallastFeatures()
        let workouts = try loadRelevantWorkouts(for: calendar, command: command, features: features, now: now)
        calendar.recordCompletions(rows: rows, workouts: workouts, features: features)
        if calendar != initial {
            calendar.ownerID = deviceID
            snapshot = try router.persist(calendar, replacingData: snapshot)
        }
        for plan in old { try router.store.deletePlannedWorkout(id: plan.id) }

        let requests = try router.trainingMailbox(in: calendar).requests
        var decision: (id: UUID, approve: Bool, proposal: TrainingProposal?)?
        switch command {
        case .save(let batch, let library, let pinNew):
            try calendar.checkSports(batch, for: features)
            let previous = calendar.strengthLibrary
            if let library {
                guard features.strength else { throw TrainingError.sportDisabled }
                try library.validate(previous: previous)
                calendar.library = library
            }
            calendar = try calendar.applying(batch, agentID: nil, now: now, workouts: workouts).calendar
            if previous != calendar.strengthLibrary { calendar.undo?.previousLibrary = previous }
            if pinNew {
                let created = Set(calendar.undo?.created ?? [])
                for i in calendar.entries.indices where created.contains(calendar.entries[i].id) {
                    calendar.entries[i].pinned = true
                }
            }
        case .review(let id, let digest, let approve, let proposal):
            guard requests.contains(where: { $0.id == id && $0.digest == digest }) else {
                throw TrainingError.conflict("id", "This request has changed. Refresh Ballast.")
            }
            decision = (id, approve, proposal)
        case .undo(let revision):
            if calendar.canUndo && !calendar.canUndo(for: features) { throw TrainingError.sportDisabled }
            try calendar.revert(baseRevision: revision)
        case .sync, .claim, .watch, .agentGrant, .deletedWorkouts: break
        }

        var resolved: [UUID] = []
        var reviewFailure: TrainingError?
        let config = agentConfig ?? BallastConfig()
        for request in requests {
            let selected = request.id == decision?.id
            // A manual decision commits only the batch on screen. Normal sync handles the rest.
            if decision != nil && !selected { continue }
            let denied = selected && decision?.approve == false
            var appliedDigest: String?
            var failure: String?
            do {
                guard !denied, config.permitsAgent(request.agentID) else {
                    throw TrainingError.invalid("request", denied ? "Declined on iPhone." : "Ballast MCP is disabled.")
                }
                let result = try calendar.applying(request.batch, agentID: request.agentID, now: now,
                                                   grantID: request.grantID, config: config)
                guard result.preview.digest == request.digest else {
                    throw TrainingError.conflict("digest", "The preview has changed.")
                }
                guard selected || !result.preview.requiresApproval else { continue }
                if let proposal = decision?.proposal, !proposal.edits.isEmpty {
                    guard proposal.request == request else {
                        throw TrainingError.conflict("digest", "Refresh the proposal before applying your version.")
                    }
                    let batch = proposal.batch
                    let revised = try calendar.applying(batch, agentID: request.agentID, now: now, grantID: request.grantID, config: config)
                    calendar = revised.calendar
                    for i in calendar.entries.indices where proposal.edits[calendar.entries[i].id] != nil {
                        calendar.entries[i].pinned = true
                    }
                    appliedDigest = revised.preview.digest
                } else {
                    calendar = result.calendar
                }
            } catch let error as TrainingError {
                failure = error.message
                if selected && !denied { reviewFailure = error }
            }
            let status = failure != nil ? "rejected" : appliedDigest == nil ? "accepted" : "revised"
            let note = appliedDigest == nil ? failure : "Applied with edits on iPhone. Refresh the program."
            calendar.receipts.append(TrainingReceipt(id: request.id, status: status,
                revision: calendar.revision, message: note, digest: request.digest, agentID: request.agentID,
                appliedDigest: appliedDigest))
            resolved.append(request.id)
        }
        try Task.checkCancellation()
        if calendar != initial || !calendar.entries.isEmpty { calendar.ownerID = deviceID }
        if calendar != initial { snapshot = try router.persist(calendar, replacingData: snapshot) }
        for id in resolved { try? router.removeRequest(id) }
        let report = try await TrainingWindow(router: router, scheduler: scheduler)
            .reconcile(calendar, snapshot: snapshot, access: access, rows: rows, now: now,
                       runningEnabled: features.running && agentConfig?.watchDeliveryEnabled != false)
        if let reviewFailure { throw reviewFailure }
        return report
    }

    // WHY: Auto-linking only needs workouts around unlinked planned/completed entries (plus direct UUID
    // lookups for finished lifts and explicit .link actions), avoiding full multi-year workout scans.
    private func loadRelevantWorkouts(
        for calendar: TrainingCalendar,
        command: Command,
        features: BallastFeatures,
        now: Date
    ) throws -> [WorkoutDeltaRecord] {
        var directIDs = Set<UUID>()
        var earliestAutoLinkSlot: Date?
        var hasAutoLinkCandidate = false

        for entry in calendar.entries where features.allows(entry.slot) {
            if let log = entry.lift, (log.owner == .watch || log.recordsHealth == true),
               log.finishedAt != nil, !entry.suppressAutoLink, entry.workoutID == nil {
                directIDs.insert(log.id)
                continue
            }
            if entry.lift == nil, entry.status == .planned || entry.status == .completed,
               !entry.suppressAutoLink, entry.workoutID == nil {
                hasAutoLinkCandidate = true
                if let slotDate = TrainingDay.date(entry.slot.day) {
                    earliestAutoLinkSlot = earliestAutoLinkSlot.map { min($0, slotDate) } ?? slotDate
                }
            }
        }
        if case .save(let batch, _, _) = command {
            for action in batch.actions where action.kind == .link {
                if let workoutID = action.workoutID { directIDs.insert(workoutID) }
            }
        }

        var workouts: [WorkoutDeltaRecord] = []
        var seen = Set<UUID>()
        if hasAutoLinkCandidate {
            let earliestProgram = calendar.programs.compactMap { TrainingDay.date($0.startDay) }.min()
            let anchor = [earliestAutoLinkSlot, earliestProgram, now].compactMap { $0 }.min() ?? now
            let since = anchor.addingTimeInterval(-60 * 86_400)
            for workout in try router.store.loadWorkouts(since: since, activityType: nil, limit: nil)
            where seen.insert(workout.id).inserted {
                workouts.append(workout)
            }
        }
        for id in directIDs where !seen.contains(id) {
            if let workout = try router.store.loadWorkout(matchingID: id),
               seen.insert(workout.id).inserted {
                workouts.append(workout)
            }
        }
        return workouts
    }
}

private extension TrainingCalendar {
    mutating func recordCompletions(rows: [ScheduledWatchPlanSummary], workouts: [WorkoutDeltaRecord], features: BallastFeatures) {
        let done = Set(rows.filter { $0.isComplete && manages($0) }.map(\.id))
        let recorded = Dictionary(grouping: workouts.filter { $0.trainingPlanID != nil }, by: \.trainingPlanID)
        var linked = Set(entries.compactMap(\.workoutID))
        var changed = false
        for i in entries.indices where features.allows(entries[i].slot) {
            var entry = entries[i]
            if let log = entry.lift, (log.owner == .watch || log.recordsHealth == true), log.finishedAt != nil,
               !entry.suppressAutoLink, entry.workoutID == nil {
                let identifier = StrengthWorkoutMetadataSeam(externalUUID: log.id).syncIdentifier
                let matches = workouts.filter { $0.id == log.id && $0.syncIdentifier == identifier }
                if matches.count == 1, linked.insert(log.id).inserted {
                    entries[i].workoutID = log.id
                    changed = true
                }
            }
            guard entry.lift == nil, entry.status == .planned || entry.status == .completed else { continue }
            if !entry.slot.isStrength, done.contains(entry.id) { entry.watchCompleted = true }
            if !entry.suppressAutoLink, entry.workoutID == nil, let matches = recorded[entry.id],
               matches.count == 1, let workout = matches.first,
               workout.activityType == entry.slot.activity || (entry.slot.isStrength && workout.activityType == "functional_strength"),
               linked.insert(workout.id).inserted {
                entry.workoutID = workout.id
            }
            if entry.watchCompleted || entry.workoutID != nil { entry.status = .completed }
            if entries[i] != entry { entries[i] = entry; changed = true }
        }
        if changed { revision += 1 }
    }
}
