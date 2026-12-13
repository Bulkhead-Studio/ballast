// ChatGPTTests — Synthetic public-client & OSS loopback flows without external network or user data.
// INVARIANT: Only completed responses may request tools. Revoked requests never continue.
// WHY: A plan limit, cancellation or rejected identity must not become another provider's job.
import Foundation
import Network
import Security
import Testing
import BulkheadCore
import BallastMCPCore
@testable import Ballast

private let fixture = ChatGPTRegistration(clientID: "oaiapp_example", callback: "https://client.example/callback")!

@Test func authModeResolutionCoversOpenSourceAndRegisteredBuilds() throws {
    #expect(ChatGPTAuthMode.resolve(clientID: nil, callback: nil) == .openSource)
    #expect(ChatGPTAuthMode.resolve(clientID: "", callback: "") == .openSource)
    #expect(ChatGPTAuthMode.resolve(clientID: "$(BALLAST_CHATGPT_CLIENT_ID)", callback: "$(BALLAST_CHATGPT_CALLBACK)") == .openSource)
    #expect(ChatGPTAuthMode.resolve(clientID: fixture.clientID, callback: fixture.callback.absoluteString) == .registered(fixture))
    // Misconfigured custom build settings must fail closed instead of silently switching modes.
    #expect(ChatGPTAuthMode.resolve(clientID: fixture.clientID, callback: "") == nil)
    #expect(ChatGPTAuthMode.resolve(clientID: "dynamic_agent_client", callback: fixture.callback.absoluteString) == nil)
    #expect(ChatGPTAuthMode.resolve(clientID: fixture.clientID, callback: "https:") == nil)
}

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
    #expect(!params.contains(where: { $0.name == "client_secret" || $0.name == "code_verifier" || $0.name == "agent_name_hint" }))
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

@Test func openSourceAttemptCoversInitialDynamicRegistrationAndReturningReauth() throws {
    let loopback = try #require(URL(string: "http://127.0.0.1:54321/auth/callback"))
    let hostID = "urn:uuid:00000000-0000-4000-8000-000000000001"
    for badCallback in ["http://localhost:54321/auth/callback", "http://127.0.0.1:54321/callback",
                        "https://127.0.0.1:54321/auth/callback", "http://127.0.0.1/auth/callback"] {
        #expect(throws: ChatGPTError.self) {
            _ = try ChatGPTAttempt(openSourceCallback: try #require(URL(string: badCallback)), hostID: hostID)
        }
    }
    let initial = try ChatGPTAttempt(openSourceCallback: loopback, hostID: hostID)
    let initialParams = try #require(URLComponents(url: try initial.authorize(), resolvingAgainstBaseURL: false)?.queryItems)
    #expect(initialParams.contains(URLQueryItem(name: "client_id", value: "dynamic_agent_client")))
    #expect(initialParams.contains(URLQueryItem(name: "agent_name_hint", value: "Ballast")))
    #expect(initialParams.contains(URLQueryItem(name: "ext_agent_host_id", value: hostID)))
    #expect(initialParams.contains(URLQueryItem(name: "redirect_uri", value: loopback.absoluteString)))

    // Initial registration requires an issued oaiapp_ client_id in the callback.
    let missingClient = try #require(URL(string: "http://127.0.0.1:54321/auth/callback?code=abc&state=\(initial.state)"))
    #expect(throws: ChatGPTError.invalidIdentity) { try initial.result(from: missingClient) }
    let dynamicEcho = try #require(URL(string: "http://127.0.0.1:54321/auth/callback?code=abc&state=\(initial.state)&client_id=dynamic_agent_client"))
    #expect(throws: ChatGPTError.invalidIdentity) { try initial.result(from: dynamicEcho) }
    let issuedURL = try #require(URL(string: "http://127.0.0.1:54321/auth/callback?code=abc&state=\(initial.state)&client_id=oaiapp_issued123"))
    let issued = try initial.result(from: issuedURL)
    #expect(issued == ChatGPTCallbackResult(code: "abc", clientID: "oaiapp_issued123"))

    // Returning reauthorization reuses the saved oaiapp_ client_id and omits agent_name_hint.
    let returning = try ChatGPTAttempt(openSourceCallback: loopback, hostID: hostID, savedClientID: "oaiapp_issued123")
    let returningParams = try #require(URLComponents(url: try returning.authorize(), resolvingAgainstBaseURL: false)?.queryItems)
    #expect(returningParams.contains(URLQueryItem(name: "client_id", value: "oaiapp_issued123")))
    #expect(!returningParams.contains(where: { $0.name == "agent_name_hint" }))
    #expect(returningParams.contains(URLQueryItem(name: "ext_agent_host_id", value: hostID)))

    let returningNoClientParam = try #require(URL(string: "http://127.0.0.1:54321/auth/callback?code=xyz&state=\(returning.state)"))
    #expect(try returning.result(from: returningNoClientParam) == ChatGPTCallbackResult(code: "xyz", clientID: "oaiapp_issued123"))
    let mismatchedClient = try #require(URL(string: "http://127.0.0.1:54321/auth/callback?code=xyz&state=\(returning.state)&client_id=oaiapp_other"))
    #expect(throws: ChatGPTError.invalidIdentity) { try returning.result(from: mismatchedClient) }
    let invalidClientCallback = try #require(URL(string: "http://127.0.0.1:54321/auth/callback?error=invalid_client&state=\(returning.state)"))
    #expect(throws: ChatGPTError.invalidClient) { try returning.result(from: invalidClientCallback) }
    let deniedCallback = try #require(URL(string: "http://127.0.0.1:54321/auth/callback?error=access_denied&state=\(returning.state)"))
    #expect(throws: ChatGPTError.noGrant) { try returning.result(from: deniedCallback) }
}

