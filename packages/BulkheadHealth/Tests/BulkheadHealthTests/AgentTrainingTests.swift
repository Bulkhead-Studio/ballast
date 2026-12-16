// AgentTrainingTests — Exercise grants through the real calendar and immutable mailbox.
// INVARIANT: The iPhone checks exactly the delegation used to preview a batch.
// WHY: Offline delivery can outlast an agent's permission, even if it later gets a new grant.
import Foundation
import Testing
import WorkoutKit
@testable import BulkheadHealth

private struct OfflineScheduler: WatchWorkoutScheduling {
    let capacity = 0
    func isSupported() -> Bool { false }
    func authorizationState() async -> WatchSchedulerAuthState { .unsupported }
    func requestAuthorization() async -> WatchSchedulerAuthState { .unsupported }
    func scheduledPlans() async -> [ScheduledWatchPlanSummary] { [] }
    func remove(_ planned: PlannedWatchWorkout) async throws { Issue.record("Unexpected Watch removal") }
    func schedule(_ planned: PlannedWatchWorkout) async throws -> WorkoutPlan {
        throw TrainingError.invalid("watch", "Unexpected Watch scheduling")
    }
}

private struct DelegatedTraining {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: CoordinatedContainerFileStore { .init(rootURL: directory) }
    var router: BallastCommandRouter { .init(store: store) }
    func phone() -> WorkoutInboxProcessor {
        WorkoutInboxProcessor(store: store, scheduler: OfflineScheduler(), deviceID: UUID())
    }
    func cleanup() { try? FileManager.default.removeItem(at: directory) }
    let draft = AgentGrant(agentID: "coach", capabilities: [.trainingRead, .trainingWrite, .privateAccess])
    let program = TrainingProgram(name: "Mixed block", startDay: "2027-03-08", timeZone: "UTC", weeks: 2)
    var create: TrainingBatch { TrainingBatch(id: UUID(), baseRevision: 0, actions: [.program(program)]) }

    @discardableResult
    func queue(_ batch: TrainingBatch, as grant: AgentGrant) async throws -> TrainingPreview {
        let preview = try router.trainingPreview(batch, agentID: grant.agentID, grantID: grant.id)
        #expect(!preview.requiresApproval)
        let receipt = try await router.submitTraining(batch, digest: preview.digest, agentID: grant.agentID, grantID: grant.id)
        #expect(receipt.status == "queued")
        return preview
    }
}

@Test func delegatedTrainingAppliesAutomaticallyAcrossProgrammesAndPreservesPins() async throws {
    let f = DelegatedTraining()
    defer { f.cleanup() }
    let owner = f.phone()
    try await owner.setAgentGrant(agentID: "coach", grant: f.draft)
    let grant = try #require(f.router.agentGrant(agentID: "coach"))
    let slot = TrainingSlot(programID: f.program.id, day: f.program.startDay, time: "08:00", timeZone: "UTC",
                            title: "Tempo", goal: .init(goalKind: .timeSeconds, goalValue: 1200))
    var second = slot
    second.id = UUID()
    let create = TrainingBatch(id: UUID(), baseRevision: 0, actions: [.program(f.program), .put(slot), .put(second)])
    let preview = try await f.queue(create, as: grant)
    #expect(try f.router.trainingCalendar().entries.isEmpty)
    _ = try await owner.processInbox()
    let replay = try await f.router.submitTraining(create, digest: preview.digest, agentID: "coach", grantID: grant.id)
    #expect(replay.status == "accepted")
    #expect(try f.router.trainingCalendar().revision == 1)
    let update = TrainingBatch(id: UUID(), baseRevision: 1,
                               actions: [.move(slot.id, day: "2027-03-10", time: nil), .skip(second.id)])
    try await f.queue(update, as: grant)
    _ = try await owner.processInbox()
    let moved = try f.router.trainingCalendar()
    #expect(moved.entries.first?.slot.day == "2027-03-10")
    #expect(moved.entries.last?.status == .skipped)
    let cancel = TrainingBatch(id: UUID(), baseRevision: 2, actions: [.cancel(slot.id)])
    try await f.queue(cancel, as: grant)
    _ = try await owner.processInbox()
    #expect(try f.router.trainingCalendar().entries.first?.status == .cancelled)
    try await owner.revert(baseRevision: 3)
    try await owner.save([.put(slot)], baseRevision: 4)
    let pinned = TrainingBatch(id: UUID(), baseRevision: 5, actions: [.cancel(slot.id)])
    #expect(throws: TrainingError.self) { try f.router.trainingPreview(pinned, agentID: "coach", grantID: grant.id) }
    #expect(throws: TrainingError.self) { try f.router.trainingPreview(cancel, agentID: "coach", grantID: grant.id) }
}

