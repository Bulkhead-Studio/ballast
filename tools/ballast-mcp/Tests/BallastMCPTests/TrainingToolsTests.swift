// TrainingToolsTests — Exercise the same JSON-RPC envelopes external agents send.
// INVARIANT: A preview cannot schedule anything. Applying only queues a reviewable change.
// WHY: A retry after reconnect must preserve the same session IDs and the original receipt.

import Foundation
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

@Test func programToolsAdvertiseStructuredSchemasAndBoundedActions() throws {
    let all = BallastMCPServer.toolDefinitions()
    for name in ["get_training_context", "get_training_program", "preview_training_change", "apply_training_change"] {
        let tool = try #require(all.first { $0.objectValue?["name"] == .string(name) }?.objectValue)
        #expect(tool["outputSchema"]?.objectValue?["type"] == .string("object"))
        #expect(tool["annotations"]?.objectValue?["readOnlyHint"] == .bool(name != "apply_training_change"))
        if name.contains("change") {
            let actions = try #require(tool["inputSchema"]?.objectValue?["properties"]?.objectValue?["actions"]?.objectValue)
            #expect(actions["maxItems"] == .int(512))
            #expect(actions["items"] != nil)
        }
    }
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
        {"kind":"put","repeat_weeks":8,"slot":{"id":"\(UUID().uuidString)","program_id":"\(programID)","title":"Upper","day":"\(start)","time":"18:00","time_zone":"UTC","activity":"strength_training","exercises":[{"name":"Row","sets":3,"min_reps":8,"max_reps":10,"unit":"kg","rest_seconds":90}]}}
    ]
    """
    let context = try await invoke(server, "get_training_context")
    #expect(context["revision"] == .int(0))
    let preview = try await invoke(server, "preview_training_change", "{\(body)}")
    let digest = try #require(preview["digest"]?.stringValue)
    #expect(preview["created"] == .int(16))
    #expect(preview["affected_ids"]?.arrayValue?.count == 16)
    #expect(preview["requires_approval"] == .bool(false))
    let before = try await invoke(server, "get_training_program")
    #expect(before["sessions"] == .array([]))
    let wrong = "{\(body),\"digest\":\"\(String(repeating: "0", count: 64))\"}"
    _ = try await invoke(server, "apply_training_change", wrong, fails: true)
    let submit = "{\(body),\"digest\":\"\(digest)\"}"
    let receipt = try await invoke(server, "apply_training_change", submit)
    #expect(receipt["status"] == .string("queued"))
    #expect(try BallastCommandRouter(store: store).trainingReviewMailbox().requests.isEmpty)
    let restarted = BallastMCPServer(store: store)
    let replay = try await invoke(restarted, "apply_training_change", submit)
    #expect(receipt == replay)
    let lookup = try await invoke(restarted, "get_training_program", #"{"change_id":"\#(changeID)"}"#)
    #expect(lookup["receipt"] == .object(receipt))
    #expect(lookup["sessions"] == .array([]))
    #expect(try store.loadPlannedWorkouts().isEmpty)
    _ = try await phone.processInbox()
    let query = #"{"program_id":"\#(programID)","from_day":"\#(start)","through_day":"\#(start)","detail":true,"limit":1}"#
    let page = try await invoke(server, "get_training_program", query)
    #expect(page["total"] == .int(2))
    #expect(page["next_offset"] == .int(1))
    let first = try #require(page["sessions"]?.arrayValue?.first?.objectValue)
    #expect(first["program_id"] == .string(programID))
    #expect(first["slot"]?.objectValue?["blocks"]?.arrayValue?.count == 1)
    let second = try await invoke(server, "get_training_program", #"{"limit":1,"offset":1,"detail":true}"#)
    let lift = try #require(second["sessions"]?.arrayValue?.first?.objectValue)
    #expect(lift["slot"]?.objectValue?["exercises"]?.arrayValue?.first?.objectValue?["rest_seconds"] == .int(90))
    let accepted = try await invoke(server, "apply_training_change", submit)
    #expect(accepted["status"] == .string("accepted"))
    #expect(accepted["revision"] == .int(1))
    let status = try await invoke(server, "get_training_program", #"{"change_id":"\#(changeID)"}"#)
    #expect(status["receipt"] == .object(accepted))
    #expect(status["sessions"] == .array([]))
    let summary = try await invoke(server, "get_training_program")
    let details = try await invoke(server, "get_training_program", #"{"detail":true}"#)
    #expect(summary["total"] == .int(16))
    #expect(summary["sessions"]?.arrayValue?.first?.objectValue?["slot"] == nil)
    let bytes = try JSONEncoder().encode(summary).count
    let detailBytes = try JSONEncoder().encode(details).count
    #expect(bytes < detailBytes)
    let firstID = try #require(first["id"]?.stringValue)
    let only = try await invoke(server, "get_training_program", #"{"session_id":"\#(firstID)"}"#)
    #expect(only["sessions"] == .array([.object(first)]))
    let interval = try #require(first["slot"]?.objectValue?["blocks"]?.arrayValue?.first?.objectValue)
    #expect(interval["work"]?.objectValue?["goal_kind"] == .string("distanceMeters"))
    #expect(interval["recovery"]?.objectValue?["goal_value"] == .int(90))
    try await grantAccess(store, agentID: "other")
    let other = BallastMCPServer(store: store, agentID: "other")
    _ = try await invoke(other, "get_training_program", #"{"change_id":"\#(changeID)"}"#, fails: true)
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
    for query in [#"{"from_day":"2027-02-30"}"#, #"{"from_day":"2027-05-02","through_day":"2027-05-01"}"#, #"{"agent_id":"other"}"#] {
        _ = try await invoke(server, "get_training_program", query, fails: true)
    }
}

@Test func oneOffRetriesWithoutIDReturnTheSameRequest() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let args = #"{"kind":"singleGoal","display_name":"Easy","activity_type":"running","single_goal":{"goal_kind":"timeSeconds","goal_value":1200}}"#
    try await grantAccess(store)
    let first = try await invoke(BallastMCPServer(store: store), "schedule_watch_workout", args)
    let replay = try await invoke(BallastMCPServer(store: store), "schedule_watch_workout", args)
    #expect(first == replay)
    #expect(first["receipt"]?.objectValue?["status"] == .string("queued"))
    #expect(try store.loadPlannedWorkouts().isEmpty)
}

@Test func legacyMoveAndCancellationRequireTheObservedRevisionAndNeverResurrect() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let phone = try await grantAccess(store)
    let server = BallastMCPServer(store: store)
    let id = UUID().uuidString
    let original = #"{"id":"\#(id)","kind":"singleGoal","activity_type":"running","display_name":"Steady"}"#
    let proposed = try await invoke(server, "schedule_watch_workout", original)
    func approve(_ response: [String: JSONValue]) async throws {
        let receipt = try #require(response["receipt"]?.objectValue)
        let change = try #require(receipt["id"]?.stringValue.flatMap(UUID.init(uuidString:)))
        let digest = try #require(receipt["digest"]?.stringValue)
        try await phone.review(change, digest: digest, approve: true, now: Date())
    }
    try await approve(proposed)
    let stale = #"{"id":"\#(id)","base_revision":0,"kind":"singleGoal","activity_type":"running","display_name":"Revised"}"#
    _ = try await invoke(server, "schedule_watch_workout", stale, fails: true)
    _ = try await invoke(server, "cancel_planned_workout", #"{"id":"\#(id)","base_revision":0}"#, fails: true)
    let cancelled = try await invoke(server, "cancel_planned_workout", #"{"id":"\#(id)","base_revision":1}"#)
    try await approve(cancelled)
    let prior = try await invoke(server, "schedule_watch_workout", original)
    #expect(prior["receipt"]?.objectValue?["revision"] == .int(1))
    let calendar = try await invoke(server, "get_training_program")
    #expect(calendar["revision"] == .int(2))
    #expect(calendar["sessions"]?.arrayValue?.first?.objectValue?["status"] == .string("cancelled"))
    #expect(try BallastCommandRouter(store: store).pendingTraining(agentID: "local").isEmpty)
}

@Test func trainingIdentityAndPermissionStayOutsideToolArguments() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    try await grantAccess(store, agentID: "planner")
    let server = BallastMCPServer(store: store, agentID: "planner")
    let context = try await invoke(server, "get_training_context")
    #expect(context["agent_id"] == .string("planner"))
    _ = try await invoke(server, "set_ballast_config", #"{"ballast_mcp_scope":true}"#, fails: true)
    _ = try await invoke(server, "set_ballast_config", #"{"training_grant":{}}"#, fails: true)
    _ = try BallastCommandRouter(store: store).updateConfig(BallastConfigPatch(ballastMCPScope: false))
    _ = try await invoke(server, "set_ballast_config", #"{"ballast_mcp_scope":true}"#, fails: true)
    _ = try await invoke(server, "get_training_context", fails: true)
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
    let calendar = try await invoke(server, "get_training_program")
    #expect(calendar["programs"] == .array([]))
}

@discardableResult
func grantAccess(_ store: any HealthContainerStore, agentID: String = "local",
                 capabilities: Set<AgentCapability> = Set(AgentCapability.allCases)) async throws -> WorkoutInboxProcessor {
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
    let tool = "get_training_change_status"
    func proposed(_ agent: String) async throws -> TrainingReceipt {
        let program = TrainingProgram(name: "Private title", startDay: "2027-03-08", timeZone: "UTC", weeks: 1)
        let batch = TrainingBatch(id: UUID(), baseRevision: 0, actions: [.program(program)])
        let preview = try router.trainingPreview(batch, agentID: agent)
        return try await router.submitTraining(batch, digest: preview.digest, agentID: agent)
    }
    let first = try await proposed("first")
    let second = try await proposed("second")
    func send(_ server: BallastMCPServer, _ params: String? = nil) async throws -> MCPResponse {
        let method = params == nil ? "tools/list" : "tools/call"
        let body = #"{"jsonrpc":"2.0","id":3,"method":"\#(method)","params":\#(params ?? "{}")}"#
        let request = try JSONDecoder().decode(MCPRequest.self, from: Data(body.utf8))
        return try #require(await server.handlePrivate(request))
    }
    func lookup(_ id: UUID) -> String {
        #"{"name":"get_training_change_status","arguments":{"change_id":"\#(id)"}}"#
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
    try await phone.setStatusAccess(agentID: "first", allowed: true)
    #expect(try await names(a) == [tool])
    #expect(try await names(b).isEmpty)
    #expect(try await send(b, lookup(second.id)).error != nil)
    try await status(a, first.id, "queued")
    try await phone.setStatusAccess(agentID: "second", allowed: true)
    let unknown = try await send(a, lookup(UUID()))
    #expect(unknown.result?.objectValue?["isError"] == .bool(true))
    #expect(try await send(a, lookup(second.id)) == unknown)
    #expect(try await send(a, #"{"name":"get_training_change_status","arguments":{"agent_id":"second","change_id":"\#(second.id)"}}"#).error != nil)
    for name in ["get_training_program", "get_daily_summary", "apply_training_change", "set_ballast_config"] {
        #expect(try await send(a, #"{"name":"\#(name)","arguments":{}}"#).error != nil)
    }
    try await phone.review(second.id, digest: second.digest, approve: false)
    try await phone.review(first.id, digest: first.digest, approve: true)
    try await status(a, first.id, "accepted")
    try await status(b, second.id, "rejected")
    #expect(try await send(a, lookup(second.id)) == unknown)
    try await phone.setStatusAccess(agentID: "first", allowed: false)
    #expect(try await names(a).isEmpty)
    #expect(try await send(a, lookup(first.id)).error != nil)
    try await status(b, second.id, "rejected")
    _ = try router.updateConfig(.init(ballastMCPScope: false))
    #expect(try await names(b).isEmpty)
    #expect(try await send(b, lookup(second.id)).error != nil)
}

@Test func strengthIsScopedAndPlanningCannotSupplyResults() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let phone = try await grantAccess(store)
    let server = BallastMCPServer(store: store)
    let router = BallastCommandRouter(store: store)
    let query = #"{"query":"OHP"}"#
    let denied = try await invoke(server, "get_strength_context", query, fails: true)
    #expect(denied.isEmpty)
    _ = try router.updateConfig(.init(strengthScope: true))
    let result = try await invoke(server, "get_strength_context", query)
    #expect(result["variants"]?.arrayValue?.first?.objectValue?["id"] == .string("press.bar"))
    let id = UUID()
    let change = UUID()
    let body = """
    "change_id":"\(change)","base_revision":0,"actions":[
    {"kind":"put","slot":{"id":"\(id)","title":"Upper","day":"2027-03-10","time_zone":"UTC","activity":"strength_training","exercises":[{"name":"Push-up","variant_id":"pushup","sets":1,"warmups":[{"count":3,"rest_seconds":45}],"rir":2,"policy":{"max_jump_percent":5,"allow_more_reps":true}}]}}]
    """
    let invalid = body.replacingOccurrences(of: "\"sets\":1", with: "\"sets\":1,\"actual\":10")
    _ = try await invoke(server, "preview_training_change", "{\(invalid)}", fails: true)
    let preview = try await invoke(server, "preview_training_change", "{\(body)}")
    let digest = try #require(preview["digest"]?.stringValue)
    let apply = "{\(body),\"digest\":\"\(digest)\"}"
    _ = try await invoke(server, "apply_training_change", apply)
    #expect(try router.trainingCalendar().entries.isEmpty)
    try await phone.review(change, digest: digest, approve: true)
    let lookup = #"{"session_id":"\#(id)"}"#
    let empty = try await invoke(server, "get_strength_context", lookup)
    #expect(empty["history"] == .array([]))
    try await phone.performLift(.init(sessionID: id, revision: 1, action: .start))
    try await phone.performLift(.init(sessionID: id, revision: 2, action: .skip))
    try await phone.performLift(.init(sessionID: id, revision: 3, action: .record(.init(
        segments: [.init(count: 6, misses: 1)], effort: .rir(0)))))
    _ = try await invoke(server, "apply_training_change", apply)
    let actual = try await invoke(server, "get_strength_context", lookup)
    let rows = try #require(actual["history"]?.arrayValue)
    #expect(rows.count == 2)
    let execution = try #require(try router.trainingCalendar().entries.first?.lift?.id)
    let matching = try await invoke(server, "get_strength_context", #"{"execution_id":"\#(execution)"}"#)
    let missing = try await invoke(server, "get_strength_context", #"{"execution_id":"\#(UUID())"}"#)
    #expect(matching["history"] == .array(rows))
    #expect(rows[0].objectValue?["execution_id"] == .string(execution.uuidString))
    #expect(missing["history"] == .array([]))
    #expect(rows[1].objectValue?["warmup"] == .bool(true))
    #expect(rows[1].objectValue?["skipped"] == .bool(true))
    #expect(rows[1].objectValue?["performance"] == nil)
    #expect(rows[0].objectValue?["performance"]?.objectValue?["segments"]?.arrayValue?.first?.objectValue?["misses"] == .int(1))
    _ = try router.updateConfig(.init(strengthScope: false))
    _ = try await invoke(server, "get_strength_context", lookup, fails: true)
}

@Test func privateStationsStayHiddenAcrossPreviewAndRevocation() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let phone = try await grantAccess(store)
    let server = BallastMCPServer(store: store)
    let router = BallastCommandRouter(store: store)
    var library = StrengthLibrary()
    let rack = GymStation(gym: "East", name: "TemporaryRackName", kind: .dumbbell, weights: [20, 25])
    library.stations = [rack]
    var press = try #require(library.variant("bench.db")?.prescription(at: rack))
    press.load = 20
    let lift = TrainingSlot(day: "2027-03-10", title: "Lift", activity: "strength_training", exercises: [press])
    try await phone.save([.put(lift)], baseRevision: 0, library: library)
    let page = try await invoke(server, "get_training_program", #"{"detail":true}"#)
    let slot = try #require(page["sessions"]?.arrayValue?.first?.objectValue?["slot"]?.objectValue)
    #expect(slot["exercises"]?.arrayValue?.first?.objectValue?["station_id"] == nil)
    let id = UUID()
    let body = """
    "change_id":"\(id)","base_revision":1,"actions":[{"kind":"put","slot":{"id":"\(UUID())","title":"Press","day":"2027-03-12","time_zone":"UTC","activity":"strength_training","exercises":[{"name":"Dumbbell bench press","variant_id":"bench.db","station_id":"\(rack.id)","load":20}]}}]
    """
    let probe = body.replacingOccurrences(of: "\"load\":20", with: "\"load\":22.5")
    let denied = try await invoke(server, "preview_training_change", "{\(probe)}", fails: true)
    #expect(denied["error"]?.objectValue?["code"] == .string("disabled"))
    _ = try router.updateConfig(.init(strengthScope: true))
    try await grantAccess(store, agentID: "planner", capabilities: [.trainingRead, .trainingWrite])
    let planner = BallastMCPServer(store: store, agentID: "planner")
    let blocked = try await invoke(planner, "get_strength_context", fails: true)
    #expect(blocked.isEmpty)
    let redacted = try await invoke(planner, "get_training_program", #"{"detail":true}"#)
    #expect(redacted["sessions"] == page["sessions"])
    let rejected = try await invoke(planner, "preview_training_change", "{\(body)}", fails: true)
    #expect(rejected["error"]?.objectValue?["code"] == .string("disabled"))
    let visible = try await invoke(server, "get_training_program", #"{"detail":true}"#)
    #expect(visible["sessions"] != page["sessions"])
    let preview = try await invoke(server, "preview_training_change", "{\(body)}")
    let digest = try #require(preview["digest"]?.stringValue)
    _ = try await invoke(server, "apply_training_change", "{\(body),\"digest\":\"\(digest)\"}")
    _ = try router.updateConfig(.init(strengthScope: false))
    await #expect(throws: TrainingError.self) { try await phone.review(id, digest: digest, approve: true) }
    #expect(try router.trainingCalendar().entries.count == 1)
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
    let args = "{\(body),\"digest\":\"\(digest)\"}"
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
    let status = try await invoke(server, "get_training_change_status", #"{"change_id":"\#(change)"}"#)
    #expect(status == ["status": .string("revised")])
    #expect(receipt["digest"] == .string(digest))
    #expect(receipt["applied_digest"]?.stringValue != nil && receipt["applied_digest"] != receipt["digest"])
    let tool = try #require(ToolSchemas.training.first { $0.objectValue?["name"] == .string("apply_training_change") })
    let fields = try #require(tool.objectValue?["outputSchema"]?.objectValue?["properties"]?.objectValue)
    let statuses = try #require(fields["status"]?.objectValue?["enum"]?.arrayValue)
    #expect(statuses.contains(.string("revised")))
    #expect(fields["applied_digest"] != nil)
    let readback = try await invoke(server, "get_training_program", #"{"detail":true}"#)
    let item = try #require(readback["sessions"]?.arrayValue?.first?.objectValue)
    #expect(item["pinned"] == .bool(true))
    #expect(item["slot"]?.objectValue?["goal"]?.objectValue?["goal_value"] == .int(1500))
}

@Test func customExerciseNeedsExplicitReviewEvenWithAGrant() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let router = BallastCommandRouter(store: store)
    let server = BallastMCPServer(store: store, agentID: "coach")
    let processor = try await grantAccess(store, agentID: "coach")
    let day = BulkheadHealthCodec.dayString(from: Date().addingTimeInterval(86400))
    let program = TrainingProgram(name: "Winter", startDay: day, timeZone: "UTC", weeks: 4)
    try await processor.save([.program(program)], baseRevision: 0)
    let id = UUID().uuidString, change = UUID(), session = UUID()
    let body = """
    "change_id":"\(change)","base_revision":1,"custom_exercises":[
      {"id":"\(id)","name":"Paused row","family":"Pull","kind":"dumbbell","measure":"eachSide","aliases":["Pause row"]}
    ],"actions":[{"kind":"put","slot":{"id":"\(session)","program_id":"\(program.id)","title":"Upper","day":"\(day)","time_zone":"UTC","activity":"strength_training","exercises":[{"name":"Paused row","variant_id":"\(id)","sets":2}]}}]
    """
    _ = try await invoke(server, "preview_training_change", "{\(body)}", fails: true)
    _ = try router.updateConfig(.init(strengthScope: true))
    let bad = body.replacingOccurrences(of: "\"family\":", with: "\"media_url\":\"https://example.invalid\",\"family\":")
    _ = try await invoke(server, "preview_training_change", "{\(bad)}", fails: true)
    // Default policy: authorized MCP changes (including custom exercises) auto-apply without approval.
    let autoPreview = try await invoke(server, "preview_training_change", "{\(body)}")
    #expect(autoPreview["requires_approval"] == .bool(false))
    // When the optional Require approval toggle is enabled, changes pause for phone review and editing.
    _ = try router.updateConfig(.init(requireAgentApprovalScope: true))
    let preview = try await invoke(server, "preview_training_change", "{\(body)}")
    #expect(preview["requires_approval"] == .bool(true))
    let digest = try #require(preview["digest"]?.stringValue)
    let apply = "{\(body),\"digest\":\"\(digest)\"}"
    _ = try await invoke(server, "apply_training_change", apply)
    _ = try await processor.processInbox()
    let before = try router.trainingCalendar()
    #expect(before.entries.isEmpty && before.strengthLibrary.custom.isEmpty)
    let pending = try router.trainingReviewMailbox().requests
    #expect(pending.map(\.id) == [change])
    var draft = try TrainingProposal(try #require(pending.first), in: before)
    var edited = try #require(draft.proposed[session])
    edited.exercises[0].sets = 3
    try draft.replaceTarget(edited, in: before)
    try await processor.approve(draft)
    _ = try await invoke(server, "apply_training_change", apply)
    let result = try router.trainingCalendar()
    #expect(result.strengthLibrary.custom.map(\.id) == [id])
    #expect(result.entries.first?.slot == edited)
    let conflict = body.replacingOccurrences(of: "base_revision\":1", with: "base_revision\":2")
    _ = try await invoke(server, "preview_training_change", "{\(conflict)}", fails: true)
    try await processor.revert(baseRevision: 2)
    #expect(try router.trainingCalendar().strengthLibrary.custom.isEmpty)
    let recycled = body.replacingOccurrences(of: "base_revision\":1", with: "base_revision\":3")
        .replacingOccurrences(of: session.uuidString, with: UUID().uuidString)
        .replacingOccurrences(of: change.uuidString, with: UUID().uuidString)
        .replacingOccurrences(of: "Paused row", with: "Different row")
    _ = try await invoke(server, "preview_training_change", "{\(recycled)}", fails: true)
}

@Test func liveAdditionsAreActualsWithoutAPlannedRow() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let phone = try await grantAccess(store)
    let router = BallastCommandRouter(store: store)
    _ = try router.updateConfig(.init(strengthScope: true))
    let id = UUID()
    var press = try #require(StrengthLibrary().variant("pushup")?.prescription())
    press.sets = 1
    for action in [LiftAction.startEmpty(timeZone: "UTC", health: false),
                   .exercise(index: nil, target: press, library: nil),
                   .record(.init(segments: [.init(count: 7)])), .finish(effort: nil)] {
        let revision = try router.trainingCalendar().revision
        try await phone.performLift(.init(sessionID: id, revision: revision, action: action))
    }
    let result = try await invoke(BallastMCPServer(store: store), "get_strength_context", #"{"session_id":"\#(id)"}"#)
    let row = try #require(result["history"]?.arrayValue?.first?.objectValue)
    #expect(row["planned"] == nil)
    #expect(row["added_during_session"] == .bool(true))
}
