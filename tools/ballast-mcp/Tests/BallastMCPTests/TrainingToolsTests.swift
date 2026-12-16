// TrainingToolsTests — Exercise the same JSON-RPC envelopes external agents send.
// INVARIANT: A preview cannot schedule anything. Applying only queues a reviewable change.
// WHY: A retry after reconnect must preserve the same session IDs and the original receipt.

import Foundation
import Synchronization
import Testing
import WorkoutKit
import BulkheadHealth
@testable import BallastMCPCore

private func invoke(
    _ server: BallastMCPServer,
    _ tool: String,
    _ arguments: String = "{}",
    fails: Bool = false
) async throws -> [String: JSONValue] {
    let request = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"\#(tool)","arguments":\#(arguments)}}"#
    let data = try #require(await server.handleJSONData(Data(request.utf8)))
    let response = try JSONDecoder().decode(MCPResponse.self, from: data)
    if fails, response.error == MCPErrorObject(code: -32602, message: "Tool unavailable") { return [:] }
    let result = try #require(response.result?.objectValue, "\(String(describing: response.error))")
    let output = try #require(result["structuredContent"]?.objectValue)
    #expect(result["isError"] == .bool(fails), "\(output)")
    let text = try #require(result["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)
    let parsed = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    #expect(parsed == .object(output))
    if fails {
        #expect(output["error"]?.objectValue?["code"]?.stringValue != nil)
        #expect(output["error"]?.objectValue?["field"]?.stringValue != nil)
    }
    return output
}

@Test func trainingSchemasKeepOneBoundedBatchAndAHandleOnlyApply() throws {
    let names = ["read_training", "preview_training_change", "apply_training_change"]
    let tools = ToolSchemas.training
    #expect(Set(names) == ToolSchemas.trainingNames)
    #expect(try JSONEncoder().encode(tools).count < 8_000)
    for name in names {
        let tool = try #require(tools.first { $0.objectValue?["name"] == .string(name) }?.objectValue)
        #expect(tool["annotations"]?.objectValue?["readOnlyHint"] == .bool(name != "apply_training_change"))
        let fields = try #require(tool["inputSchema"]?.objectValue?["properties"]?.objectValue)
        if name == "preview_training_change" {
            let actions = try #require(fields["actions"]?.objectValue)
            #expect(actions["maxItems"] == .int(512))
            #expect(actions["items"] != nil)
        } else if name == "apply_training_change" {
            #expect(fields == ["draft_id": ToolSchemas.uuid])
        }
    }
}

private func draftArgument(_ preview: ToolFields) throws -> String {
    let id = try #require(preview["draft_id"]?.stringValue)
    return #"{"draft_id":"\#(id)"}"#
}

