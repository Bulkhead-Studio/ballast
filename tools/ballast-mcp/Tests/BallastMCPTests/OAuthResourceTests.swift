// OAuthResourceTests — exercise discovery and token introspection entirely in memory.
// INVARIANT: A notes token, another client or a valid token alone conveys no health permission.
// WHY: Test with synthetic assertions without contacting an identity provider.
import Foundation
import Testing
import BulkheadHealth
@testable import BallastMCPCore

private struct OAuthFixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let origin = "https://bridge.example"
    var file: URL { root.appendingPathComponent("binding") }

    init() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let record = [
            "issuer": "https://consent.example", "introspectionEndpoint": "https://consent.example/introspect",
            "agentID": "one", "resource": origin + "/mcp", "clientID": "sample", "subject": "owner",
            "resourceClientID": "resource", "resourceClientSecret": UUID().uuidString
        ]
        try JSONEncoder().encode(record).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    func connection(_ overrides: ToolFields = [:]) throws -> OAuthResource {
        let response: ToolFields = [
            "active": .bool(true), "iss": .string("https://consent.example"), "client_id": .string("sample"),
            "scope": .string("other ballast-mcp"), "sub": .string("owner"), "token_type": .string("Bearer"),
            "aud": .string(origin + "/mcp"), "exp": .int(100)
        ]
        let data = try JSONEncoder().encode(response.merging(overrides) { _, new in new })
        return try OAuthResource(file: file, agentID: "one", origin: origin) { request in
            #expect(request.httpMethod == "POST")
            #expect(request.url?.absoluteString == "https://consent.example/introspect")
            #expect(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Basic ") == true)
            #expect(request.httpBody == Data("token_type_hint=access_token&token=demo%2Btest%3D".utf8))
            return data
        }
    }
}

@Test func oauthDiscoveryIsBoundToOnePrivateEndpoint() async throws {
    let f = try OAuthFixture()
    defer { try? FileManager.default.removeItem(at: f.root) }
    let store = CoordinatedContainerFileStore(rootURL: f.root)
    let service = try PrivateEndpoint(store: store, agentID: "one", tokenFile: nil, origin: f.origin, oauthFile: f.file)
    let path = "/.well-known/oauth-protected-resource/mcp"
    let metadata = try #require(await service.respond(to: Data("GET \(path) HTTP/1.1\r\nHost: bridge.example\r\n\r\n".utf8)))
    #expect(metadata.status == 200)
    let fields = try JSONDecoder().decode(ToolFields.self, from: metadata.body)
    #expect(fields["resource"] == .string(f.origin + "/mcp"))
    #expect(fields["authorization_servers"] == .array([.string("https://consent.example")]))
    #expect(fields["scopes_supported"] == .array([.string("ballast-mcp")]))
    #expect(fields.count == 4)
    let challenge = try #require(await service.respond(to: Data("POST /mcp HTTP/1.1\r\nHost: bridge.example\r\n\r\n".utf8)))
    #expect(challenge.status == 401)
    #expect(challenge.challenge?.contains(f.origin + path) == true)
    #expect(throws: (any Error).self) { try OAuthResource(file: f.file, agentID: "two", origin: f.origin) }
    #expect(throws: (any Error).self) { try OAuthResource(file: f.file, agentID: "one", origin: "https://notes.example") }
}

@Test func everyOAuthRequestNeedsTheExactAudienceClientAndSubject() async throws {
    let f = try OAuthFixture()
    defer { try? FileManager.default.removeItem(at: f.root) }
    let now = Date(timeIntervalSince1970: 50)
    let credential = "Bearer demo+test="
    let valid = try f.connection()
    #expect(await valid.refusal(credential, now: now) == nil)
    let invalid: [ToolFields] = [
        ["active": .bool(false)], ["exp": .int(50)], ["nbf": .int(51)], ["iss": .string("https://other.example")],
        ["client_id": .string("unrelated")], ["sub": .string("someone")], ["aud": .string("https://notes.example/mcp")],
        ["aud": .array([.string(f.origin + "/mcp"), .string("https://notes.example/mcp")])],
        ["token_type": .string("refresh_token")]
    ]
    for item in invalid {
        let check = try f.connection(item)
        #expect(await check.refusal(credential, now: now)?.status == 401)
    }
    let missing = try f.connection(["scope": .string("read")])
    #expect(await missing.refusal(credential, now: now)?.status == 403)
    try FileManager.default.removeItem(at: f.file)
    #expect(await valid.refusal(credential, now: now)?.status == 503)
}
