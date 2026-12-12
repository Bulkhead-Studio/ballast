// ChatGPTTests — Synthetic public-client flows without network, model usage or user data.
// INVARIANT: Only completed responses may request tools. Revoked requests never continue.
// WHY: A plan limit, cancellation or rejected identity must not become another provider's job.
import Foundation
import Security
import Testing
import BulkheadCore
import BallastMCPCore
@testable import Ballast

private let fixture = ChatGPTRegistration(clientID: "oaiapp_example", callback: "https://client.example/callback")!

@Test func registeredLinksRejectUntrustedInputs() throws {
    for url in ["http://client.example/callback", "https://client.example/", "https://user@client.example/signin",
                "https://client.example/signin?x=1", "https://client.example/signin#x"] {
        #expect(ChatGPTRegistration(clientID: fixture.clientID, callback: url) == nil)
    }
    #expect(ChatGPTRegistration(clientID: "dynamic_agent_client", callback: fixture.callback.absoluteString) == nil)
    let attempt = ChatGPTAttempt(registration: fixture)
    let second = ChatGPTAttempt(registration: fixture)
    #expect(attempt.state != second.state)
    #expect(attempt.nonce != second.nonce)
    let url = try attempt.authorize()
    let params = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
    #expect(url.host == "auth.openai.com")
    #expect(params.contains(URLQueryItem(name: "code_challenge_method", value: "S256")))
    #expect(!params.contains(where: { $0.name == "client_secret" || $0.name == "code_verifier" }))
    let good = "https://client.example/callback?code=example&state=\(attempt.state)"
    #expect(try attempt.code(from: #require(URL(string: good))) == "example")
    for wrong in [good + "&state=x", good + "&code=other", good + "&error=access_denied",
                  good + "&client_id=other", good.replacingOccurrences(of: "client.example", with: "other.example"),
                  good.replacingOccurrences(of: "callback?", with: "other?")] {
        let bad = try #require(URL(string: wrong))
        #expect(throws: ChatGPTError.self) { try attempt.code(from: bad) }
    }
    #expect(throws: ChatGPTError.self) { try second.code(from: #require(URL(string: good))) }
}

@Test func rejectIncompleteResponses() throws {
    var stream = ChatGPTStream()
    try stream.consume(Data("data: {\"type\":\"response.output_text.delta\",\"delta\":\"partial\"}".utf8))
    #expect(throws: ChatGPTError.self) { try stream.result() }
    #expect(throws: ChatGPTError.self) {
        try stream.consume(Data("data: {\"type\":\"response.failed\"}".utf8))
    }
}

private actor RecordingTools {
    var calls = [String]()
    func invoke(_ name: String, _ args: JSONValue) -> String {
        calls.append(name)
        return "sample"
    }
}

private let tools: [JSONValue] = [.object([
    "name": .string("get_training_program"), "description": .string("Read the plan"),
    "inputSchema": .object(["type": .string("object")])
])]
private let call: JSONValue = .object([
    "type": .string("function_call"), "name": .string("get_training_program"),
    "arguments": .string("{}"), "call_id": .string("review"), "namespace": .string("ballast")
])
private let reply: JSONValue = .object(["type": .string("message"), "content": .array([
    .object(["type": .string("output_text"), "text": .string("Ready")])
])])

