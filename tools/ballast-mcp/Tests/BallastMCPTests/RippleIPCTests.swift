// RippleIPCTests — Exercise both transports through a real, isolated Unix socket.
// INVARIANT: No app, a paused app and a revoked grant all fail closed on already connected clients.
// WHY: The CLI must never resume opening stale iCloud data if the popover is closed.
#if os(macOS)
import BulkheadHealth
import Foundation
import Synchronization
import Testing
@testable import BallastMCPCore

@Test func pairedWorkerRechecksEveryCall() async throws {
    let root = URL(fileURLWithPath: "/tmp").appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = root.appendingPathComponent("test.sock").path
    let store = CoordinatedContainerFileStore(rootURL: root)
    let phone = WorkoutInboxProcessor(store: store, scheduler: LiveWorkoutKitScheduler(), deviceID: UUID())
    let agent = "coach"
    try await phone.setAgentGrant(agentID: agent, grant: AgentGrant(agentID: agent, capabilities: [
        .settingsRead, .workoutsRead, .recoveryRead, .trainingRead
    ]))
    let paused = Mutex(false)
    let fresh = Mutex(false)
    func call(_ name: String? = nil, http: Bool = false, actor: String = "coach") async throws -> MCPResponse {
        let request = MCPRequest(jsonrpc: "2.0", id: .int(44), method: name == nil ? "tools/list" : "tools/call",
                                 params: name.map { .object(["name": .string($0)]) })
        let packet = RippleCall(agentID: actor, privateHTTP: http, request: request)
        return try #require(await RippleIPC.send(packet, path: path))
    }
    func names(_ response: MCPResponse) -> [String] {
        response.result?.objectValue?["tools"]?.arrayValue?.compactMap { $0.objectValue?["name"]?.stringValue } ?? []
    }
    #expect(try await names(call()).isEmpty)
    #expect(try await call("get_sync_status").error != nil)
    let service = try RippleIPC(path: path) { packet in
        await packet.answer(store: paused.withLock { $0 } ? nil : store, hasHealth: fresh.withLock { $0 })
    }
    defer { withExtendedLifetime(service) {} }
    #expect(throws: (any Error).self) { _ = try RippleIPC(path: path) { $0.unavailable } }
    // The first snapshot can arrive after pairing. The same client must see the transition.
    #expect(try await names(call()).sorted() == ["get_sync_status", "read_training"])
    let waiting = try #require(try await call("get_sync_status").result?.objectValue?["structuredContent"]?.objectValue)
    #expect(waiting["snapshotAvailable"] == .bool(false))
    #expect(waiting["lastSuccessAt"] == nil)
    #expect(waiting["workoutsOnDisk"] == nil)
    #expect(try await call("get_workouts").error != nil)
    #expect(try await call("read_health").error != nil)
    #expect(try await call("read_training").result?.objectValue?["isError"] == .bool(false))
    fresh.withLock { $0 = true }
    #expect(try await names(call()).sorted() == ["get_sync_status", "get_workouts", "read_health", "read_training"])
    let synced = try #require(try await call("get_sync_status").result?.objectValue?["structuredContent"]?.objectValue)
    #expect(synced["snapshotAvailable"] == .bool(true))
    #expect(try await call("get_workouts").result?.objectValue?["isError"] == .bool(false))
    #expect(try await names(call(http: true)).isEmpty)
    #expect(try await names(call(actor: "unapproved")).isEmpty)
    paused.withLock { $0 = true }
    #expect(try await names(call()).isEmpty)
    #expect(try await call("get_sync_status").error != nil)
    paused.withLock { $0 = false }
    fresh.withLock { $0 = false }
    #expect(try await names(call()).sorted() == ["get_sync_status", "read_training"])
    #expect(try await call("get_workouts").error != nil)
    try await phone.setAgentGrant(agentID: agent, grant: nil)
    #expect(try await names(call()).isEmpty)
    #expect(try await call("get_sync_status").error != nil)
}

@Test func trainingDraftSurvivesSeparateWorkerCallsBeforeHealthSync() async throws {
    let root = URL(fileURLWithPath: "/tmp").appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = CoordinatedContainerFileStore(rootURL: root)
    _ = try await grantAccess(store, agentID: "coach", capabilities: [.trainingRead, .trainingWrite])
    let drafts = TrainingDrafts()
    let active = Mutex(drafts)
    let path = root.appendingPathComponent("test.sock").path
    let service = try RippleIPC(path: path) { packet in
        await packet.answer(store: store, hasHealth: false, drafts: active.withLock { $0 })
    }
    defer { withExtendedLifetime(service) {} }
    func invoke(_ name: String, _ args: ToolFields, fails: Bool = false) async throws -> ToolFields {
        let request = MCPRequest(jsonrpc: "2.0", id: .int(1), method: "tools/call",
                                 params: .object(["name": .string(name), "arguments": .object(args)]))
        let packet = RippleCall(agentID: "coach", privateHTTP: false, request: request)
        let response = try #require(await RippleIPC.send(packet, path: path))
        let result = try #require(response.result?.objectValue)
        try #require(result["isError"] == .bool(fails))
        return try #require(result["structuredContent"]?.objectValue)
    }
    let change = JSONValue.string(UUID().uuidString)
    let day = BulkheadHealthCodec.dayString(from: Date().addingTimeInterval(86400))
    let run = JSONValue.object([
        "id": .string(UUID().uuidString), "title": .string("Easy run"), "activity": .string("running"),
        "day": .string(day), "time": .string("08:00"), "time_zone": .string("UTC"),
        "goal": .object(["goal_kind": .string("timeSeconds"), "goal_value": .int(1200)])
    ])
    let preview = try await invoke("preview_training_change", [
        "change_id": change, "base_revision": .int(0), "actions": .array([.object(["kind": .string("put"), "slot": run])])
    ])
    let draft = try #require(preview["draft_id"])
    active.withLock { $0 = TrainingDrafts() }
    let denied = try await invoke("apply_training_change", ["draft_id": draft], fails: true)
    #expect(denied["error"] != nil)
    #expect(try BallastCommandRouter(store: store).trainingRequests().isEmpty)
    active.withLock { $0 = drafts }
    let receipt = try await invoke("apply_training_change", ["draft_id": draft])
    #expect(receipt["id"] == change)
    #expect(receipt["status"] == .string("queued"))
    #expect(try await invoke("apply_training_change", ["draft_id": draft]) == receipt)
    #expect(try BallastCommandRouter(store: store).pendingTraining(agentID: "coach").count == 1)
}
#endif