@Test func mixedProgramPreviewIsPureAndSubmitSurvivesReconnect() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let phone = try await grantAccess(store)
    let server = BallastMCPServer(store: store)
    let changeID = UUID().uuidString
    let programID = UUID().uuidString
    let start = BulkheadHealthCodec.dayString(from: Date().addingTimeInterval(86400))
    let body = """
    "change_id":"\(changeID)","base_revision":0,"actions":[
        {"kind":"program","program":{"id":"\(programID)","name":"Hybrid","start_day":"\(start)","time_zone":"UTC","weeks":8}},
        {"kind":"put","repeat_weeks":8,"slot":{"id":"\(UUID().uuidString)","program_id":"\(programID)","title":"Track","day":"\(start)","time":"08:00","time_zone":"UTC","kind":"custom","blocks":[{"iterations":6,"work":{"goal_kind":"distanceMeters","goal_value":400},"recovery":{"goal_kind":"timeSeconds","goal_value":90}}]}},
        {"kind":"put","repeat_weeks":8,"slot":{"id":"\(UUID().uuidString)","program_id":"\(programID)","title":"Ride","day":"\(start)","time":"18:00","time_zone":"UTC","activity":"cycling","goal":{"goal_kind":"timeSeconds","goal_value":1200}}}
    ]
    """
    let context = try await invoke(server, "read_training")
    #expect(context["revision"] == .int(0))
    let preview = try await invoke(server, "preview_training_change", "{\(body)}")
    let digest = try #require(preview["digest"]?.stringValue)
    #expect(preview["created"] == .int(16))
    #expect(preview["affected_ids"]?.arrayValue?.count == 16)
    #expect(preview["requires_approval"] == .bool(false))
    let before = try await invoke(server, "read_training", #"{"view":"program"}"#)
    #expect(before["sessions"] == .array([]))
    let wrong = "{\(body),\"digest\":\"\(String(repeating: "0", count: 64))\"}"
    _ = try await invoke(server, "apply_training_change", wrong, fails: true)
    let submit = try draftArgument(preview)
    let competing = try await invoke(server, "preview_training_change",
        "{\(body.replacingOccurrences(of: changeID, with: UUID().uuidString))}")
    let receipt = try await invoke(server, "apply_training_change", submit)
    #expect(receipt["status"] == .string("queued"))
    let queued = try await invoke(server, "read_training", #"{"view":"pending","status":"pending"}"#)
    let ids = try #require(queued["workouts"]?.arrayValue).compactMap { $0.objectValue?["id"]?.stringValue }
    #expect(ids.count == 16)
    #expect(Set(ids) == Set(preview["affected_ids"]?.arrayValue?.compactMap(\.stringValue) ?? []))
    let duplicate = try await invoke(server, "apply_training_change", draftArgument(competing), fails: true)
    #expect(duplicate["error"]?.objectValue?["code"] == .string("conflict"))
    #expect(try BallastCommandRouter(store: store).trainingReviewMailbox().requests.isEmpty)
    #expect(receipt["digest"] == .string(digest))
    let replay = try await invoke(server, "apply_training_change", submit)
    #expect(receipt == replay)
    let restarted = BallastMCPServer(store: store)
    _ = try await invoke(restarted, "apply_training_change", submit, fails: true)
    let lookup = try await invoke(restarted, "read_training", #"{"view":"program","change_id":"\#(changeID)"}"#)
    #expect(lookup["receipt"] == .object(receipt))
    #expect(lookup["sessions"] == .array([]))
    #expect(try store.loadPlannedWorkouts().isEmpty)
    _ = try await phone.processInbox()
    let query = #"{"view":"program","program_id":"\#(programID)","from_day":"\#(start)","through_day":"\#(start)","detail":true,"limit":1}"#
    let page = try await invoke(server, "read_training", query)
    #expect(page["total"] == .int(2))
    #expect(page["next_offset"] == .int(1))
    let first = try #require(page["sessions"]?.arrayValue?.first?.objectValue)
    #expect(first["program_id"] == .string(programID))
    #expect(first["slot"]?.objectValue?["blocks"]?.arrayValue?.count == 1)
    let second = try await invoke(server, "read_training", #"{"view":"program","limit":1,"offset":1,"detail":true}"#)
    let ride = try #require(second["sessions"]?.arrayValue?.first?.objectValue)
    #expect(ride["slot"]?.objectValue?["activity"] == .string("cycling"))
    #expect(ride["slot"]?.objectValue?["exercises"] == nil)
    let accepted = try await invoke(server, "apply_training_change", submit)
    #expect(accepted["status"] == .string("accepted"))
    #expect(accepted["revision"] == .int(1))
    let status = try await invoke(server, "read_training", #"{"view":"program","change_id":"\#(changeID)"}"#)
    #expect(status["receipt"] == .object(accepted))
    #expect(status["sessions"] == .array([]))
    let summary = try await invoke(server, "read_training", #"{"view":"program"}"#)
    let details = try await invoke(server, "read_training", #"{"view":"program","detail":true}"#)
    #expect(summary["total"] == .int(16))
    #expect(summary["sessions"]?.arrayValue?.first?.objectValue?["slot"] == nil)
    let bytes = try JSONEncoder().encode(summary).count
    let detailBytes = try JSONEncoder().encode(details).count
    #expect(bytes < detailBytes)
    let firstID = try #require(first["id"]?.stringValue)
    let only = try await invoke(server, "read_training", #"{"view":"program","session_id":"\#(firstID)"}"#)
    #expect(only["sessions"] == .array([.object(first)]))
    let interval = try #require(first["slot"]?.objectValue?["blocks"]?.arrayValue?.first?.objectValue)
    #expect(interval["work"]?.objectValue?["goal_kind"] == .string("distanceMeters"))
    #expect(interval["recovery"]?.objectValue?["goal_value"] == .int(90))
    try await grantAccess(store, agentID: "other")
    let other = BallastMCPServer(store: store, agentID: "other")
    _ = try await invoke(other, "read_training", #"{"view":"program","change_id":"\#(changeID)"}"#, fails: true)
}

@Test func unsupportedOrAmbiguousRequestsFailBeforeQueueing() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    try await grantAccess(store)
    let server = BallastMCPServer(store: store)
    let prefix = #""change_id":"\#(UUID().uuidString)","base_revision":0"#
    for action in [
        #"{"kind":"unlock","id":"\#(UUID().uuidString)"}"#,
        #"{"kind":"move","id":"\#(UUID().uuidString)","day":"2027-02-30"}"#,
        #"{"kind":"put","slot":{"id":"\#(UUID().uuidString)","day":"2027-02-01","time_zone":"UTC","title":"Run","ignored":true}}"#,
        #"{"kind":"put","slot":{"day":"2027-02-01","time_zone":"UTC","title":"Run"}}"#
    ] {
        _ = try await invoke(server, "preview_training_change", "{\(prefix),\"actions\":[\(action)]}", fails: true)
    }
    for query in [#"{"view":"program","from_day":"2027-02-30"}"#, #"{"view":"program","from_day":"2027-05-02","through_day":"2027-05-01"}"#,
                  #"{"agent_id":"other"}"#, #"{"view":"context","limit":2}"#, #"{"view":"pending","offset":0}"#,
                  #"{"view":"status"}"#, #"{"view":"program","status":"pending"}"#] {
        _ = try await invoke(server, "read_training", query, fails: true)
    }
}

@Test func trainingIdentityAndPermissionStayOutsideToolArguments() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    try await grantAccess(store, agentID: "planner")
    let server = BallastMCPServer(store: store, agentID: "planner")
    let context = try await invoke(server, "read_training")
    #expect(context["agent_id"] == .string("planner"))
    _ = try await invoke(server, "set_ballast_config", #"{"ballast_mcp_scope":true}"#, fails: true)
    _ = try await invoke(server, "set_ballast_config", #"{"training_grant":{}}"#, fails: true)
    _ = try BallastCommandRouter(store: store).updateConfig(BallastConfigPatch(ballastMCPScope: false))
    _ = try await invoke(server, "set_ballast_config", #"{"ballast_mcp_scope":true}"#, fails: true)
    _ = try await invoke(server, "read_training", fails: true)
    #expect(try store.loadConfig()?.scopes.ballastMCP == false)
}

@Test func programMetadataCanBePreviewedWithoutCreatingSessions() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    try await grantAccess(store)
    let server = BallastMCPServer(store: store)
    let body = """
    {"change_id":"\(UUID().uuidString)","base_revision":0,"actions":[
        {"kind":"program","program":{"id":"\(UUID().uuidString)","name":"Base","start_day":"\(BulkheadHealthCodec.dayString(from: Date()))","time_zone":"UTC","weeks":4}}
    ]}
    """
    let preview = try await invoke(server, "preview_training_change", body)
    #expect(preview["watch_changes"] == .int(0))
    #expect(preview["digest"]?.stringValue?.isEmpty == false)
    let calendar = try await invoke(server, "read_training", #"{"view":"program"}"#)
    #expect(calendar["programs"] == .array([]))
}

@discardableResult
func grantAccess(_ store: any HealthContainerStore, agentID: String = "local",
                 capabilities: Set<AgentCapability> = AgentCapability.bridge) async throws -> WorkoutInboxProcessor {
    _ = try BallastCommandRouter(store: store).updateConfig(.init(ballastMCPScope: true))
    let device = try BallastCommandRouter(store: store).trainingCalendar().ownerID ?? UUID()
    let phone = WorkoutInboxProcessor(store: store, scheduler: OfflineWatch(), deviceID: device)
    try await phone.setAgentGrant(agentID: agentID, grant: AgentGrant(agentID: agentID, capabilities: capabilities))
    return phone
}

private struct OfflineWatch: WatchWorkoutScheduling {
    let capacity = 0
    func isSupported() -> Bool { false }
    func authorizationState() async -> WatchSchedulerAuthState { .unsupported }
    func requestAuthorization() async -> WatchSchedulerAuthState { .unsupported }
    func scheduledPlans() async -> [ScheduledWatchPlanSummary] { [] }
    func remove(_ planned: PlannedWatchWorkout) async throws { Issue.record("Unexpected removal") }
    func schedule(_ planned: PlannedWatchWorkout) async throws -> WorkoutPlan {
        Issue.record("Unexpected schedule")
        return try WorkoutPlanBuilder.buildWorkoutPlan(from: planned)
    }
}

@Test func privateHTTPOnlyReturnsTheCallersDecision() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let router = BallastCommandRouter(store: store)
    let phone = WorkoutInboxProcessor(store: store, scheduler: OfflineWatch(), deviceID: UUID())
    let a = BallastMCPServer(store: store, agentID: "first")
    let b = BallastMCPServer(store: store, agentID: "second")
    _ = try router.updateConfig(.init(ballastMCPScope: true, requireAgentApprovalScope: true))
    let tool = "read_training"
    func proposed(_ agent: String) async throws -> TrainingReceipt {
        let program = TrainingProgram(name: "Private title", startDay: "2027-03-08", timeZone: "UTC", weeks: 1)
        let batch = TrainingBatch(id: UUID(), baseRevision: 0, actions: [.program(program)])
        let draft = AgentGrant(agentID: agent, capabilities: [.privateAccess, .trainingRead, .trainingWrite])
        let issued = try await phone.setAgentGrant(agentID: agent, grant: draft)
        let grant = try #require(issued)
        let preview = try router.trainingPreview(batch, agentID: agent, grantID: grant.id)
        return try await router.submitTraining(batch, digest: preview.digest, agentID: agent, grantID: grant.id)
    }
    func send(_ server: BallastMCPServer, _ params: String? = nil) async throws -> MCPResponse {
        let method = params == nil ? "tools/list" : "tools/call"
        let body = #"{"jsonrpc":"2.0","id":3,"method":"\#(method)","params":\#(params ?? "{}")}"#
        let request = try JSONDecoder().decode(MCPRequest.self, from: Data(body.utf8))
        return try #require(await server.handlePrivate(request))
    }
    func lookup(_ id: UUID) -> String {
        #"{"name":"read_training","arguments":{"view":"status","change_id":"\#(id)"}}"#
    }
    func names(_ server: BallastMCPServer) async throws -> [String] {
        let tools = try #require(try await send(server).result?.objectValue?["tools"]?.arrayValue)
        return try tools.map { try #require($0.objectValue?["name"]?.stringValue) }
    }
    func status(_ server: BallastMCPServer, _ id: UUID, _ value: String) async throws {
        let result = try #require(try await send(server, lookup(id)).result?.objectValue)
        let object = JSONValue.object(["status": .string(value)])
        #expect(result["structuredContent"] == object)
        let text = try #require(result["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)
        #expect(try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) == object)
    }
    #expect(try await names(a).isEmpty)
    let first = try await proposed("first")
    #expect(try await names(a).contains(tool))
    #expect(try await names(b).isEmpty)
    #expect(try await send(b, lookup(first.id)).error != nil)
    try await status(a, first.id, "queued")
    let second = try await proposed("second")
    let unknown = try await send(a, lookup(UUID()))
    #expect(unknown.result?.objectValue?["isError"] == .bool(true))
    #expect(try await send(a, lookup(second.id)) == unknown)
    #expect(try await send(a, #"{"name":"read_training","arguments":{"view":"status","agent_id":"second","change_id":"\#(second.id)"}}"#).result?.objectValue?["isError"] == .bool(true))
    for name in ["get_strength_context", "read_health", "set_ballast_config"] {
        #expect(try await send(a, #"{"name":"\#(name)","arguments":{}}"#).error != nil)
    }
    try await phone.review(second.id, digest: second.digest, approve: false)
    try await phone.review(first.id, digest: first.digest, approve: true)
    try await status(a, first.id, "accepted")
    try await status(b, second.id, "rejected")
    #expect(try await send(a, lookup(second.id)) == unknown)
    try await phone.setAgentGrant(agentID: "first", grant: nil)
    #expect(try await names(a).isEmpty)
    #expect(try await send(a, lookup(first.id)).error != nil)
    try await status(b, second.id, "rejected")
    _ = try router.updateConfig(.init(ballastMCPScope: false))
    #expect(try await names(b).isEmpty)
    #expect(try await send(b, lookup(second.id)).error != nil)
}

@Test func editedProposalReturnsSchemaValidReceiptAndPinnedTargets() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let router = BallastCommandRouter(store: store)
    let phone = try await grantAccess(store)
    let server = BallastMCPServer(store: store)
    let change = UUID(), slotID = UUID()
    let body = """
    "change_id":"\(change)","base_revision":0,"actions":[{"kind":"put","slot":{"id":"\(slotID)","title":"Easy","day":"2027-03-10","time_zone":"UTC","goal":{"goal_kind":"timeSeconds","goal_value":1200}}}]
    """
    let preview = try await invoke(server, "preview_training_change", "{\(body)}")
    let digest = try #require(preview["digest"]?.stringValue)
    let args = try draftArgument(preview)
    _ = try await invoke(server, "apply_training_change", args)
    let request = try #require(router.trainingRequests().first)
    let calendar = try router.trainingCalendar()
    var draft = try TrainingProposal(request, in: calendar)
    var run = try #require(draft.proposed[slotID])
    run.goal = .init(goalKind: .timeSeconds, goalValue: 1500)
    try draft.replaceTarget(run, in: calendar)
    try await phone.approve(draft)
    let receipt = try await invoke(server, "apply_training_change", args)
    #expect(receipt["status"] == .string("revised"))
    let status = try await invoke(server, "read_training", #"{"view":"status","change_id":"\#(change)"}"#)
    #expect(status == ["status": .string("revised")])
    #expect(receipt["digest"] == .string(digest))
    #expect(receipt["applied_digest"]?.stringValue != nil && receipt["applied_digest"] != receipt["digest"])
    let readback = try await invoke(server, "read_training", #"{"view":"program","detail":true}"#)
    let item = try #require(readback["sessions"]?.arrayValue?.first?.objectValue)
    #expect(item["pinned"] == .bool(true))
    #expect(item["slot"]?.objectValue?["goal"]?.objectValue?["goal_value"] == .int(1500))
}

private func trainingChange(_ action: String, revision: Int = 0, change: UUID = UUID()) -> String {
    #"{"change_id":"\#(change)","base_revision":\#(revision),"actions":[\#(action)]}"#
}

private func trainingRun(_ slot: UUID) -> String {
    let day = BulkheadHealthCodec.dayString(from: Date().addingTimeInterval(86400))
    return #"{"kind":"put","slot":{"id":"\#(slot)","title":"Steady","day":"\#(day)","time":"08:00","time_zone":"UTC","goal":{"goal_kind":"timeSeconds","goal_value":1200}}}"#
}

@Test func trainingSingleSessionRetriesMoveAndCancellationNeverResurrect() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let phone = try await grantAccess(store)
    let router = BallastCommandRouter(store: store)
    let server = BallastMCPServer(store: store)
    let id = UUID()
    let put = trainingChange(trainingRun(id))
    let prepared = try await invoke(server, "preview_training_change", put)
    #expect(try await invoke(server, "preview_training_change", put) == prepared)
    let initial = try draftArgument(prepared)
    #expect(try router.trainingRequests().isEmpty)
    let proposal = try await invoke(server, "apply_training_change", initial)
    #expect(proposal["status"] == .string("queued"))
    let pending = try await invoke(server, "read_training", #"{"view":"pending","status":"pending"}"#)
    #expect(pending["workouts"]?.arrayValue?.first?.objectValue?["id"] == .string(id.uuidString))
    _ = try await phone.processInbox()
    let cancel = #"{"kind":"cancel","id":"\#(id)"}"#
    _ = try await invoke(server, "preview_training_change", trainingChange(cancel), fails: true)
    let old = try await invoke(server, "preview_training_change", trainingChange(cancel, revision: 1))
    let day = BulkheadHealthCodec.dayString(from: Date().addingTimeInterval(2 * 86400))
    let move = #"{"kind":"move","id":"\#(id)","day":"\#(day)","time":"09:00"}"#
    let moved = try await invoke(server, "preview_training_change", trainingChange(move, revision: 1))
    _ = try await invoke(server, "apply_training_change", draftArgument(moved))
    let queuedMove = try await invoke(server, "read_training", #"{"view":"pending","status":"pending"}"#)
    let change = try #require(queuedMove["changes"]?.arrayValue?.first?.objectValue)
    #expect(change["kind"] == .string("move"))
    #expect(change["session_id"] == .string(id.uuidString))
    #expect(change["day"] == .string(day))
    #expect(try router.trainingCalendar().entries.first?.slot.day != day)
    _ = try await phone.processInbox()
    let stale = try await invoke(server, "apply_training_change", draftArgument(old), fails: true)
    #expect(stale["error"]?.objectValue?["code"] == .string("conflict"))
    #expect(try router.trainingCalendar().entries.first?.slot.day == day)
    let fresh = try await invoke(server, "preview_training_change", trainingChange(cancel, revision: 2))
    _ = try await invoke(server, "apply_training_change", draftArgument(fresh))
    let queuedCancel = try await invoke(server, "read_training", #"{"view":"pending"}"#)
    #expect(queuedCancel["changes"]?.arrayValue?.first?.objectValue?["kind"] == .string("cancel"))
    _ = try await phone.processInbox()
    let prior = try await invoke(server, "apply_training_change", initial)
    #expect(prior["revision"] == .int(1))
    let calendar = try await invoke(server, "read_training", #"{"view":"program"}"#)
    #expect(calendar["revision"] == .int(3))
    #expect(calendar["sessions"]?.arrayValue?.first?.objectValue?["status"] == .string("cancelled"))
    #expect(try router.pendingTraining(agentID: "local").isEmpty)
}

@Test func trainingDraftCannotBeModifiedTransferredOrUsedAfterRevocation() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let phone = try await grantAccess(store)
    try await grantAccess(store, agentID: "other")
    let active = Mutex(true)
    let drafts = TrainingDrafts { active.withLock { $0 } }
    let server = BallastMCPServer(store: store, drafts: drafts)
    let other = BallastMCPServer(store: store, agentID: "other", drafts: drafts)
    let change = UUID()
    let body = trainingChange(trainingRun(UUID()), change: change)
    let preview = try await invoke(server, "preview_training_change", body)
    let apply = try draftArgument(preview)
    _ = try await invoke(server, "preview_training_change", trainingChange(trainingRun(UUID()), change: change), fails: true)
    _ = try await invoke(server, "apply_training_change", String(apply.dropLast()) + #","actions":[]}"#, fails: true)
    _ = try await invoke(other, "apply_training_change", apply, fails: true)
    active.withLock { $0 = false }
    _ = try await invoke(server, "apply_training_change", apply, fails: true)
    active.withLock { $0 = true }
    try await phone.setAgentGrant(agentID: "local", grant: nil)
    try await grantAccess(store)
    _ = try await invoke(server, "apply_training_change", apply, fails: true)
    #expect(try BallastCommandRouter(store: store).trainingRequests().isEmpty)
}

@Test func trainingDraftsExpireAndEvictWithoutWrites() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    try await grantAccess(store)
    let router = BallastCommandRouter(store: store)
    let grant = try #require(router.agentGrant(agentID: "local"))
    let drafts = TrainingDrafts()
    let start = ContinuousClock.now
    func save() async throws -> UUID {
        let batch = TrainingBatch(id: UUID(), baseRevision: 0, actions: [.put(TrainingSlot(day: "2028-01-10", title: "Easy"))])
        let preview = try router.trainingPreview(batch, agentID: grant.agentID, grantID: grant.id)
        return try await drafts.save(batch, digest: preview.digest, grant: grant, now: start)
    }
    let first = try await save()
    for _ in 1...16 { _ = try await save() }
    await #expect(throws: ToolIssue.self) { try await drafts.submit(first, grant: grant, router: router) }
    let fresh = try await save()
    await #expect(throws: ToolIssue.self) {
        try await drafts.submit(fresh, grant: grant, router: router, now: start + .seconds(600))
    }
    #expect(try router.trainingRequests().isEmpty)
}
