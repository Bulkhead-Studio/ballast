// PrivateTransportTests — The same stateless HTTP contract used by private MCP clients.
// INVARIANT: A process accepts only its assigned identity and current credential.
// WHY: Local discovery, inspection and CLI tests must never touch a real iCloud container.
import Foundation
import Testing
import BulkheadHealth
@testable import TelegraphMCPCore

@Test func privateTransportChecksEveryRequest() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("reader")
    let other = folder.appendingPathComponent("other")
    try AgentCredential.issue(to: file, agentID: "reader")
    try AgentCredential.issue(to: other, agentID: "other")
    #expect(throws: (any Error).self) { try AgentCredential.issue(to: file, agentID: "reader") }
    let key = try String(contentsOf: file, encoding: .utf8)
    let different = try String(contentsOf: other, encoding: .utf8)
    let store = CoordinatedContainerFileStore(rootURL: folder.appendingPathComponent("container"))
    func endpoint(_ agent: String = "reader") throws -> PrivateEndpoint {
        try PrivateEndpoint(store: store, agentID: agent, tokenFile: file, origin: "https://studio.example")
    }
    #expect(throws: (any Error).self) { try endpoint("other") }
    let service = try endpoint()
    func request(_ auth: String? = nil, method: String = "POST", path: String = "/mcp",
                 host: String = "studio.example", extra: String = "",
                 body: String = #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#) async throws -> Int {
        let fields = "Host: \(host)\r\nAuthorization: Bearer \(auth ?? key)\r\n" +
            "Accept: application/json, text/event-stream\r\nContent-Type: application/json\r\n" +
            extra + "Content-Length: \(body.utf8.count)\r\n"
        let raw = Data("\(method) \(path) HTTP/1.1\r\n\(fields)\r\n\(body)".utf8)
        return try #require(await service.respond(to: raw)).status
    }
    #expect(try await request() == 200)
    #expect(try await request(different) == 401)
    #expect(try await request("unrelated") == 401)
    #expect(try await request(method: "GET", body: "") == 405)
    #expect(try await request(path: "/") == 404)
    #expect(try await request(host: "other.example") == 403)
    #expect(try await request(extra: "Origin: https://other.example\r\n") == 403)
    #expect(try await request(extra: "Origin: https://studio.example\r\n") == 200)
    #expect(try await request(extra: "Tailscale-Funnel-Request: ?1\r\n") == 403)
    #expect(try await request(extra: "MCP-Protocol-Version: unsupported\r\n") == 400)
    #expect(try await request(extra: "Content-Length: 5\r\n") == 400)
    #expect(try await request(body: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == 202)
    #expect(await service.respond(to: Data("POST /mcp HTTP/1.1\r\n".utf8)) == nil)
    #expect(await service.respond(to: Data(repeating: 65, count: 17000))?.status == 413)
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
    #expect(try await request() == 401)
    try FileManager.default.removeItem(at: file)
    #expect(try await request() == 401)
    try AgentCredential.issue(to: file, agentID: "reader")
    #expect(try await request() == 401)
    let rotated = try String(contentsOf: file, encoding: .utf8)
    #expect(try await request(rotated) == 200)
}

@Test func privateListenerServesMCPOnLoopback() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = CoordinatedContainerFileStore(rootURL: root.appendingPathComponent("Documents"))
    let file = root.appendingPathComponent("agent")
    try AgentCredential.issue(to: file, agentID: "reader")
    let listener = try StreamableHTTPTransport(store: store, agentID: "reader", port: 0,
                                               tokenFile: file, origin: nil)
    defer { listener.stop() }
    var iterator = listener.listen().makeAsyncIterator()
    let port = try #require(try await iterator.next())
    let session = URLSession(configuration: .ephemeral)
    defer { session.invalidateAndCancel() }
    let address = try #require(URL(string: "http://127.0.0.1:\(port)/mcp"))
    var req = URLRequest(url: address, timeoutInterval: 5)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
    req.httpBody = Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8)
    let (_, denied) = try await session.data(for: req)
    #expect((denied as? HTTPURLResponse)?.statusCode == 401)
    let key = try String(contentsOf: file, encoding: .utf8)
    req.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
    let (data, response) = try await session.data(for: req)
    #expect((response as? HTTPURLResponse)?.statusCode == 200)
    let result = try JSONDecoder().decode(MCPResponse.self, from: data)
    #expect(result.result?.objectValue?["protocolVersion"] == .string("2025-11-25"))
    req.httpBody = Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)
    let (tools, _) = try await session.data(for: req)
    #expect(try JSONDecoder().decode(MCPResponse.self, from: tools).result == .object(["tools": .array([])]))
    try FileManager.default.removeItem(at: file)
    let (_, revoked) = try await session.data(for: req)
    #expect((revoked as? HTTPURLResponse)?.statusCode == 401)
}
