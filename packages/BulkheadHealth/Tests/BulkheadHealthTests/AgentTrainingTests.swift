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
    let draft = TelegraphGrant(agentID: "coach", capabilities: [.trainingRead, .trainingWrite, .privateAccess])
    let program = TrainingProgram(name: "Mixed block", startDay: "2027-03-08", timeZone: "UTC", weeks: 2)
    var create: TrainingBatch { TrainingBatch(id: UUID(), baseRevision: 0, actions: [.program(program)]) }

    @discardableResult
    func queue(_ batch: TrainingBatch, as grant: TelegraphGrant) async throws -> TrainingPreview {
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
    let grant = try #require(f.router.telegraphGrant(agentID: "coach"))
    let slot = TrainingSlot(programID: f.program.id, day: f.program.startDay, timeZone: "UTC", title: "Lift",
                            activity: "strength_training", exercises: [StrengthExercise(name: "Row")])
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
    let original = try #require(f.router.telegraphGrant(agentID: "coach"))
    let batch = f.create
    let old = try await f.queue(batch, as: original)
    #expect(throws: TrainingError.self) { try f.router.trainingPreview(batch, agentID: "other", grantID: original.id) }
    try await owner.setAgentGrant(agentID: "coach", grant: nil)
    try await owner.setAgentGrant(agentID: "coach", grant: f.draft)
    let replacement = try #require(f.router.telegraphGrant(agentID: "coach"))
    #expect(replacement.id != original.id)
    #expect(try f.router.trainingRequests().count == 1)
    #expect(try f.router.trainingCalendar().revision == 0)
    #expect(try f.router.trainingPreview(batch, agentID: "coach").requiresApproval)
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
    let draft = TelegraphGrant(agentID: "coach", capabilities: f.draft.capabilities, expiresAt: expiry)
    try await owner.setStatusAccess(agentID: "coach", allowed: true)
    try await owner.setAgentGrant(agentID: "coach", grant: draft)
    #expect(!f.router.canReadChangeStatus(agentID: "coach"))
    let grant = try #require(f.router.telegraphGrant(agentID: "coach"))
    #expect(f.router.telegraphGrant(agentID: "Coach") == nil)
    #expect(f.router.telegraphGrant(agentID: "coach", now: expiry) == nil)
    await #expect(throws: TrainingError.self) { try await other.setAgentGrant(agentID: "coach", grant: nil) }
    await #expect(throws: TrainingError.self) { try await owner.setStatusAccess(agentID: "coach", allowed: true) }
    let batch = f.create
    try await f.queue(batch, as: grant)
    _ = try await owner.processInbox(now: expiry)
    #expect(try f.router.trainingReceipt(id: batch.id, agentID: "coach")?.status == "rejected")
    try await owner.setAgentGrant(agentID: "coach", grant: f.draft)
    try await owner.setAgentGrant(agentID: "reader", grant: .init(agentID: "reader", capabilities: [.trainingRead]))
    let reader = try #require(f.router.telegraphGrant(agentID: "reader"))
    #expect(throws: TrainingError.self) { try f.router.trainingPreview(f.create, agentID: "reader", grantID: reader.id) }
    try await other.claimCalendar()
    #expect(try f.router.trainingCalendar().agentGrants == nil)
    #expect(f.router.telegraphGrant(agentID: "coach") == nil)
    #expect(f.router.telegraphGrant(agentID: "reader") == nil)
}

@Test func malformedGrantOrMissingConfigCannotEnableAutomation() async throws {
    let f = DelegatedTraining()
    defer { f.cleanup() }
    let phone = f.phone()
    await #expect(throws: TrainingError.self) { try await phone.setAgentGrant(agentID: "other", grant: f.draft) }
    let invalidSets: [Set<TelegraphCapability>] = [[], [.privateAccess], [.trainingWrite], [.settingsWrite]]
    for capabilities in invalidSets {
        let invalid = TelegraphGrant(agentID: "coach", capabilities: capabilities)
        await #expect(throws: TrainingError.self) { try await phone.setAgentGrant(agentID: "coach", grant: invalid) }
    }
    try await phone.setAgentGrant(agentID: "coach", grant: f.draft)
    let grant = try #require(f.router.telegraphGrant(agentID: "coach"))
    let batch = f.create
    try await f.queue(batch, as: grant)
    _ = try f.router.updateConfig(.init(telegraphMCPScope: false))
    #expect(f.router.telegraphGrant(agentID: "coach") == nil)
    try FileManager.default.removeItem(at: f.directory.appendingPathComponent("config/ballast-config.json"))
    #expect(f.router.telegraphGrant(agentID: "coach") == nil)
    #expect(throws: TrainingError.self) { try f.router.trainingPreview(batch, agentID: "coach", grantID: grant.id) }
    _ = try await phone.processInbox()
    #expect(try f.router.trainingCalendar().receipts.first?.status == "rejected")
}

@Test func newPermissionsReplaceProgrammeAccessWithoutPromotingPendingProposals() async throws {
    let f = DelegatedTraining()
    defer { f.cleanup() }
    let phone = f.phone()
    try await phone.save([.program(f.program)], baseRevision: 0)
    let old = TrainingGrant(agentID: "coach", programID: f.program.id, throughDay: "2027-03-20", actions: ["put"])
    try await phone.setGrant(old)
    let batch = TrainingBatch(id: UUID(), baseRevision: 1, actions: [.program(f.program)])
    let preview = try f.router.trainingPreview(batch, agentID: "coach")
    #expect(preview.requiresApproval)
    _ = try await f.router.submitTraining(batch, digest: preview.digest, agentID: "coach")
    try await phone.setAgentGrant(agentID: "coach", grant: f.draft)
    _ = try await phone.processInbox()
    #expect(try f.router.trainingCalendar().grant == nil)
    #expect(try f.router.trainingReceipt(id: batch.id, agentID: "coach")?.status == "queued")
    await #expect(throws: TrainingError.self) { try await phone.setGrant(old) }
    try await phone.setAgentGrant(agentID: "coach", grant: nil)
    #expect(try f.router.trainingCalendar().grant == nil)
}