@Test func grantReplacementCannotReviveQueuedChangesOrAuthorizeOlderPreviews() async throws {
    let f = DelegatedTraining()
    defer { f.cleanup() }
    let owner = f.phone()
    try await owner.setAgentGrant(agentID: "coach", grant: f.draft)
    let original = try #require(f.router.agentGrant(agentID: "coach"))
    let batch = f.create
    let old = try await f.queue(batch, as: original)
    #expect(throws: TrainingError.self) { try f.router.trainingPreview(batch, agentID: "other", grantID: original.id) }
    try await owner.setAgentGrant(agentID: "coach", grant: nil)
    try await owner.setAgentGrant(agentID: "coach", grant: f.draft)
    let replacement = try #require(f.router.agentGrant(agentID: "coach"))
    #expect(replacement.id != original.id)
    #expect(try f.router.trainingRequests().isEmpty)
    #expect(try f.router.trainingCalendar().revision == 0)
    #expect(throws: TrainingError.self) { try f.router.trainingPreview(batch, agentID: "coach") }
    #expect(try f.router.trainingPreview(batch, agentID: "coach", grantID: replacement.id).digest != old.digest)
    await #expect(throws: TrainingError.self) {
        try await f.router.submitTraining(batch, digest: old.digest, agentID: "coach", grantID: replacement.id)
    }
    await #expect(throws: TrainingError.self) {
        try await owner.review(batch.id, digest: old.digest, approve: true)
    }
    #expect(try f.router.trainingReceipt(id: batch.id, agentID: "coach")?.status == "rejected")
    #expect(try f.router.trainingCalendar().programs.isEmpty)
}

@Test func expiresBeforeCommitAndTransfersClearEveryAgent() async throws {
    let f = DelegatedTraining()
    defer { f.cleanup() }
    let owner = f.phone(), other = f.phone()
    let expiry = Date.now.addingTimeInterval(300)
    let draft = AgentGrant(agentID: "coach", capabilities: f.draft.capabilities, expiresAt: expiry)
    try await owner.setAgentGrant(agentID: "coach", grant: draft)
    let grant = try #require(f.router.agentGrant(agentID: "coach"))
    #expect(f.router.agentGrant(agentID: "Coach") == nil)
    #expect(f.router.agentGrant(agentID: "coach", now: expiry) == nil)
    await #expect(throws: TrainingError.self) { try await other.setAgentGrant(agentID: "coach", grant: nil) }
    let batch = f.create
    try await f.queue(batch, as: grant)
    _ = try await owner.processInbox(now: expiry)
    #expect(try f.router.trainingReceipt(id: batch.id, agentID: "coach")?.status == "rejected")
    try await owner.setAgentGrant(agentID: "coach", grant: f.draft)
    try await owner.setAgentGrant(agentID: "reader", grant: .init(agentID: "reader", capabilities: [.trainingRead]))
    let reader = try #require(f.router.agentGrant(agentID: "reader"))
    #expect(throws: TrainingError.self) { try f.router.trainingPreview(f.create, agentID: "reader", grantID: reader.id) }
    try await other.claimCalendar()
    #expect(try f.router.trainingCalendar().agentGrants == nil)
    #expect(f.router.agentGrant(agentID: "coach") == nil)
    #expect(f.router.agentGrant(agentID: "reader") == nil)
}

@Test func malformedGrantOrMissingConfigCannotEnableAutomation() async throws {
    let f = DelegatedTraining()
    defer { f.cleanup() }
    let phone = f.phone()
    await #expect(throws: TrainingError.self) { try await phone.setAgentGrant(agentID: "other", grant: f.draft) }
    let invalidSets: [Set<AgentCapability>] = [[], [.privateAccess], [.trainingWrite], [.settingsWrite]]
    for capabilities in invalidSets {
        let invalid = AgentGrant(agentID: "coach", capabilities: capabilities)
        await #expect(throws: TrainingError.self) { try await phone.setAgentGrant(agentID: "coach", grant: invalid) }
    }
    try await phone.setAgentGrant(agentID: "coach", grant: f.draft)
    let grant = try #require(f.router.agentGrant(agentID: "coach"))
    let batch = f.create
    try await f.queue(batch, as: grant)
    _ = try f.router.updateConfig(.init(ballastMCPScope: false))
    #expect(f.router.agentGrant(agentID: "coach") == nil)
    try FileManager.default.removeItem(at: f.directory.appendingPathComponent("config/ballast-config.json"))
    #expect(f.router.agentGrant(agentID: "coach") == nil)
    #expect(throws: TrainingError.self) { try f.router.trainingPreview(batch, agentID: "coach", grantID: grant.id) }
    _ = try await phone.processInbox()
    #expect(try f.router.trainingCalendar().receipts.first?.status == "rejected")
}