@Test @MainActor func streamedModelUsesOnlyTheProvidedTools() async throws {
    let recorder = RecordingTools()
    var requests = [JSONValue]()
    let answer = try await ChatGPTConversation.run(prompt: "Review", tools: tools, model: "fixture", send: { payload in
        requests.append(payload)
        let output = requests.count == 1 ? [call] : [reply]
        let envelope: JSONValue = .object(["type": .string("response.completed"), "response": .object(["output": .array(output)])])
        var stream = ChatGPTStream()
        try stream.consume(Data("data: ".utf8) + JSONEncoder().encode(envelope))
        return try stream.result()
    }, invoke: { await recorder.invoke($0, $1) })
    #expect(answer == "Ready")
    #expect(await recorder.calls == ["get_training_program"])
    #expect(requests.count == 2)
    for request in requests {
        let object = try #require(request.objectValue)
        #expect(object["stream"] == .bool(true))
        #expect(object["store"] == .bool(false))
        #expect(object["previous_response_id"] == nil)
        #expect(object["tools"]?.arrayValue?.first?.objectValue?["type"] == .string("namespace"))
    }
    let input = try #require(requests.last?.objectValue?["input"]?.arrayValue)
    #expect(input.contains(call))
    #expect(input.last?.objectValue?["output"] == .string("sample"))
}

@Test @MainActor func ungrantedAndRepeatedCallsAreBlocked() async {
    let recorder = RecordingTools()
    for allowed in [[], tools] {
        await #expect(throws: ChatGPTError.self) {
            try await ChatGPTConversation.run(prompt: "Review", tools: allowed, model: "fixture",
                                               send: { _ in [call] }, invoke: { await recorder.invoke($0, $1) })
        }
    }
    #expect(await recorder.calls == ["get_training_program"])
}

@Test @MainActor func missingApprovalDoesNotStartASession() async throws {
    let client = ChatGPTClient(registration: nil, keychain: InMemoryKeychainStore())
    #expect(!client.isConfigured)
    #expect(!client.isSignedIn)
    await #expect(throws: ChatGPTError.self) { try await client.signIn() }
    await #expect(throws: ChatGPTError.self) {
        try await client.respond(prompt: "Review", tools: tools) { _, _ in Issue.record("No tools"); return "" }
    }
    client.cancel()
    try client.signOut()
}

@Test func onlySignedIdentitiesForTheActiveAttemptAreAccepted() throws {
    let attempt = ChatGPTAttempt(registration: fixture)
    let params = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
                  kSecAttrKeySizeInBits as String: 2048] as [String: Any]
    let key = try #require(SecKeyCreateRandomKey(params as CFDictionary, nil))
    let publicKey = try #require(SecKeyCopyPublicKey(key))
    let keyBytes = try #require(SecKeyCopyExternalRepresentation(publicKey, nil)) as Data
    // PKCS#1 encoding for a generated 2048-bit RSA key with the standard exponent.
    try #require(keyBytes.count == 270)
    func base(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    let keys = try JSONEncoder().encode(["keys": [[
        "kid": "sample", "kty": "RSA", "e": "AQAB", "n": base(keyBytes[9...264])
    ]]])
    let header = base(try JSONEncoder().encode(["kid": "sample", "alg": "RS256"]))
    let now = Date()
    let body = try JSONSerialization.data(withJSONObject: [
        "nonce": attempt.nonce, "iss": ChatGPTAttempt.issuer, "aud": fixture.clientID,
        "sub": "example", "exp": now.timeIntervalSince1970 + 10, "iat": now.timeIntervalSince1970
    ])
    let unsigned = header + "." + base(body)
    let sig = try #require(SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data(unsigned.utf8) as CFData, nil))
    let signed = unsigned + "." + base(sig as Data)
    let verified = try ChatGPTIdentity.validate(token: signed, keys: keys, attempt: attempt, now: now)
    #expect(verified.sub == "example")
    #expect(throws: ChatGPTError.invalidIdentity) {
        try ChatGPTIdentity.validate(token: signed, keys: keys, attempt: attempt, now: now.addingTimeInterval(20))
    }
    #expect(throws: ChatGPTError.invalidIdentity) {
        try ChatGPTIdentity.validate(token: signed, keys: keys, attempt: ChatGPTAttempt(registration: fixture))
    }
    #expect(throws: ChatGPTError.invalidIdentity) {
        try ChatGPTIdentity.validate(token: unsigned + ".AA", keys: keys, attempt: attempt)
    }
}
