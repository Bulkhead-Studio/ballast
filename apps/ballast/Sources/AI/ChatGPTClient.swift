// ChatGPTClient — An explicitly connected ChatGPT plan, isolated to its iPhone OAuth registration.
// INVARIANT: No API key, model identifiers, session credentials or conversation history in preferences.
// WHY: Provider changes cancel both the browser and unfinished actions. Sign-out revokes tokens while retaining OSS client mapping.
import Foundation
import Observation
import BulkheadCore
import BallastMCPCore

private struct ChatGPTGrant: Codable {
    let clientID: String?
    let subject: String
    let email: String?
    let access: String
    let refresh: String
    let expires: Date
    var model: String?

    struct Exchange: Decodable {
        let token_type, access_token: String
        let refresh_token, scope, id_token: String?
        let expires_in: Int

        func validated(clientID: String, previous: ChatGPTGrant?, identity: ChatGPTIdentity?) throws -> ChatGPTGrant {
            let granted = Set((scope ?? "").split(separator: " ").map(String.init))
            if let previous, let identity, identity.sub != previous.subject {
                throw ChatGPTError.invalidIdentity
            }
            let refresh = refresh_token ?? previous?.refresh ?? ""
            guard ChatGPTRegistration.isValidClientID(clientID),
                  (previous != nil && scope == nil) || granted.isSuperset(of: ["chatgpt.tokens.use.direct", "resource.invoke"]),
                  let subject = identity?.sub ?? previous?.subject, token_type.lowercased() == "bearer",
                  !access_token.isEmpty, !refresh.isEmpty, expires_in > 0 else { throw ChatGPTError.noGrant }
            return ChatGPTGrant(clientID: clientID, subject: subject,
                                email: identity?.email_verified == true ? identity?.email : previous?.email,
                                access: access_token, refresh: refresh,
                                expires: Date().addingTimeInterval(TimeInterval(expires_in)), model: previous?.model)
        }
    }
}

private struct OpenSourceRegistration: Codable, Equatable {
    let clientID: String
    let subject: String?
}

enum ChatGPTOAuthRecovery: Equatable, Sendable {
    case clearRegistrationAndDisconnect
    case clearTokensAndDisconnect
    case fail(ChatGPTError)

    private struct ErrorPayload: Decodable { let error: String? }

    private static let terminalRefreshCodes: Set<String> = [
        "invalid_grant", "invalid_refresh_token", "token_expired",
        "refresh_token_expired", "refresh_token_invalidated", "refresh_token_reused"
    ]