@Test func legacyProposalsAndMixedBatchesAreRejectedBeforeReviewOrCommit() async throws {
    let f = DelegatedTraining()
    defer { f.cleanup() }
    let phone = f.phone()
    try await phone.save([.program(f.program)], baseRevision: 0)
    let old = TrainingGrant(agentID: "coach", programID: f.program.id, throughDay: "2027-03-20", actions: ["put"])
    var legacy = try f.router.trainingCalendar()
    legacy.grant = old
    legacy.statusAccessGrantedAt = ["coach": .now]
    try f.router.persist(legacy)
    _ = try f.router.updateConfig(.init(ballastMCPScope: true))
    #expect(f.router.agentGrant(agentID: "coach") == nil)
    #expect(throws: TrainingError.self) { try f.router.trainingReceipt(id: UUID(), agentID: "coach") }
    let run = TrainingSlot(day: f.program.startDay, time: "08:00", timeZone: "UTC", title: "Tempo",
                           goal: .init(goalKind: .timeSeconds, goalValue: 1200))
    let lift = TrainingSlot(day: f.program.startDay, timeZone: "UTC", title: "Lift",
                            activity: "strength_training", exercises: [.init(name: "Row")])
    let unbound = TrainingBatch(id: UUID(), baseRevision: 1, actions: [.put(run)])
    #expect(throws: TrainingError.self) { try f.router.trainingPreview(unbound, agentID: "coach") }
    let issued = try await phone.setAgentGrant(agentID: "coach", grant: f.draft)
    let grant = try #require(issued)
    _ = try f.router.updateConfig(.init(requireAgentApprovalScope: true))
    let mixed = TrainingBatch(id: UUID(), baseRevision: 1, actions: [.put(run), .put(lift)])
    for (batch, id) in [(unbound, nil as UUID?), (mixed, grant.id)] {
        let digest = try batch.digest(agentID: "coach", grantID: id)
        let request = TrainingRequest(batch: batch, agentID: "coach", digest: digest, submittedAt: .now, grantID: id)
        let url = f.directory.appendingPathComponent("training/requests/\(batch.id.uuidString.lowercased()).json")
        try f.store.writeJSON(request, to: url, immutable: true)
        #expect(throws: TrainingError.self) { try f.router.trainingPreview(batch, agentID: "coach", grantID: id) }
    }
    #expect(try f.router.trainingReviewMailbox().requests.isEmpty)
    _ = try await phone.processInbox()
    let saved = try f.router.trainingCalendar()
    #expect(saved.grant == nil && saved.entries.isEmpty && saved.revision == 1)
    #expect(Set(saved.receipts.filter { $0.status == "rejected" }.map(\.id)) == [mixed.id, unbound.id])
}

@Test func oldFeatureChoicesStillRestrictBroaderSavedGrants() async throws {
    let f = DelegatedTraining()
    defer { f.cleanup() }
    let phone = f.phone()
    let draft = AgentGrant(agentID: "coach", capabilities: AgentCapability.bridge)
    try await phone.setAgentGrant(agentID: "coach", grant: draft)
    _ = try f.router.updateConfig(.init(openMCPAccessScope: true, features: .init(recovery: false, running: false)))
    let grant = try #require(f.router.agentGrant(agentID: "coach"))
    #expect(grant.capabilities == [.privateAccess, .settingsRead, .workoutsRead, .sync])
    #expect(f.router.agentGrant(agentID: "stranger") == nil)
    #expect(throws: TrainingError.self) { try f.router.trainingPreview(f.create, agentID: "coach", grantID: grant.id) }
}

