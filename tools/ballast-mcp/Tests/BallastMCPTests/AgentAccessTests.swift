// AgentAccessTests — exercise the public agent contract against disposable phone and Mac stores.
// INVARIANT: Every list, read, write and receipt lookup is bounded by the current delegation.
// WHY: Testing serialized replies covers both the text and structured views of mixed reports.

import Foundation
import Testing
import BulkheadHealth
@testable import BallastMCPCore

struct AgentSession {
    let server: BallastMCPServer
    let http: Bool

    init(_ store: any HealthContainerStore, _ agent: String, http: Bool = true) {
        server = BallastMCPServer(store: store, agentID: agent)
        self.http = http
    }

    func send(_ tool: String? = nil, _ fields: ToolFields = [:]) async throws -> MCPResponse {
        let params: ToolFields = tool.map { ["name": .string($0), "arguments": .object(fields)] } ?? [:]
        let request = MCPRequest(jsonrpc: "2.0", id: .int(1), method: tool == nil ? "tools/list" : "tools/call",
                                 params: .object(params))
        let response = http ? await server.handlePrivate(request) : await server.handle(request)
        return try #require(response)
    }

    func names() async throws -> Set<String> {
        let tools = try #require(try await send().result?.objectValue?["tools"]?.arrayValue)
        return Set(tools.compactMap { $0.objectValue?["name"]?.stringValue })
    }

    func call(_ tool: String, _ fields: ToolFields = [:], fails: Bool = false) async throws -> String {
        let reply = try await send(tool, fields)
        let result = try #require(reply.result?.objectValue)
        #expect(result["isError"] == .bool(fails))
        return String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
    }
}

@Test func grantsConstrainBothTransportsAndNestedResults() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let coach = AgentSession(store, "coach")
    let local = AgentSession(store, "coach", http: false)
    let meals = AgentSession(store, "meals")
    let day = "2026-03-05"
    try store.saveDailySummary(.init(day: day, sleep: .init(totalHours: 7),
        bodyComposition: .init(weightKg: 82, sourceName: "BODY_ONLY"), nutrition: .init(energyKcal: 1876)))
    try store.saveJournalEntry(.init(day: day, tags: [.init(tag: "journal_only")], note: "PRIVATE_NOTE"))
    try store.saveSyncStatus(.init(lastError: "LOCAL_ERROR", deviceName: "DEVICE_ONLY"))
    #expect(try await local.names().isEmpty)
    let phone = try await grantAccess(store, agentID: "coach", capabilities: [.recoveryRead, .settingsRead])
    #expect(try await coach.names().isEmpty)
    #expect(try await local.names().contains("read_health"))
    try await phone.setAgentGrant(agentID: "coach", grant: .init(agentID: "coach",
        capabilities: [.privateAccess, .recoveryRead, .settingsRead]))
    try await phone.setAgentGrant(agentID: "meals", grant: .init(agentID: "meals",
        capabilities: [.privateAccess, .nutritionRead]))
    #expect(try await coach.names() == local.names())
    for view in ["daily", "cockpit", "recovery", "trends", "status"] {
        let report = view == "status" ? try await coach.call("get_sync_status")
            : try await coach.call("read_health", ["view": .string(view)])
        for hidden in ["weightKg", "bodyComposition", "BODY_ONLY", "energyKcal", "1876", "journal_only",
                       "PRIVATE_NOTE", "containerPath", "LOCAL_ERROR", "DEVICE_ONLY"] {
            #expect(!report.contains(hidden), "\(view) returned \(hidden)")
        }
    }
    let nutrition = try await meals.call("read_health")
    #expect(nutrition.contains("1876") && !nutrition.contains("sleep") && !nutrition.contains("weightKg"))
    for view in ["medications", "body"] {
        _ = try await coach.call("read_health", ["view": .string(view)], fails: true)
    }
    for tool in ["get_medications", "get_workouts", "get_journal_entries", "set_ballast_config", "get_nutrition_targets"] {
        #expect(try await coach.send(tool).error?.code == -32602)
    }
    try await phone.setAgentGrant(agentID: "coach", grant: nil)
    #expect(try await local.send("read_health", ["view": .string("trends")]).error?.code == -32602)
    #expect(try await coach.names().isEmpty)
    #expect(try await meals.names().contains("read_health"))
}

