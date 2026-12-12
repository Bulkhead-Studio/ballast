// ChatGPTClient — An explicitly connected ChatGPT plan, isolated to its iPhone app registration.
// INVARIANT: No API key, model identifiers, session credentials or conversation history in preferences.
// WHY: Provider changes cancel both the browser and unfinished actions. Sign-out clears the Keychain.
import Foundation
import Observation
import BulkheadCore
import BallastMCPCore

private struct ChatGPTGrant: Codable {
    let subject: String
    let email: String?
    let access: String
    let refresh: String
    let expires: Date
    var model: String?

    struct Exchange: Decodable {
        let token_type, access_token, refresh_token: String
        let scope, id_token: String?
        let expires_in: Int

        func validated(previous: ChatGPTGrant?, identity: ChatGPTIdentity?) throws -> ChatGPTGrant {
            let granted = Set((scope ?? "").split(separator: " ").map(String.init))
            guard (previous != nil && scope == nil) || granted.isSuperset(of: ["chatgpt.tokens.use.direct", "resource.invoke"]),
                  let subject = identity?.sub ?? previous?.subject, token_type.lowercased() == "bearer",
                  !access_token.isEmpty, !refresh_token.isEmpty, expires_in > 0 else { throw ChatGPTError.noGrant }
            return ChatGPTGrant(subject: subject, email: identity?.email_verified == true ? identity?.email : previous?.email,
                                access: access_token, refresh: refresh_token,
                                expires: Date().addingTimeInterval(TimeInterval(expires_in)), model: previous?.model)
        }
    }
}

private final class NoChatGPTRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor @Observable final class ChatGPTClient {
    struct Model: Codable, Identifiable {
        let slug, display_name, visibility: String
        var id: String { slug }
    }
    private let registration: ChatGPTRegistration?
    private let keychain: any KeychainStore
    private var account: String { "ballast.plan." + (registration?.clientID ?? "") }
    private(set) var accountLabel: String?
    private(set) var models: [Model] = []
    private(set) var model: String?
    var isConfigured: Bool { registration != nil }
    var isSignedIn: Bool { accountLabel != nil }
    private(set) var busy = false
    private var attemptID = UUID()
    @ObservationIgnored private var browser: ChatGPTBrowser?
    @ObservationIgnored private var session: URLSession?

    init(registration: ChatGPTRegistration? = .current, keychain: (any KeychainStore)? = nil) {
        self.registration = registration
        self.keychain = keychain ?? SecurityKeychainStore(service: Bundle.main.bundleIdentifier ?? "Ballast")
        if let saved = try? credentials() { show(saved) }
    }

    private func show(_ grant: ChatGPTGrant) {
        accountLabel = grant.email ?? "ChatGPT account"
        model = grant.model
    }

    private func credentials() throws -> ChatGPTGrant {
        guard isConfigured else { throw ChatGPTError.unregistered }
        guard let data = try keychain.data(forAccount: account) else { throw ChatGPTError.disconnected }
        return try JSONDecoder().decode(ChatGPTGrant.self, from: data)
    }

    private func save(_ grant: ChatGPTGrant) throws {
        try keychain.setData(JSONEncoder().encode(grant), forAccount: account)
        show(grant)
    }

    func selectModel(_ slug: String) throws {
        guard !busy, models.contains(where: { $0.slug == slug }) else { throw ChatGPTError.busy }
        var grant = try credentials()
        grant.model = slug
        try save(grant)
    }

    func cancel() {
        attemptID = UUID()
        browser?.cancel()
        browser = nil
        session?.invalidateAndCancel()
        session = nil
        busy = false
    }

    func signOut() throws {
        cancel()
        models.removeAll()
        model = nil
        accountLabel = nil
        try keychain.delete(account: account)
    }

    /// Always remove local credentials. Surface an unconfirmed remote revocation explicitly.
    func disconnect() async throws {
        let grant = try credentials()
        try signOut()
        do {
            try await operation { registration, id in
                let url = try await discovery(id).revocation_endpoint
                let request = try Self.form(url: url, fields: ["client_id": registration.clientID,
                    "token": grant.refresh, "token_type_hint": "refresh_token"])
                _ = try await fetch(request, id)
            }
        } catch { throw ChatGPTError.remoteSignOut }
    }

    private func check(_ id: UUID) throws {
        try Task.checkCancellation()
        if id != attemptID { throw CancellationError() }
    }

    private func operation<T>(_ run: @MainActor (ChatGPTRegistration, UUID) async throws -> T) async throws -> T {
        guard let registration else { throw ChatGPTError.unregistered }
        guard !busy else { throw ChatGPTError.busy }
        let id = UUID()
        attemptID = id
        busy = true
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 120
        session = URLSession(configuration: config, delegate: NoChatGPTRedirects(), delegateQueue: nil)
        defer { if id == attemptID { cancel() } }
        return try await withTaskCancellationHandler {
            try check(id)
            do {
                let result = try await run(registration, id)
                try check(id)
                return result
            } catch is CancellationError { throw CancellationError() }
            catch let error as ChatGPTError { throw error }
            catch { throw ChatGPTError.unavailable }
        } onCancel: {
            Task { @MainActor in if self.attemptID == id { self.cancel() } }
        }
    }

    private struct Discovery: Decodable {
        let issuer, authorization_endpoint, token_endpoint, jwks_uri, revocation_endpoint: String
    }