@Test func phoneMigrationPreservesExplicitIDsAndNeverExpandsPausedGrants() async throws {
    let f = DelegatedTraining()
    defer { f.cleanup() }
    let owner = f.phone()
    try await owner.claimCalendar()
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let expiry = now.addingTimeInterval(3600)
    let old = AgentGrant(agentID: "coach", capabilities: Set(AgentCapability.allCases), expiresAt: expiry)
    let expired = AgentGrant(agentID: "expired", capabilities: [.trainingRead], expiresAt: now)
    let embedded = AgentGrant(agentID: AgentGrant.builtInID, capabilities: [.trainingRead])
    let meals = AgentGrant(agentID: "meals", capabilities: [.nutritionRead, .privateAccess])
    var calendar = try f.router.trainingCalendar()
    calendar.agentGrants = [old.agentID: old, expired.agentID: expired, meals.agentID: meals, embedded.agentID: embedded]
    try f.router.persist(calendar)
    _ = try f.router.updateConfig(.init(ballastMCPScope: true, features: .init(strength: false, nutrition: .off)))
    _ = try f.router.recordAction(.refresh, grant: old, now: now)
    _ = try f.router.updateConfig(.init(ballastMCPScope: false))
    await #expect(throws: TrainingError.self) { try await f.phone().prepareBridgeGrants(now: now) }
    #expect(try f.router.trainingCalendar() == calendar)
    try await owner.prepareBridgeGrants(now: now)
    let prepared = try f.router.trainingCalendar()
    #expect(prepared.ownerID == calendar.ownerID && prepared.revision == calendar.revision)
    #expect(prepared.agentGrants?.count == 1)
    #expect(f.router.agentGrant(agentID: "coach", now: now) == nil)
    try await owner.prepareBridgeGrants(now: now)
    #expect(try f.router.trainingCalendar() == prepared)
    _ = try f.router.updateConfig(.init(ballastMCPScope: true, features: .bridge))
    let retained = try #require(f.router.agentGrant(agentID: "coach", now: now))
    #expect(retained.id == old.id && retained.expiresAt == expiry)
    #expect(retained.capabilities == AgentCapability.bridge.subtracting([.nutritionRead, .workoutsRead]))
    #expect(try f.router.recentActivity(for: retained).map(\.action) == [.refresh])
    #expect(f.router.agentGrant(agentID: "coach", now: expiry) == nil)
    // The Mac can see the new config before the narrowed calendar has arrived.
    try f.router.persist(calendar)
    #expect(f.router.agentGrant(agentID: "coach", now: now) == nil)
}

@Test func migratedAllSportReadersKeepRecordedStrengthWithoutGettingDietaryTotals() async throws {
    let f = DelegatedTraining()
    defer { f.cleanup() }
    let phone = f.phone()
    _ = try f.router.updateConfig(.init(ballastMCPScope: true, features: .init(nutrition: .off)))
    try await phone.setAgentGrant(agentID: "coach", grant: .init(agentID: "coach", capabilities: [.workoutsRead, .nutritionRead]))
    try await phone.prepareBridgeGrants()
    _ = try f.router.updateConfig(.init(features: .bridge))
    #expect(f.router.agentGrant(agentID: "coach")?.capabilities == [.workoutsRead])
}

@Test func lateCalendarRecoversOnlyTheOriginalGrantAndCannotReplayARevocation() async throws {
    let f = DelegatedTraining()
    defer { f.cleanup() }
    let owner = UUID()
    let phone = WorkoutInboxProcessor(store: f.store, scheduler: OfflineScheduler(), deviceID: owner)
    _ = try f.router.updateConfig(.init(ballastMCPScope: true, features: .init(strength: false)))
    try await phone.prepareBridgeGrants()
    _ = try f.router.updateConfig(.init(features: .bridge))
    _ = try f.router.updateConfig(.init(features: .bridge, sleepGoalHours: 8))
    let old = AgentGrant(agentID: "coach", capabilities: Set(AgentCapability.allCases))
    var late = TrainingCalendar()
    late.ownerID = owner
    late.agentGrants = [old.agentID: old]
    try f.router.persist(late)
    #expect(f.router.agentGrant(agentID: old.agentID) == nil)
    try await phone.prepareBridgeGrants()
    let retained = try #require(f.router.agentGrant(agentID: old.agentID))
    #expect(retained.id == old.id)
    #expect(retained.capabilities == AgentCapability.bridge.subtracting([.nutritionRead, .workoutsRead]))
    let updated = try await phone.setAgentGrant(agentID: old.agentID, grant: .init(
        agentID: old.agentID, capabilities: [.nutritionRead, .workoutsRead]))
    try await phone.prepareBridgeGrants()
    #expect(f.router.agentGrant(agentID: old.agentID) == updated)
    try await phone.setAgentGrant(agentID: old.agentID, grant: nil)
    try f.router.persist(late)
    try await phone.prepareBridgeGrants()
    #expect(f.router.agentGrant(agentID: old.agentID) == nil)
}

