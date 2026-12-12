// TrainingToolsTests — Exercise the same JSON-RPC envelopes external agents send.
// INVARIANT: A preview cannot schedule anything. Applying only queues a reviewable change.
// WHY: A retry after reconnect must preserve the same session IDs and the original receipt.

import Foundation
import Testing
import WorkoutKit
import BulkheadHealth
@testable import TelegraphMCPCore

private func invoke(
    _ server: TelegraphMCPServer,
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
    let all = TelegraphMCPServer.toolDefinitions()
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
    let server = TelegraphMCPServer(store: store)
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
    let restarted = TelegraphMCPServer(store: store)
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
    let other = TelegraphMCPServer(store: store, agentID: "other")
    _ = try await invoke(other, "get_training_program", #"{"change_id":"\#(changeID)"}"#, fails: true)
}

@Test func unsupportedOrAmbiguousRequestsFailBeforeQueueing() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    try await grantAccess(store)
    let server = TelegraphMCPServer(store: store)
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
    let first = try await invoke(TelegraphMCPServer(store: store), "schedule_watch_workout", args)
    let replay = try await invoke(TelegraphMCPServer(store: store), "schedule_watch_workout", args)
    #expect(first == replay)
    #expect(first["receipt"]?.objectValue?["status"] == .string("queued"))
    #expect(try store.loadPlannedWorkouts().isEmpty)
}

@Test func legacyMoveAndCancellationRequireTheObservedRevisionAndNeverResurrect() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let phone = try await grantAccess(store)
    let server = TelegraphMCPServer(store: store)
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
    let server = TelegraphMCPServer(store: store, agentID: "planner")
    let context = try await invoke(server, "get_training_context")
    #expect(context["agent_id"] == .string("planner"))
    _ = try await invoke(server, "set_ballast_config", #"{"telegraph_mcp_scope":true}"#, fails: true)
    _ = try await invoke(server, "set_ballast_config", #"{"training_grant":{}}"#, fails: true)
    _ = try BallastCommandRouter(store: store).updateConfig(BallastConfigPatch(telegraphMCPScope: false))
    _ = try await invoke(server, "set_ballast_config", #"{"telegraph_mcp_scope":true}"#, fails: true)
    _ = try await invoke(server, "get_training_context", fails: true)
    #expect(try store.loadConfig()?.scopes.telegraphMCP == false)
}

@Test func programMetadataCanBePreviewedWithoutCreatingSessions() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    try await grantAccess(store)
    let server = TelegraphMCPServer(store: store)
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
                 capabilities: Set<TelegraphCapability> = Set(TelegraphCapability.allCases)) async throws -> WorkoutInboxProcessor {
    let device = try BallastCommandRouter(store: store).trainingCalendar().ownerID ?? UUID()
    let phone = WorkoutInboxProcessor(store: store, scheduler: OfflineWatch(), deviceID: device)
    try await phone.setAgentGrant(agentID: agentID, grant: TelegraphGrant(agentID: agentID, capabilities: capabilities))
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
    let a = TelegraphMCPServer(store: store, agentID: "first")
    let b = TelegraphMCPServer(store: store, agentID: "second")
    let tool = "get_training_change_status"
    func proposed(_ agent: String) async throws -> TrainingReceipt {
        let program = TrainingProgram(name: "Private title", startDay: "2027-03-08", timeZone: "UTC", weeks: 1)
        let batch = TrainingBatch(id: UUID(), baseRevision: 0, actions: [.program(program)])
        let preview = try router.trainingPreview(batch, agentID: agent)
        return try await router.submitTraining(batch, digest: preview.digest, agentID: agent)
    }
    let first = try await proposed("first")
    let second = try await proposed("second")
    func send(_ server: TelegraphMCPServer, _ params: String? = nil) async throws -> MCPResponse {
        let method = params == nil ? "tools/list" : "tools/call"
        let body = #"{"jsonrpc":"2.0","id":3,"method":"\#(method)","params":\#(params ?? "{}")}"#
        let request = try JSONDecoder().decode(MCPRequest.self, from: Data(body.utf8))
        return try #require(await server.handlePrivate(request))
    }
    func lookup(_ id: UUID) -> String {
        #"{"name":"get_training_change_status","arguments":{"change_id":"\#(id)"}}"#
    }
    func names(_ server: TelegraphMCPServer) async throws -> [String] {
        let tools = try #require(try await send(server).result?.objectValue?["tools"]?.arrayValue)
        return try tools.map { try #require($0.objectValue?["name"]?.stringValue) }
    }
    func status(_ server: TelegraphMCPServer, _ id: UUID, _ value: String) async throws {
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
    _ = try router.updateConfig(.init(telegraphMCPScope: false))
    #expect(try await names(b).isEmpty)
    #expect(try await send(b, lookup(second.id)).error != nil)
}
