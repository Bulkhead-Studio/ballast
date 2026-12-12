// AgentAccessTests — exercise the public agent contract against disposable phone and Mac stores.
// INVARIANT: Every list, read, write and receipt lookup is bounded by the current delegation.
// WHY: Testing serialized replies covers both the text and structured views of mixed reports.

import Foundation
import Testing
import BulkheadHealth
@testable import TelegraphMCPCore

private struct AgentSession {
    let server: TelegraphMCPServer
    let http: Bool

    init(_ store: any HealthContainerStore, _ agent: String, http: Bool = true) {
        server = TelegraphMCPServer(store: store, agentID: agent)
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
    #expect(try await local.names().contains("get_cockpit_snapshot"))
    try await phone.setAgentGrant(agentID: "coach", grant: .init(agentID: "coach",
        capabilities: [.privateAccess, .recoveryRead, .settingsRead]))
    try await phone.setAgentGrant(agentID: "meals", grant: .init(agentID: "meals",
        capabilities: [.privateAccess, .nutritionRead]))
    #expect(try await coach.names() == local.names())
    for tool in ["get_daily_summary", "get_cockpit_snapshot", "get_trends", "get_sync_status"] {
        let report = try await coach.call(tool)
        for hidden in ["weightKg", "bodyComposition", "BODY_ONLY", "energyKcal", "1876", "journal_only",
                       "PRIVATE_NOTE", "containerPath", "LOCAL_ERROR", "DEVICE_ONLY"] {
            #expect(!report.contains(hidden), "\(tool) returned \(hidden)")
        }
    }
    let nutrition = try await meals.call("get_daily_summary")
    #expect(nutrition.contains("1876") && !nutrition.contains("sleep") && !nutrition.contains("weightKg"))
    for tool in ["get_medications", "get_workouts", "get_journal_entries", "set_ballast_config", "get_gram_targets"] {
        #expect(try await coach.send(tool).error?.code == -32602)
    }
    try await phone.setAgentGrant(agentID: "coach", grant: nil)
    #expect(try await local.send("get_trends").error?.code == -32602)
    #expect(try await coach.names().isEmpty)
    #expect(try await meals.names().contains("get_daily_summary"))
}

@Test func writeOnlyJournalPreservesExistingTagsAndNotes() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let day = "2026-03-05"
    try store.saveJournalEntry(.init(day: day, tags: [.init(tag: "tea", value: 3, unit: "cups")], note: "LOCAL_NOTE"))
    let writer = AgentSession(store, "writer")
    let phone = try await grantAccess(store, agentID: "writer", capabilities: [.privateAccess, .journalWrite])
    let input: ToolFields = ["date": .string(day), "tags": .array([.string("Tea"), .string("walk")])]
    #expect(try await writer.names() == ["log_journal_entry"])
    for _ in 0..<2 {
        let result = try await writer.call("log_journal_entry", input)
        #expect(!result.contains("LOCAL_NOTE") && !result.contains("cups"))
    }
    for field: ToolFields in [["note": .string("edit")], ["merge_existing": .bool(false)], ["agent_id": .string("other")]] {
        _ = try await writer.call("log_journal_entry", input.merging(field) { $1 }, fails: true)
    }
    let saved = try #require(try store.loadJournalEntries(exactDay: day).first)
    #expect(saved.note == "LOCAL_NOTE" && saved.tags.count == 2)
    #expect(saved.tags.first(where: { $0.tag == "tea" })?.value == 3)
    try await phone.setAgentGrant(agentID: "writer", grant: .init(agentID: "writer",
        capabilities: [.privateAccess, .journalRead, .journalWrite]))
    for _ in 0..<2 {
        _ = try await writer.call("remove_journal_tags", ["date": .string(day), "tags": .array([.string("walk")])])
    }
    let entries = try await writer.call("get_journal_entries", ["date": .string(day)])
    #expect(entries.contains("LOCAL_NOTE") && entries.contains("cups") && !entries.contains("walk"))
}