    static func classify(statusCode: Int?, body: Data, isRefresh: Bool) -> Self {
        guard let statusCode else { return .fail(.invalidResponse) }
        let code = (try? JSONDecoder().decode(ErrorPayload.self, from: body))?.error
        switch statusCode {
        case 400, 401:
            if code == "invalid_client" {
                return .clearRegistrationAndDisconnect
            }
            if let code, terminalRefreshCodes.contains(code) {
                return isRefresh ? .clearTokensAndDisconnect : .fail(.invalidIdentity)
            }
            if isRefresh {
                return .fail(.unavailable)
            }
            return .fail(.invalidIdentity)
        case 403:
            return .fail(.noGrant)
        case 429:
            return .fail(.rateLimit)
        case 500...599:
            return .fail(.unavailable)
        default:
            return .fail(.invalidResponse)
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
        let slug, display_name: String
        let visibility: String?
        var id: String { slug }
    }

    private static let ossGrantAccount = "ballast.plan.oss"
    private static let ossRegistrationAccount = "ballast.plan.oss.registration"
    private static let ossHostIDAccount = "ballast.plan.oss.host_id"

    private let mode: ChatGPTAuthMode?
    private let keychain: any KeychainStore
    private var account: String {
        switch mode {
        case .registered(let registration): "ballast.plan." + registration.clientID
        case .openSource: Self.ossGrantAccount
        case nil: ""
        }
    }
    private(set) var accountLabel: String?
    private(set) var hasSavedRegistration = false
    private(set) var models: [Model] = []
    private(set) var model: String?
    var isConfigured: Bool { mode != nil }
    var isSignedIn: Bool { accountLabel != nil }
    private(set) var busy = false
    private var attemptID = UUID()
    @ObservationIgnored private var browser: ChatGPTBrowser?
    @ObservationIgnored private var activeLoopback: ChatGPTLoopbackListener?
    @ObservationIgnored private var session: URLSession?

    init(mode: ChatGPTAuthMode? = .current, keychain: (any KeychainStore)? = nil) {
        self.mode = mode
        self.keychain = keychain ?? SecurityKeychainStore(service: Bundle.main.bundleIdentifier ?? "Ballast")
        if let saved = try? credentials() { show(saved) }
        refreshSavedRegistrationState()
    }

    private func refreshSavedRegistrationState() {
        if case .openSource = mode {
            hasSavedRegistration = (try? loadOpenSourceRegistration()) != nil
        } else {
            hasSavedRegistration = false
        }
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

    private func clientID(for grant: ChatGPTGrant) throws -> String {
        if let saved = grant.clientID, ChatGPTRegistration.isValidClientID(saved) { return saved }
        if case .registered(let registration) = mode { return registration.clientID }
        if let reg = try? loadOpenSourceRegistration(), ChatGPTRegistration.isValidClientID(reg.clientID) {
            return reg.clientID
        }
        throw ChatGPTError.disconnected
    }

    private func openSourceHostID() throws -> String {
        if let existing = try keychain.string(forAccount: Self.ossHostIDAccount),
           existing.hasPrefix("urn:uuid:"), existing.count > 9 {
            return existing
        }
        let generated = "urn:uuid:" + UUID().uuidString.lowercased()
        try keychain.setString(generated, forAccount: Self.ossHostIDAccount)
        return generated
    }

    private func loadOpenSourceRegistration() throws -> OpenSourceRegistration? {
        guard let data = try keychain.data(forAccount: Self.ossRegistrationAccount) else { return nil }
        let reg = try JSONDecoder().decode(OpenSourceRegistration.self, from: data)
        guard ChatGPTRegistration.isValidClientID(reg.clientID) else { return nil }
        return reg
    }

    private func saveOpenSourceRegistration(_ registration: OpenSourceRegistration) throws {
        try keychain.setData(JSONEncoder().encode(registration), forAccount: Self.ossRegistrationAccount)
        refreshSavedRegistrationState()
    }

    private func clearOpenSourceRegistration() throws {
        if case .openSource = mode {
            try keychain.delete(account: Self.ossRegistrationAccount)
        }
        refreshSavedRegistrationState()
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
        activeLoopback?.stop()
        activeLoopback = nil
        browser?.cancel()
        browser = nil
        session?.invalidateAndCancel()
        session = nil
        busy = false
    }

    private func clearSessionTokens(clearRegistration: Bool) throws {
        cancel()
        models.removeAll()
        model = nil
        accountLabel = nil
        if !account.isEmpty {
            try keychain.delete(account: account)
        }
        if clearRegistration {
            try clearOpenSourceRegistration()
        }
    }

    /// Clear local access/refresh tokens while retaining the OSS client mapping and host ID for returning sign-in.
    func signOut() throws {
        try clearSessionTokens(clearRegistration: false)
    }

    /// Always remove local session tokens while retaining the OSS client mapping; retry transient revocation errors with backoff.
    func disconnect() async throws {
        let grant = try credentials()
        let revokeClientID = try clientID(for: grant)
        try clearSessionTokens(clearRegistration: false)
        do {
            try await operation { _, id in
                let url = try await discovery(id).revocation_endpoint
                let request = try Self.form(url: url, fields: ["client_id": revokeClientID,
                    "token": grant.refresh, "token_type_hint": "refresh_token"])
                for attempt in 0..<2 {
                    do {
                        _ = try await fetch(request, id)
                        return
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        guard attempt == 0 else { throw error }
                        try await Task.sleep(for: .milliseconds(400))
                        try check(id)
                    }
                }
            }
        } catch { throw ChatGPTError.remoteSignOut }
    }

    private func check(_ id: UUID) throws {
        try Task.checkCancellation()
        if id != attemptID { throw CancellationError() }
    }

    private func operation<T>(_ run: @MainActor (ChatGPTAuthMode, UUID) async throws -> T) async throws -> T {
        guard let mode else { throw ChatGPTError.unregistered }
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
                let result = try await run(mode, id)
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

    func signIn(freshRegistration: Bool = false) async throws {
        try await operation { mode, id in
            guard !isSignedIn else { throw ChatGPTError.busy }
            let metadata = try await discovery(id)
            try check(id)
            let attempt: ChatGPTAttempt
            let loopback: ChatGPTLoopbackListener?
            let savedOSSRegistration: OpenSourceRegistration?
            switch mode {
            case .registered(let registration):
                attempt = ChatGPTAttempt(registration: registration)
                loopback = nil
                savedOSSRegistration = nil
            case .openSource:
                let hostID = try openSourceHostID()
                savedOSSRegistration = freshRegistration ? nil : (try? loadOpenSourceRegistration())
                let listener = ChatGPTLoopbackListener()
                activeLoopback = listener
                let callbackURL = try await listener.start()
                try check(id)
                attempt = try ChatGPTAttempt(openSourceCallback: callbackURL, hostID: hostID,
                                             savedClientID: savedOSSRegistration?.clientID)
                loopback = listener
            }
            defer {
                loopback?.stop()
                if activeLoopback === loopback { activeLoopback = nil }
            }
            try check(id)
            guard let login = ChatGPTBrowser() else { throw ChatGPTError.unavailable }
            browser = login
            let callback = try await login.open(attempt, loopbackListener: loopback)
            try check(id)
            let auth: ChatGPTCallbackResult
            do {
                auth = try attempt.result(from: callback)
            } catch ChatGPTError.invalidClient {
                if !freshRegistration { try? clearOpenSourceRegistration() }
                throw ChatGPTError.invalidClient
            }
            // Persist the issued client_id before code exchange when not overriding an existing saved
            // account registration, so an initial invalid_grant reuses the issued client_id cleanly.
            if case .openSource = mode, !freshRegistration {
                try saveOpenSourceRegistration(OpenSourceRegistration(
                    clientID: auth.clientID, subject: savedOSSRegistration?.subject
                ))
            }
            let token = try await exchange(["client_id": auth.clientID, "grant_type": "authorization_code",
                "redirect_uri": attempt.callback.absoluteString, "code": auth.code, "code_verifier": attempt.verifier],
                id, isRefresh: false)
            guard let jwt = token.id_token, let uri = URL(string: metadata.jwks_uri) else { throw ChatGPTError.invalidIdentity }
            let keys = try await fetch(URLRequest(url: uri), id)
            let identity = try ChatGPTIdentity.validate(token: jwt, keys: keys, attempt: attempt, expectedClientID: auth.clientID)
            if let savedSubject = savedOSSRegistration?.subject, savedOSSRegistration?.clientID == auth.clientID,
               identity.sub != savedSubject {
                throw ChatGPTError.invalidIdentity
            }
            let grant = try token.validated(clientID: auth.clientID, previous: nil, identity: identity)
            if case .openSource = mode {
                try saveOpenSourceRegistration(OpenSourceRegistration(clientID: auth.clientID, subject: identity.sub))
            }
            try save(grant)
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

    private func exchange(_ fields: [String: String], _ id: UUID, isRefresh: Bool) async throws -> ChatGPTGrant.Exchange {
        try check(id)
        var parameters = fields
        parameters["resource"] = ChatGPTAttempt.resource
        let request = try Self.form(url: ChatGPTAttempt.issuer + "/api/accounts/oauth/token", fields: parameters)
        guard let session else { throw CancellationError() }
        let (data, response) = try await session.data(for: request)
        try check(id)
        let status = (response as? HTTPURLResponse)?.statusCode
        if status == 200 {
            return try JSONDecoder().decode(ChatGPTGrant.Exchange.self, from: data)
        }
        switch ChatGPTOAuthRecovery.classify(statusCode: status, body: data, isRefresh: isRefresh) {
        case .clearRegistrationAndDisconnect:
            try? clearSessionTokens(clearRegistration: true)
            throw ChatGPTError.invalidClient
        case .clearTokensAndDisconnect:
            try? clearSessionTokens(clearRegistration: false)
            throw ChatGPTError.disconnected
        case .fail(let error):
            throw error
        }
    }

    private func request(path: String, id: UUID) async throws -> URLRequest {
        try check(id)
        var grant = try credentials()
        let activeClientID = try clientID(for: grant)
        if grant.expires.timeIntervalSinceNow < 45 {
            let token = try await exchange(["grant_type": "refresh_token", "client_id": activeClientID,
                                            "refresh_token": grant.refresh], id, isRefresh: true)
            grant = try token.validated(clientID: activeClientID, previous: grant, identity: nil)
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
        case 401: try clearSessionTokens(clearRegistration: false); throw ChatGPTError.disconnected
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
