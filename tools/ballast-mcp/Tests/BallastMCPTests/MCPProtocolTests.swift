// MCPProtocolTests — Discovery, negotiation and per-request routing for both MCP generations.
// INVARIANT: Client metadata cannot select the principal or stand in for an iPhone grant.
// WHY: A client may issue tools/list directly, then reconnect using another protocol version.

import BulkheadHealth
import Foundation
import Testing
@testable import BallastMCPCore

private let version = "2026-07-28"
private let versionField = "io.modelcontextprotocol/protocolVersion"
private let capabilitiesField = "io.modelcontextprotocol/clientCapabilities"

private func message(_ method: String, version: String = version, includeCapabilities: Bool = true,
                     name: String? = nil, arguments: ToolFields? = nil) throws -> Data {
    var meta: [String: JSONValue] = [versionField: .string(version)]
    if includeCapabilities { meta[capabilitiesField] = .object([:]) }
    var params: [String: JSONValue] = ["_meta": .object(meta)]
    if let name { params["name"] = .string(name) }
    if let arguments { params["arguments"] = .object(arguments) }
    return try JSONEncoder().encode(JSONValue.object([
        "jsonrpc": .string("2.0"), "id": .string("test"), "method": .string(method), "params": .object(params)
    ]))
}

@Test func protocolSelectionIsPerRequest() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let server = BallastMCPServer(store: CoordinatedContainerFileStore(rootURL: root), agentID: "test")
    func send(_ body: Data) async throws -> MCPResponse {
        let data = try #require(await server.handleJSONData(body))
        return try JSONDecoder().decode(MCPResponse.self, from: data)
    }

    // No initialization handshake or clientInfo is needed for a modern request.
    let list = try #require(try await send(message("tools/list")).result?.objectValue)
    #expect(list["tools"] == .array([]))
    #expect(list["resultType"] == .string("complete"))
    #expect(list["cacheScope"] == .string("private"))
    #expect(list["ttlMs"] == .int(0))

    let discover = try #require(try await send(message("server/discover")).result?.objectValue)
    #expect(discover["resultType"] == .string("complete"))
    #expect(discover["supportedVersions"] == .array(BallastMCPServer.versions.map(JSONValue.string)))
    #expect(discover["capabilities"]?.objectValue?["tools"] != nil)
    let info = discover["_meta"]?.objectValue?["io.modelcontextprotocol/serverInfo"]?.objectValue
    #expect(info?["name"] == .string("ballast-mcp"))
    #expect(discover["cacheScope"] == .string("private"))
    #expect(discover["ttlMs"] == .int(0))
    #expect(try await send(message("initialize")).error?.code == -32601)
    #expect(try await send(message("tools/list", includeCapabilities: false)).error?.code == -32602)
    let unknown = try await send(message("tools/list", version: "2099-01-01"))
    #expect(unknown.error?.code == -32022)
    #expect(unknown.error?.data?.objectValue?["requested"] == .string("2099-01-01"))
    #expect(unknown.error?.data?.objectValue?["supported"] == discover["supportedVersions"])

    for legacy in ["2025-11-25", "2025-06-18", "2025-03-26"] {
        let body = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"\#(legacy)"}}"#
        let result = try #require(try await send(Data(body.utf8)).result?.objectValue)
        #expect(result["protocolVersion"] == .string(legacy))
        #expect(result["serverInfo"]?.objectValue == info)
        #expect(result["resultType"] == nil)
    }
    let ping = try await send(Data(#"{"jsonrpc":"2.0","id":2,"method":"ping"}"#.utf8))
    #expect(ping.result == .object([:]))
}

@Test func streamableHTTPMatchesMirroredFieldsBeforeDispatch() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("agent")
    try AgentCredential.issue(to: file, agentID: "test")
    let token = try String(contentsOf: file, encoding: .utf8)
    let store = CoordinatedContainerFileStore(rootURL: root.appendingPathComponent("test"))
    let endpoint = try PrivateEndpoint(store: store, agentID: "test", tokenFile: file, origin: nil)
    func check(_ body: Data, _ headers: String, status: Int, code: Int? = nil) async throws -> MCPResponse {
        let fields = "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:8787\r\nAuthorization: Bearer \(token)\r\n" +
            "Accept: application/json\r\nAccept: text/event-stream\r\nContent-Type: application/json\r\n" +
            headers + "Content-Length: \(body.count)\r\n\r\n"
        let reply = try #require(await endpoint.respond(to: Data(fields.utf8) + body, port: 8787))
        #expect(reply.status == status)
        let response = try JSONDecoder().decode(MCPResponse.self, from: reply.body)
        #expect(response.id == .string("test"))
        if let code { #expect(response.error?.code == code) }
        return response
    }
    let header = "MCP-Protocol-Version: \(version)\r\n"
    let list = try message("tools/list")
    let method = "MCP-Method: tools/list\r\n"
    let success = try await check(list, header + method, status: 200)
    #expect(success.result?.objectValue?["tools"] == .array([]))
    #expect(success.result?.objectValue?["resultType"] == .string("complete"))
    let discovery = try await check(message("server/discover"), header + "Mcp-Method: server/discover\r\n", status: 200)
    #expect(discovery.result?.objectValue?["cacheScope"] == .string("private"))
    for invalid in [header, method, header + method + method, header + "Mcp-Method: tools/call\r\n",
                    "MCP-Protocol-Version: 2025-11-25\r\n" + method] {
        _ = try await check(list, invalid, status: 400, code: -32020)
    }
    _ = try await check(message("tools/list", includeCapabilities: false), header + method, status: 400, code: -32602)
    _ = try await check(message("tools/list", version: "2099-01-01"), "Mcp-Protocol-Version: 2099-01-01\r\n" + method,
                        status: 400, code: -32022)
    _ = try await check(message("unknown"), header + "Mcp-Method: unknown\r\n", status: 404, code: -32601)
    let call = try message("tools/call", name: "get_sync_status", arguments: ["include_config": .bool(true)])
    let metadata = header + "Mcp-Method: tools/call\r\n"
    for invalid in ["", "Mcp-Name: get_workouts\r\n", "Mcp-Name: =?base64?!?=\r\n"] {
        _ = try await check(call, metadata + invalid, status: 400, code: -32020)
    }
    let toolHeaders = metadata + "Mcp-Name: get_sync_status\r\n"
    _ = try await check(call, toolHeaders, status: 200, code: -32602)
    let phone = try await grantAccess(store, agentID: "test", capabilities: [.privateAccess, .settingsRead])
    let granted = try await check(list, header + method, status: 200)
    let tools = try #require(granted.result?.objectValue?["tools"]?.arrayValue)
    #expect(tools.map { $0.objectValue?["name"] } == [.string("get_sync_status")])
    let encoded = Data("get_sync_status".utf8).base64EncodedString()
    for headers in [toolHeaders, metadata + "Mcp-Name: =?base64?\(encoded)?=\r\n"] {
        let response = try await check(call, headers, status: 200)
        let result = try #require(response.result?.objectValue)
        #expect(result["resultType"] == .string("complete"))
        #expect(result["isError"] == .bool(false))
        #expect(result["structuredContent"]?.objectValue?["config"]?.objectValue?["sleepGoalHours"] != nil)
    }
    _ = try await phone.setAgentGrant(agentID: "test", grant: nil)
    _ = try await check(call, toolHeaders, status: 200, code: -32602)
    let revoked = try await check(list, header + method, status: 200)
    #expect(revoked.result?.objectValue?["tools"] == .array([]))
}