@Test func backgroundProcessingMigratesALateCalendarBeforeDecidingAQueuedRequest() async throws {
    let f = DelegatedTraining()
    defer { f.cleanup() }
    let owner = UUID()
    let phone = WorkoutInboxProcessor(store: f.store, scheduler: OfflineScheduler(), deviceID: owner)
    _ = try f.router.updateConfig(.init(ballastMCPScope: true, features: .init(strength: false)))
    var late = TrainingCalendar()
    late.ownerID = owner
    late.agentGrants = [f.draft.agentID: f.draft]
    try f.router.persist(late)
    let batch = f.create
    try await f.queue(batch, as: f.draft)
    _ = try f.router.updateConfig(.init(features: .bridge))
    _ = try await phone.processInbox()
    let calendar = try f.router.trainingCalendar()
    #expect(calendar.receipts.first { $0.id == batch.id }?.status == "accepted")
    #expect(calendar.programs == [f.program])
}

@Test func missingPriorSourcesNeverImplyHealthAccessOrRestrictNewGrants() async throws {
    let f = DelegatedTraining()
    defer { f.cleanup() }
    let owner = UUID()
    let phone = WorkoutInboxProcessor(store: f.store, scheduler: OfflineScheduler(), deviceID: owner)
    _ = try f.router.updateConfig(.init(ballastMCPScope: true, features: .bridge))
    let old = AgentGrant(agentID: "old", capabilities: AgentCapability.bridge)
    var new = AgentGrant(agentID: "new", capabilities: [.workoutsRead, .nutritionRead])
    new.bridgePrepared = true
    var calendar = TrainingCalendar()
    calendar.ownerID = owner
    calendar.agentGrants = [old.agentID: old, new.agentID: new]
    try f.router.persist(calendar)
    try await phone.prepareBridgeGrants()
    #expect(f.router.agentGrant(agentID: old.agentID)?.capabilities == [.settingsRead, .privateAccess])
    #expect(f.router.agentGrant(agentID: new.agentID) == new)
    let first = try f.router.calendarData()
    let config = try f.router.getConfig()
    try await phone.prepareBridgeGrants(now: .now.addingTimeInterval(120))
    #expect(try f.router.calendarData() == first)
    #expect(try f.router.getConfig() == config)
}

@Test func watchDeliveryKeepsThePriorOptOutUntilExplicitlyChanged() throws {
    let f = DelegatedTraining()
    defer { f.cleanup() }
    _ = try f.router.updateConfig(.init(features: .init(running: false)))
    _ = try f.router.updateConfig(.init(features: .bridge))
    #expect(try f.router.getConfig().watchDeliveryEnabled == false)
    _ = try f.router.updateConfig(.init(watchDeliveryEnabled: true))
    _ = try f.router.updateConfig(.init(features: .bridge))
    #expect(try f.router.getConfig().watchDeliveryEnabled == true)
    let fresh = BallastConfig()
    #expect(fresh.applying(.init(features: .bridge)).watchDeliveryEnabled == nil)
    let runner = fresh.applying(.init(features: .init(running: true)))
    #expect(runner.applying(.init(features: .bridge)).watchDeliveryEnabled == nil)
}

@Test func anOwnedCalendarWithNoGrantsCannotBeReplacedByOlderPermissions() async throws {
    let f = DelegatedTraining()
    defer { f.cleanup() }
    let phone = f.phone()
    _ = try f.router.updateConfig(.init(ballastMCPScope: true, features: .init()))
    try await phone.claimCalendar()
    try await phone.prepareBridgeGrants()
    _ = try f.router.updateConfig(.init(features: .bridge))
    var stale = try f.router.trainingCalendar()
    stale.agentGrants = [f.draft.agentID: f.draft]
    try f.router.persist(stale)
    try await phone.prepareBridgeGrants()
    #expect(f.router.agentGrant(agentID: f.draft.agentID) == nil)
}

@Test func freshGrantChangesAndTransferClosePendingMigrationBeforeLegacyArrival() async throws {
    for transfer in [false, true] {
        let f = DelegatedTraining()
        defer { f.cleanup() }
        let phone = f.phone()
        _ = try f.router.updateConfig(.init(ballastMCPScope: true, features: .init()))
        try await phone.prepareBridgeGrants()
        _ = try f.router.updateConfig(.init(features: .bridge))
        if transfer {
            try await phone.claimCalendar()
        } else {
            try await phone.setAgentGrant(agentID: f.draft.agentID, grant: f.draft)
            try await phone.setAgentGrant(agentID: f.draft.agentID, grant: nil)
        }
        var stale = try f.router.trainingCalendar()
        stale.agentGrants = [f.draft.agentID: f.draft]
        try f.router.persist(stale)
        _ = try await phone.processInbox()
        #expect(f.router.agentGrant(agentID: f.draft.agentID) == nil)
    }
}