    private func discovery(_ id: UUID) async throws -> Discovery {
        let issuer = ChatGPTAttempt.issuer
        let result = try await fetch(URLRequest(url: URL(string: issuer + "/.well-known/openid-configuration")!), id)
        let metadata = try JSONDecoder().decode(Discovery.self, from: result)
        guard metadata.issuer == issuer, metadata.authorization_endpoint == issuer + "/api/accounts/authorize",
              metadata.token_endpoint == issuer + "/api/accounts/oauth/token",
              metadata.jwks_uri == issuer + "/.well-known/jwks.json",
              metadata.revocation_endpoint.hasPrefix(issuer + "/") else { throw ChatGPTError.invalidIdentity }
        return metadata
    }

    func signIn() async throws {
        try await operation { registration, id in
            guard !isSignedIn else { throw ChatGPTError.busy }
            let metadata = try await discovery(id)
            let attempt = ChatGPTAttempt(registration: registration)
            guard let login = ChatGPTBrowser() else { throw ChatGPTError.unavailable }
            browser = login
            let callback = try await login.open(attempt)
            try check(id)
            let code = try attempt.code(from: callback)
            let token = try await exchange(["client_id": registration.clientID, "grant_type": "authorization_code",
                "redirect_uri": registration.callback.absoluteString, "code": code, "code_verifier": attempt.verifier], id)
            guard let jwt = token.id_token, let uri = URL(string: metadata.jwks_uri) else { throw ChatGPTError.invalidIdentity }
            let keys = try await fetch(URLRequest(url: uri), id)
            let identity = try ChatGPTIdentity.validate(token: jwt, keys: keys, attempt: attempt)
            try save(token.validated(previous: nil, identity: identity))
            try await loadModels(id)
        }
    }

    private static func form(url: String, fields: [String: String]) throws -> URLRequest {
        guard let destination = URL(string: url), destination.scheme == "https", destination.host == "auth.openai.com"
        else { throw ChatGPTError.invalidIdentity }
        var request = URLRequest(url: destination)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        request.httpBody = try Data(fields.map { key, value in
            guard let escaped = value.addingPercentEncoding(withAllowedCharacters: allowed) else { throw ChatGPTError.invalidIdentity }
            return key + "=" + escaped
        }.joined(separator: "&").utf8)
        return request
    }

    private func exchange(_ fields: [String: String], _ id: UUID) async throws -> ChatGPTGrant.Exchange {
        var parameters = fields
        parameters["resource"] = ChatGPTAttempt.resource
        let request = try Self.form(url: ChatGPTAttempt.issuer + "/api/accounts/oauth/token", fields: parameters)
        let data = try await fetch(request, id)
        return try JSONDecoder().decode(ChatGPTGrant.Exchange.self, from: data)
    }

    private func request(path: String, id: UUID) async throws -> URLRequest {
        try check(id)
        var grant = try credentials()
        if grant.expires.timeIntervalSinceNow < 45, let registration {
            let token = try await exchange(["grant_type": "refresh_token", "client_id": registration.clientID,
                                            "refresh_token": grant.refresh], id)
            grant = try token.validated(previous: grant, identity: nil)
            try save(grant)
        }
        var request = URLRequest(url: URL(string: ChatGPTAttempt.resource + path)!)
        request.setValue("Bearer " + grant.access, forHTTPHeaderField: "Authorization")
        return request
    }

    private func validate(_ response: URLResponse, _ id: UUID) throws {
        try check(id)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return
        case 401: try signOut(); throw ChatGPTError.disconnected
        case 403: throw ChatGPTError.noGrant
        case 429: throw ChatGPTError.rateLimit
        default: throw ChatGPTError.invalidResponse
        }
    }

    private func fetch(_ request: URLRequest, _ id: UUID) async throws -> Data {
        try check(id)
        guard let session else { throw CancellationError() }
        let (data, response) = try await session.data(for: request)
        try validate(response, id)
        return data
    }

    func refreshModels() async throws { try await operation { _, id in try await loadModels(id) } }

    private func loadModels(_ id: UUID) async throws {
        struct Catalogue: Decodable { let models: [Model] }
        let data = try await fetch(request(path: "/models", id: id), id)
        models = try JSONDecoder().decode(Catalogue.self, from: data).models.filter { $0.visibility == "list" }
        guard let first = models.first else { throw ChatGPTError.noGrant }
        var grant = try credentials()
        if !models.contains(where: { $0.id == grant.model }) {
            grant.model = first.id
            try save(grant)
        }
    }

    func respond(prompt: String, tools: [JSONValue], invoke: @escaping ChatGPTConversation.ToolCall) async throws -> String {
        try await operation { _, id in
            if models.isEmpty { try await loadModels(id) }
            guard let model else { throw ChatGPTError.noGrant }
            return try await ChatGPTConversation.run(prompt: prompt, tools: tools, model: model, send: { body in
                var query = try await self.request(path: "/responses", id: id)
                query.httpMethod = "POST"
                query.setValue("application/json", forHTTPHeaderField: "Content-Type")
                query.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                query.httpBody = try JSONEncoder().encode(body)
                guard let session = self.session else { throw CancellationError() }
                let (bytes, response) = try await session.bytes(for: query)
                try self.validate(response, id)
                var stream = ChatGPTStream()
                var size = 0
                for try await line in bytes.lines {
                    try self.check(id)
                    size += line.utf8.count
                    guard size <= 8_388_608 else { throw ChatGPTError.actionLimit }
                    try stream.consume(Data(line.utf8))
                }
                try self.check(id)
                return try stream.result()
            }, invoke: { [weak self] tool, args in
                guard let self else { throw CancellationError() }
                try await self.check(id)
                return try await invoke(tool, args)
            })
        }
    }
}