@Test func oauthRecoveryClassifiesTerminalRefreshAndClientErrorsExplicitly() {
    let invalidClient = Data(#"{"error":"invalid_client"}"#.utf8)
    #expect(ChatGPTOAuthRecovery.classify(statusCode: 400, body: invalidClient, isRefresh: true) == .clearRegistrationAndDisconnect)
    #expect(ChatGPTOAuthRecovery.classify(statusCode: 400, body: invalidClient, isRefresh: false) == .clearRegistrationAndDisconnect)

    for terminal in ["invalid_grant", "invalid_refresh_token", "token_expired",
                     "refresh_token_expired", "refresh_token_invalidated", "refresh_token_reused"] {
        let body = Data("{\"error\":\"\(terminal)\"}".utf8)
        #expect(ChatGPTOAuthRecovery.classify(statusCode: 400, body: body, isRefresh: true) == .clearTokensAndDisconnect)
        #expect(ChatGPTOAuthRecovery.classify(statusCode: 400, body: body, isRefresh: false) == .fail(.invalidIdentity))
    }

    // Non-terminal or unknown 400/5xx during refresh must preserve local credentials.
    #expect(ChatGPTOAuthRecovery.classify(statusCode: 400, body: Data(#"{"error":"temporarily_unavailable"}"#.utf8), isRefresh: true) == .fail(.unavailable))
    #expect(ChatGPTOAuthRecovery.classify(statusCode: 401, body: Data(), isRefresh: true) == .fail(.unavailable))
    #expect(ChatGPTOAuthRecovery.classify(statusCode: 503, body: Data(), isRefresh: true) == .fail(.unavailable))
    #expect(ChatGPTOAuthRecovery.classify(statusCode: 429, body: Data(), isRefresh: true) == .fail(.rateLimit))
    #expect(ChatGPTOAuthRecovery.classify(statusCode: 403, body: Data(), isRefresh: true) == .fail(.noGrant))
}

@Test func loopbackListenerHandlesFragmentedTCPReadsFailureAndCancellation() async throws {
    let listener = ChatGPTLoopbackListener()
    defer { listener.stop() }
    let callbackBase = try await listener.start()
    let port = try #require(callbackBase.port)
    let nwPort = try #require(NWEndpoint.Port(rawValue: UInt16(port)))

    let waiter = Task { try await listener.waitForCallback() }
    let client = NWConnection(host: .ipv4(.loopback), port: nwPort, using: .tcp)
    let queue = DispatchQueue(label: "test.chatgpt.loopback.fragmented")
    defer { client.cancel() }

    try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, Error>) in
        client.stateUpdateHandler = { state in
            switch state {
            case .ready:
                client.stateUpdateHandler = nil
                ready.resume()
            case .failed(let error):
                client.stateUpdateHandler = nil
                ready.resume(throwing: error)
            default:
                break
            }
        }
        client.start(queue: queue)
    }

    let chunks = [
        "GET /auth/call",
        "back?code=frag_code&state=st_frag&client_id=oaiapp_frag123 HTTP/1.1\r\n",
        "Host: 127.0.0.1:\(port)\r\n\r\n"
    ]
    for chunk in chunks {
        try await withCheckedThrowingContinuation { (sent: CheckedContinuation<Void, Error>) in
            client.send(content: Data(chunk.utf8), completion: .contentProcessed { error in
                if let error { sent.resume(throwing: error) } else { sent.resume() }
            })
        }
        try await Task.sleep(for: .milliseconds(10))
    }

    let captured = try await waiter.value
    #expect(captured.absoluteString == "\(callbackBase.absoluteString)?code=frag_code&state=st_frag&client_id=oaiapp_frag123")

    // Stopping or failing a second listener immediately unblocks waiters with the expected error.
    let failing = ChatGPTLoopbackListener()
    _ = try await failing.start()
    let failWaiter = Task { try await failing.waitForCallback() }
    try await Task.sleep(for: .milliseconds(20))
    failing.fail(ChatGPTError.unavailable)
    await #expect(throws: ChatGPTError.unavailable) { _ = try await failWaiter.value }

    let cancelling = ChatGPTLoopbackListener()
    _ = try await cancelling.start()
    let cancelWaiter = Task { try await cancelling.waitForCallback() }
    try await Task.sleep(for: .milliseconds(20))
    cancelWaiter.cancel()
    await #expect(throws: CancellationError.self) { _ = try await cancelWaiter.value }
    cancelling.stop()

    // A waiter that is already cancelled before calling waitForCallback() must return immediately.
    let preCancelled = ChatGPTLoopbackListener()
    _ = try await preCancelled.start()
    let alreadyCancelled = Task<URL, Error> {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await preCancelled.waitForCallback()
    }
    await #expect(throws: CancellationError.self) { _ = try await alreadyCancelled.value }
    preCancelled.stop()
}

