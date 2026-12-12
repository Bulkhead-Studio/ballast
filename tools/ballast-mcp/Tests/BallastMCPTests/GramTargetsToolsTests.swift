// Exercise actual MCP requests against a temporary, synthetic Ballast inbox.
// INVARIANT: Target tools expose no body stats and cannot be used to grant oneself access.
// WHY: A caller must be able to distinguish a queued proposal from a committed target.

import Foundation
import Testing
import BulkheadHealth
@testable import BallastMCPCore

@Test func gramPointTargetsRoundTripOverMCP() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = CoordinatedContainerFileStore(rootURL: root)
    try await grantAccess(store, agentID: "macro", capabilities: [.privateAccess, .nutritionRead, .nutritionWrite])
    let server = BallastMCPServer(store: store, agentID: "macro")
    let inbox = GramTargetsInbox(store: store)
    let current = GramTargets(revision: UUID(), base: .init(protein: 6, carb: 3, fat: 2),
                              weekly: false, assignments: [:], profiles: [:])
    try inbox.reconcile(current) { _ in }
    func call(_ tool: String, _ args: String = "{}") async throws -> ToolFields {
        let json = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"\#(tool)","arguments":\#(args)}}"#
        let request = try JSONDecoder().decode(MCPRequest.self, from: Data(json.utf8))
        let response = try #require(await server.handlePrivate(request))
        return try #require(response.result?.objectValue)
    }
    let read = try await call("get_nutrition_targets")
    let published = try #require(read["structuredContent"]?.objectValue)
    #expect(Set(published.keys) == ["base", "weekly", "assignments", "profiles", "revision"])
    #expect(published["revision"] == .string(current.revision.uuidString))
    let id = UUID().uuidString
    let fields = #""change_id":"\#(id)","base_revision":"\#(current.revision.uuidString)""#
    let malformed = try await call("set_nutrition_targets", #"{\#(fields),"base":{"weightKg":1}}"#)
    #expect(malformed["isError"] == .bool(true))
    let edit = try await call("set_nutrition_targets", #"{\#(fields),"base":{"fat":3},"assignments":{"7":"rest"}}"#)
    #expect(edit["structuredContent"]?.objectValue?["status"] == .string("queued"))
    try inbox.reconcile(current) { _ in }
    let result = try await call("get_nutrition_targets", #"{"change_id":"\#(id)"}"#)
    let applied = try #require(result["structuredContent"]?.objectValue)
    #expect(applied["status"] == .string("applied"))
    #expect(applied["base"]?.objectValue?["fat"]?.doubleValue == 3)
    #expect(applied["assignments"]?.objectValue?["7"] == .string("rest"))
}