@Test func syncCoalescesChecksTheManagingPhoneAndSurvivesOtherActions() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let router = BallastCommandRouter(store: store)
    let phone = try await grantAccess(store, agentID: "sync", capabilities: [.sync, .privateAccess, .settingsRead, .trainingRead, .trainingWrite])
    let device = try #require(try router.trainingCalendar().ownerID)
    let grant = try #require(router.agentGrant(agentID: "sync"))
    let agent = AgentSession(store, "sync")
    let id = UUID()
    for _ in 0..<2 { _ = try await agent.call("request_ballast_sync", ["change_id": .string(id.uuidString)]) }
    _ = try await agent.call("get_sync_status")
    #expect(try router.recentActivity(for: grant).map(\.action) == [.refresh])
    #expect(throws: TrainingError.self) { try router.recordAction(.preferences, grant: grant) }
    for _ in 0..<30 { _ = try router.recordAction(.schedule, grant: grant) }
    #expect(try router.recentActivity(for: grant).count == 24)
    #expect(try !router.needsAgentSync(deviceID: UUID()))
    #expect(try router.needsAgentSync(deviceID: device))
    try store.saveSyncStatus(.init(lastSyncStartedAt: Date().addingTimeInterval(1)))
    #expect(try !router.needsAgentSync(deviceID: device))
    try store.saveSyncStatus(.init())
    try await phone.setAgentGrant(agentID: "sync", grant: nil)
    #expect(try !router.needsAgentSync(deviceID: device))
}

@Test func privateTrainingPreviewAndCommitRunWithoutAPhonePrompt() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let phone = try await grantAccess(store, agentID: "coach", capabilities: [.privateAccess, .trainingRead, .trainingWrite])
    let agent = AgentSession(store, "coach")
    let change = JSONValue.string(UUID().uuidString)
    let patch: ToolFields = ["change_id": change, "base_revision": .int(0), "actions": .array([
        .object(["kind": .string("program"), "program": .object(["name": .string("Synthetic week"),
                 "id": .string(UUID().uuidString), "weeks": .int(1), "time_zone": .string("UTC"),
                 "start_day": .string("2027-02-01")])])
    ])]
    let preview = try await agent.send("preview_training_change", patch)
    let result = try #require(preview.result?.objectValue?["structuredContent"]?.objectValue)
    #expect(result["requires_approval"] == .bool(false))
    let draft: ToolFields = ["draft_id": try #require(result["draft_id"])]
    _ = try await agent.call("apply_training_change", draft)
    _ = try await phone.processInbox()
    let decision = try await agent.call("read_training", ["view": .string("status"), "change_id": change])
    #expect(decision.contains("accepted"))
    _ = try await agent.call("apply_training_change", draft)
    let router = BallastCommandRouter(store: store)
    #expect(try router.trainingCalendar().programs.count == 1)
    let grant = try #require(router.agentGrant(agentID: "coach"))
    #expect(try router.recentActivity(for: grant).map(\.action) == [.programme])
}

@Test func queuedRefreshRequiresCurrentExternalPermission() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let router = BallastCommandRouter(store: store)
    _ = try await grantAccess(store, agentID: "external", capabilities: [.sync])
    let device = try #require(try router.trainingCalendar().ownerID)
    let grant = try #require(router.agentGrant(agentID: "external"))
    _ = try await router.requestSync(id:UUID(),grant:grant)
    let when = Date().addingTimeInterval(1)
    #expect(try router.needsAgentSync(deviceID:device, now:when))
    _ = try router.updateConfig(.init(ballastMCPScope: false, aiMode:.onDeviceOnly))
    #expect(router.agentGrant(agentID:"external") == nil)
    let pending = try router.needsAgentSync(deviceID:device, now:when)
    #expect(!pending)
    _ = try router.updateConfig(.init(ballastMCPScope:false,aiMode:.off))
    #expect(try !router.needsAgentSync(deviceID:device, now:when))
}

@Test func openFlagsAndEmbeddedIdentityNeverGrantExternalAccess() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let router = BallastCommandRouter(store: store)
    let phone = try await grantAccess(store, agentID: "coach")
    _ = try router.updateConfig(.init(ballastMCPScope: true, openMCPAccessScope: true, aiMode: .onDeviceOnly))
    for http in [true, false] {
        for id in ["unknown", "Coach", AgentGrant.builtInID] {
            let client = AgentSession(store, id, http: http)
            #expect(try await client.names().isEmpty)
            #expect(try await client.send("read_health").error?.code == -32602)
            #expect(try await client.send("apply_training_change").error?.code == -32602)
        }
        let coach = AgentSession(store, "coach", http: http)
        #expect(try await coach.names().contains("apply_training_change"))
        for old in ["get_nutrition_targets", "set_nutrition_targets", "log_meal", "list_meals", "cancel_meal",
                    "get_strength_context", "annotate_workout", "get_health_conditions", "log_condition_episode",
                    "log_journal_entry", "get_journal_entries", "get_journal_impacts", "remove_journal_tags",
                    "set_ballast_config"] {
            #expect(try await coach.send(old).error?.code == -32602)
        }
    }
    try await phone.setAgentGrant(agentID: "coach", grant: nil)
    #expect(try await AgentSession(store, "coach").names().isEmpty)
}