@Test func loopbackListenerCapturesCallbackIgnoresOtherPathsAndRedirectsWithoutSecrets() async throws {
    final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
    let listener = ChatGPTLoopbackListener()
    defer { listener.stop() }
    let callbackBase = try await listener.start()
    #expect(callbackBase.scheme == "http")
    #expect(callbackBase.host == "127.0.0.1")
    #expect(callbackBase.path == "/auth/callback")
    let port = try #require(callbackBase.port)
    let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }

    // Stray /favicon.ico probe returns 404 and keeps the listener alive for the real callback.
    let faviconURL = try #require(URL(string: "http://127.0.0.1:\(port)/favicon.ico"))
    let (_, faviconResp) = try await session.data(from: faviconURL)
    #expect((faviconResp as? HTTPURLResponse)?.statusCode == 404)

    let waiter = Task { try await listener.waitForCallback() }
    let hitURL = try #require(URL(string: "\(callbackBase.absoluteString)?code=secret_code&state=st1&client_id=oaiapp_live123"))
    let (_, resp) = try await session.data(from: hitURL)
    let http = try #require(resp as? HTTPURLResponse)
    #expect(http.statusCode == 302)
    let location = try #require(http.value(forHTTPHeaderField: "Location"))
    #expect(location == ChatGPTAttempt.dismissLocation)
    #expect(!location.contains("secret_code"))
    #expect(!location.contains("st1"))

    let captured = try await waiter.value
    #expect(captured == hitURL)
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

@Test @MainActor func signOutClearsTokensWhileRetainingOpenSourceRegistrationAndHostID() throws {
    let keychain = InMemoryKeychainStore(initial: [
        "ballast.plan.oss": #"{"clientID":"oaiapp_saved123","subject":"sub-1","email":"a@example.com","access":"acc","refresh":"ref","expires":4102444800}"#,
        "ballast.plan.oss.registration": #"{"clientID":"oaiapp_saved123","subject":"sub-1"}"#,
        "ballast.plan.oss.host_id": "urn:uuid:00000000-0000-4000-8000-000000000001"
    ])
    let client = ChatGPTClient(mode: .openSource, keychain: keychain)
    #expect(client.isConfigured)
    #expect(client.isSignedIn)
    #expect(client.accountLabel == "a@example.com")

    try client.signOut()
    #expect(!client.isSignedIn)
    #expect(try keychain.data(forAccount: "ballast.plan.oss") == nil)
    #expect(try keychain.data(forAccount: "ballast.plan.oss.registration") != nil)
    #expect(try keychain.string(forAccount: "ballast.plan.oss.host_id") == "urn:uuid:00000000-0000-4000-8000-000000000001")
}

@Test @MainActor func missingApprovalDoesNotStartASession() async throws {
    let client = ChatGPTClient(mode: nil, keychain: InMemoryKeychainStore())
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
    // Verify issued dynamic client_id validation with array audience as well.
    let ossAttempt = try ChatGPTAttempt(openSourceCallback: try #require(URL(string: "http://127.0.0.1:54321/auth/callback")),
                                        hostID: "urn:uuid:00000000-0000-4000-8000-000000000001")
    let ossBody = try JSONSerialization.data(withJSONObject: [
        "nonce": ossAttempt.nonce, "iss": ChatGPTAttempt.issuer, "aud": ["oaiapp_issued123"],
        "sub": "example", "exp": now.timeIntervalSince1970 + 10, "iat": now.timeIntervalSince1970
    ])
    let ossUnsigned = header + "." + base(ossBody)
    let ossSig = try #require(SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data(ossUnsigned.utf8) as CFData, nil))
    let ossSigned = ossUnsigned + "." + base(ossSig as Data)
    let ossVerified = try ChatGPTIdentity.validate(token: ossSigned, keys: keys, attempt: ossAttempt,
                                                   expectedClientID: "oaiapp_issued123", now: now)
    #expect(ossVerified.sub == "example")
    #expect(throws: ChatGPTError.invalidIdentity) {
        try ChatGPTIdentity.validate(token: ossSigned, keys: keys, attempt: ossAttempt, expectedClientID: nil, now: now)
    }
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