@Test func independentNutritionWritersCannotClobberMealsOrRestoreACancellation() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let caps: Set<TelegraphCapability> = [.nutritionWrite, .nutritionRead, .privateAccess]
    let phone = try await grantAccess(store, agentID: "first", capabilities: caps)
    try await phone.setAgentGrant(agentID: "second", grant: .init(agentID: "second", capabilities: caps))
    let first = AgentSession(store, "first"), second = AgentSession(store, "second")
    let id = UUID()
    let input: ToolFields = ["id": .string(id.uuidString), "label": .string("MEAL_FIRST"), "protein_points": .int(2)]
    var yesterday = input
    yesterday["date"] = .string("2025-11-05")
    let receipt = try await first.call("log_gram_meal", yesterday)
    #expect(!receipt.contains("inboxPath"))
    let existing = try #require(try store.loadGramMeal(id: id))
    _ = try await first.call("log_gram_meal", input)
    #expect(try store.loadGramMeal(id: id) == existing)
    _ = try await second.call("log_gram_meal", input, fails: true)
    _ = try await second.call("cancel_gram_meal", ["id": .string(id.uuidString)], fails: true)
    #expect(try await !second.call("list_gram_meals").contains("MEAL_FIRST"))
    _ = try await first.call("cancel_gram_meal", ["id": .string(id.uuidString)])
    try store.saveGramMeal(existing.removalReceipt)
    _ = try await first.call("log_gram_meal", input, fails: true)
    #expect(try store.loadGramMeal(id: id)?.status == .removed)
    #expect(try await !first.call("list_gram_meals").contains("MEAL_FIRST"))
}

@Test func preferencesCannotEscalateOrSwitchDataDestinations() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    try await grantAccess(store, agentID: "prefs", capabilities: [.privateAccess, .settingsRead, .settingsWrite])
    let client = AgentSession(store, "prefs")
    let before = try store.loadConfig()
    for key in ["telegraph_mcp_scope", "private_webhooks_scope", "raw_macro_mcp_write_scope", "ai_mode",
                "allow_raw_macro_write_alongside_gram", "training_grant", "agent_id", "journal_scope"] {
        _ = try await client.call("set_ballast_config", ["sleep_goal_hours": .int(9), key: .bool(true)], fails: true)
    }
    #expect(try store.loadConfig() == before)
    _ = try await client.call("set_ballast_config", ["sleep_goal_hours": .int(9)])
    #expect(try store.loadConfig()?.sleepGoalHours == 9)
}

@Test func syncCoalescesChecksTheManagingPhoneAndSurvivesOtherActions() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let router = BallastCommandRouter(store: store)
    let phone = try await grantAccess(store, agentID: "sync", capabilities: [.sync, .privateAccess, .settingsRead])
    let device = try #require(try router.trainingCalendar().ownerID)
    let grant = try #require(router.telegraphGrant(agentID: "sync"))
    let agent = AgentSession(store, "sync")
    let id = UUID()
    for _ in 0..<2 { _ = try await agent.call("request_ballast_sync", ["change_id": .string(id.uuidString)]) }
    _ = try await agent.call("get_sync_status")
    #expect(try router.recentActivity(for: grant).map(\.action) == [.refresh])
    for _ in 0..<30 { _ = try router.recordAction(.preferences, grant: grant) }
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
    var patch: ToolFields = ["change_id": change, "base_revision": .int(0), "actions": .array([
        .object(["kind": .string("program"), "program": .object(["name": .string("Synthetic week"),
                 "id": .string(UUID().uuidString), "weeks": .int(1), "time_zone": .string("UTC"),
                 "start_day": .string("2027-02-01")])])
    ])]
    let preview = try await agent.send("preview_training_change", patch)
    let result = try #require(preview.result?.objectValue?["structuredContent"]?.objectValue)
    #expect(result["requires_approval"] == .bool(false))
    let digest = try #require(result["digest"]?.stringValue)
    patch["digest"] = .string(digest)
    _ = try await agent.call("apply_training_change", patch)
    _ = try await phone.processInbox()
    let decision = try await agent.call("get_training_change_status", ["change_id": change])
    #expect(decision.contains("accepted"))
    _ = try await agent.call("apply_training_change", patch)
    let router = BallastCommandRouter(store: store)
    #expect(try router.trainingCalendar().programs.count == 1)
    let grant = try #require(router.telegraphGrant(agentID: "coach"))
    #expect(try router.recentActivity(for: grant).map(\.action) == [.programme])
}
