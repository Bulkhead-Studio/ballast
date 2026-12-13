// ChatGPTSignIn — Public-client OAuth with PKCE, verified OpenID identity and OSS loopback registration.
// INVARIANT: Pre-registered builds use their exact associated HTTPS callback; open-source builds use
// dynamic_agent_client with a local 127.0.0.1 loopback listener and persistent opaque ext_agent_host_id.
// WHY: OpenAI offers self-serve ChatGPT plan usage for open-source clients without a partner waitlist.
// https://developers.openai.com/siwc/token-sharing-open-source/sign-in
import AuthenticationServices
import CryptoKit
import Foundation
import Network
import Security
import UIKit

enum ChatGPTError: Error, LocalizedError, Equatable {
    case unregistered, unavailable, busy, invalidIdentity, invalidClient, noGrant, disconnected, rateLimit
    case invalidResponse, unexpectedAction, actionLimit, remoteSignOut

    var errorDescription: String? {
        switch self {
        case .unregistered: "ChatGPT needs an approved iPhone client and callback for this build."
        case .unavailable: "ChatGPT couldn’t connect. Try again when you’re online."
        case .busy: "A ChatGPT request is already running."
        case .invalidIdentity: "Ballast couldn’t verify the account. Sign in again."
        case .invalidClient: "Ballast’s ChatGPT registration expired. Sign in again."
        case .noGrant: "This account or app doesn’t have permission to use a ChatGPT plan."
        case .disconnected: "Connect your ChatGPT account in Ballast settings."
        case .rateLimit: "Check your usage limit in ChatGPT settings."
        case .invalidResponse: "ChatGPT didn’t return a complete response."
        case .unexpectedAction: "ChatGPT requested an unavailable or repeated action."
        case .actionLimit: "The review reached its action limit. Try a smaller request."
        case .remoteSignOut: "Signed out on this iPhone. Disconnect Ballast in ChatGPT settings to confirm remote sign-out."
        }
    }
}

struct ChatGPTRegistration: Sendable, Equatable {
    let clientID: String
    let callback: URL
    let host: String

    static func isValidClientID(_ value: String) -> Bool {
        value.hasPrefix("oaiapp_") && value.count > 7 && !value.contains(where: \.isWhitespace)
    }

    init?(clientID: String?, callback: String?) {
        guard let clientID, Self.isValidClientID(clientID),
              let callback, let url = URL(string: callback, encodingInvalidCharacters: false),
              url.scheme == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.port == nil,
              url.query == nil, url.fragment == nil, url.path.count > 1 else { return nil }
        self.clientID = clientID
        self.callback = url
        self.host = host
    }

    static let current = ChatGPTRegistration(
        clientID: Bundle.main.object(forInfoDictionaryKey: "ChatGPTClientID") as? String,
        callback: Bundle.main.object(forInfoDictionaryKey: "ChatGPTCallbackURL") as? String)
}

enum ChatGPTAuthMode: Sendable, Equatable {
    case registered(ChatGPTRegistration)
    case openSource

    private static func isUnset(_ value: String?) -> Bool {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return true
        }
        return trimmed.hasPrefix("$(") && trimmed.hasSuffix(")")
    }

    static func resolve(clientID: String?, callback: String?) -> Self? {
        if isUnset(clientID) && isUnset(callback) { return .openSource }
        guard let registration = ChatGPTRegistration(clientID: clientID, callback: callback) else { return nil }
        return .registered(registration)
    }

    static let current = resolve(
        clientID: Bundle.main.object(forInfoDictionaryKey: "ChatGPTClientID") as? String,
        callback: Bundle.main.object(forInfoDictionaryKey: "ChatGPTCallbackURL") as? String)
}

struct ChatGPTCallbackResult: Sendable, Equatable {
    let code: String
    let clientID: String
}

private extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    init?(base64URL: String) {
        let base = base64URL.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: base + String(repeating: "=", count: (4 - base.count % 4) % 4))
    }
}

struct ChatGPTAttempt: Sendable {
    static let resource = "https://api.openai.com/v1"
    static let issuer = "https://auth.openai.com"
    static let dynamicClientID = "dynamic_agent_client"
    static let agentNameHint = "Ballast"
    static let loopbackPath = "/auth/callback"
    static let dismissScheme = "ballast"
    static let dismissLocation = "ballast://chatgpt-auth?done=1"

    enum Kind: Sendable, Equatable {
        case registered(ChatGPTRegistration)
        case openSource(callback: URL, hostID: String, savedClientID: String?)
    }

    let kind: Kind
    let state = UUID().uuidString
    let nonce = UUID().uuidString
    let verifier = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).base64URL }

    init(registration: ChatGPTRegistration) {
        self.kind = .registered(registration)
    }

    init(openSourceCallback: URL, hostID: String, savedClientID: String? = nil) throws {
        guard openSourceCallback.scheme == "http",
              openSourceCallback.host == "127.0.0.1",
              let port = openSourceCallback.port, port > 0,
              openSourceCallback.user == nil, openSourceCallback.password == nil,
              openSourceCallback.query == nil, openSourceCallback.fragment == nil,
              openSourceCallback.path == Self.loopbackPath,
              hostID.hasPrefix("urn:uuid:"), hostID.count > 9,
              !hostID.contains(where: \.isWhitespace),
              savedClientID == nil || ChatGPTRegistration.isValidClientID(savedClientID!) else {
            throw ChatGPTError.unregistered
        }
        self.kind = .openSource(callback: openSourceCallback, hostID: hostID, savedClientID: savedClientID)
    }

    var callback: URL {
        switch kind {
        case .registered(let registration): registration.callback
        case .openSource(let callback, _, _): callback
        }
    }

    var expectedClientID: String? {
        switch kind {
        case .registered(let registration): registration.clientID
        case .openSource(_, _, let savedClientID): savedClientID
        }
    }

    func authorize() throws -> URL {
        var url = URLComponents(string: Self.issuer + "/api/accounts/authorize")
        var fields: [(String, String)] = [
            ("redirect_uri", callback.absoluteString),
            ("response_type", "code"),
            ("scope", "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"),
            ("resource", Self.resource),
            ("state", state),
            ("nonce", nonce),
            ("code_challenge_method", "S256"),
            ("code_challenge", Data(SHA256.hash(data: Data(verifier.utf8))).base64URL)
        ]
        switch kind {
        case .registered(let registration):
            fields.insert(("client_id", registration.clientID), at: 0)
        case .openSource(_, let hostID, let savedClientID):
            if let savedClientID {
                fields.insert(("client_id", savedClientID), at: 0)
            } else {
                fields.insert(("client_id", Self.dynamicClientID), at: 0)
                fields.append(("agent_name_hint", Self.agentNameHint))
            }
            fields.append(("ext_agent_host_id", hostID))
        }
        url?.queryItems = fields.map { URLQueryItem(name: $0.0, value: $0.1) }
        guard let destination = url?.url else { throw ChatGPTError.unregistered }
        return destination
    }

    func result(from url: URL) throws -> ChatGPTCallbackResult {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems else { throw ChatGPTError.invalidIdentity }
        components.queryItems = nil
        guard components.url == callback, Set(items.map(\.name)).count == items.count,
              items.first(where: { $0.name == "state" })?.value == state
        else { throw ChatGPTError.invalidIdentity }
        if let oauthError = items.first(where: { $0.name == "error" })?.value {
            if oauthError == "invalid_client" { throw ChatGPTError.invalidClient }
            throw ChatGPTError.noGrant
        }
        guard let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            throw ChatGPTError.invalidIdentity
        }
        let returnedClientID = items.first(where: { $0.name == "client_id" })?.value
        let issuedClientID: String
        if let expected = expectedClientID {
            guard returnedClientID == nil || returnedClientID == expected else {
                throw ChatGPTError.invalidIdentity
            }
            issuedClientID = expected
        } else {
            guard let returnedClientID, ChatGPTRegistration.isValidClientID(returnedClientID) else {
                throw ChatGPTError.invalidIdentity
            }
            issuedClientID = returnedClientID
        }
        return ChatGPTCallbackResult(code: code, clientID: issuedClientID)
    }

    func code(from url: URL) throws -> String {
        try result(from: url).code
    }
}

/// Ephemeral IPv4 loopback-only (`127.0.0.1`) HTTP listener for OpenAI's open-source OAuth callback.
/// Accepts only a single GET on `/auth/callback`, validates path/method, redirects the browser sheet
/// cleanly to `ballast://chatgpt-auth?done=1` without leaking OAuth tokens into the URL scheme, and closes.
final class ChatGPTLoopbackListener: @unchecked Sendable {
    private let queue = DispatchQueue(label: "studio.bulkhead.ballast.chatgpt.loopback")
    private let lock = NSLock()
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var startTimeout: DispatchWorkItem?
    private var readyContinuation: CheckedContinuation<URL, Error>?
    private var callbackContinuation: CheckedContinuation<URL, Error>?
    private var capturedURL: URL?
    private var terminalError: Error?
    private var boundPort: UInt16?
    private var closed = false
    private var callbackWaiterCancelled = false
    private let expectedPath: String
    private let startTimeoutInterval: DispatchTimeInterval

    init(path: String = ChatGPTAttempt.loopbackPath, startTimeout: DispatchTimeInterval = .seconds(5)) {
        self.expectedPath = path
        self.startTimeoutInterval = startTimeout
    }

    var capturedCallbackURL: URL? {
        lock.withLock { capturedURL }
    }

    func start() async throws -> URL {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let params = NWParameters.tcp
                // INVARIANT: Bind exclusively to IPv4 127.0.0.1; do NOT set acceptLocalOnly, which
                // restricts iOS NWListener to local-link LAN interfaces and drops loopback connections.
                params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
                do {
                    let listener = try NWListener(using: params)
                    let timeout = DispatchWorkItem { [weak self] in
                        self?.fail(ChatGPTError.unavailable)
                    }
                    let started: Bool = lock.withLock {
                        guard !closed, terminalError == nil else { return false }
                        self.listener = listener
                        self.readyContinuation = continuation
                        self.startTimeout = timeout
                        return true
                    }
                    guard started else {
                        timeout.cancel()
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    listener.stateUpdateHandler = { [weak self] state in
                        self?.handleListenerState(state)
                    }
                    listener.newConnectionHandler = { [weak self] connection in
                        self?.accept(connection)
                    }
                    queue.asyncAfter(deadline: .now() + startTimeoutInterval, execute: timeout)
                    listener.start(queue: queue)
                } catch {
                    continuation.resume(throwing: ChatGPTError.unavailable)
                }
            }
        } onCancel: {
            self.stop()
        }
    }

    func waitForCallback() async throws -> URL {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let immediate: Result<URL, Error>? = lock.withLock {
                    if let capturedURL { return .success(capturedURL) }
                    if let terminalError { return .failure(terminalError) }
                    if closed || callbackWaiterCancelled || Task.isCancelled {
                        return .failure(CancellationError())
                    }
                    callbackContinuation = continuation
                    return nil
                }
                if let immediate {
                    continuation.resume(with: immediate)
                }
            }
        } onCancel: {
            self.cancelCallbackWaiter()
        }
    }

    private func cancelCallbackWaiter() {
        let cbCont: CheckedContinuation<URL, Error>? = lock.withLock {
            callbackWaiterCancelled = true
            let c = callbackContinuation
            callbackContinuation = nil
            return c
        }
        cbCont?.resume(throwing: CancellationError())
    }

    func stop() {
        close(with: CancellationError())
    }

    func fail(_ error: Error) {
        close(with: error)
    }

    private func close(with error: Error) {
        let (listener, timeout, conns, readyCont, cbCont): (
            NWListener?, DispatchWorkItem?, [NWConnection], CheckedContinuation<URL, Error>?, CheckedContinuation<URL, Error>?
        ) = lock.withLock {
            if closed { return (nil, nil, [], nil, nil) }
            closed = true
            if capturedURL == nil { terminalError = error }
            let l = self.listener
            self.listener = nil
            let t = self.startTimeout
            self.startTimeout = nil
            let c = Array(self.connections.values)
            self.connections.removeAll()
            let r = self.readyContinuation
            self.readyContinuation = nil
            let cb = self.callbackContinuation
            self.callbackContinuation = nil
            return (l, t, c, r, cb)
        }
        timeout?.cancel()
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        for conn in conns { conn.cancel() }
        readyCont?.resume(throwing: error)
        cbCont?.resume(throwing: error)
    }

    private func handleListenerState(_ state: NWListener.State) {
        switch state {
        case .ready:
            let port = lock.withLock { listener?.port?.rawValue }
            guard let port, port > 0,
                  let url = URL(string: "http://127.0.0.1:\(port)\(expectedPath)") else {
                fail(ChatGPTError.unavailable)
                return
            }
            let (timeout, cont): (DispatchWorkItem?, CheckedContinuation<URL, Error>?) = lock.withLock {
                boundPort = port
                let t = startTimeout
                startTimeout = nil
                let c = readyContinuation
                readyContinuation = nil
                return (t, c)
            }
            timeout?.cancel()
            cont?.resume(returning: url)
        case .waiting, .failed:
            fail(ChatGPTError.unavailable)
        case .cancelled:
            stop()
        default:
            break
        }
    }

    private func accept(_ connection: NWConnection) {
        guard case .hostPort(let host, _) = connection.endpoint,
              isLoopbackHost(host) else {
            connection.cancel()
            return
        }
        let id = ObjectIdentifier(connection)
        let allowed: Bool = lock.withLock {
            guard !closed, capturedURL == nil else { return false }
            connections[id] = connection
            return true
        }
        guard allowed else {
            connection.cancel()
            return
        }
        connection.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.drop(connection) }
            if case .cancelled = state { self?.drop(connection) }
        }
        connection.start(queue: queue)
        receive(on: connection, buffer: Data())
    }

    private func isLoopbackHost(_ host: NWEndpoint.Host) -> Bool {
        switch host {
        case .ipv4(let addr):
            addr.rawValue == IPv4Address.loopback.rawValue
        case .ipv6(let addr):
            addr.rawValue == IPv6Address.loopback.rawValue
                || addr.asIPv4?.rawValue == IPv4Address.loopback.rawValue
        case .name(let name, _):
            name == "127.0.0.1" || name == "::1" || name == "localhost"
        @unknown default:
            false
        }
    }

    private func drop(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        _ = lock.withLock { connections.removeValue(forKey: id) }
        connection.stateUpdateHandler = nil
        connection.cancel()
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            if error != nil {
                self.drop(connection)
                return
            }
            var accumulated = buffer
            if let data { accumulated.append(data) }
            if accumulated.count > 16_384 {
                self.sendResponse("HTTP/1.1 413 Payload Too Large\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                                  on: connection) { self.drop(connection) }
                return
            }
            if let headerEnd = accumulated.range(of: Data("\r\n\r\n".utf8)) {
                self.handleHTTPRequest(Data(accumulated[..<headerEnd.lowerBound]), on: connection)
                return
            }
            if isComplete {
                self.drop(connection)
                return
            }
            self.receive(on: connection, buffer: accumulated)
        }
    }

    private func handleHTTPRequest(_ headerData: Data, on connection: NWConnection) {
        guard let headerText = String(data: headerData, encoding: .utf8),
              let requestLine = headerText.split(separator: "\r\n", maxSplits: 1).first else {
            sendResponse("HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                         on: connection) { self.drop(connection) }
            return
        }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2, parts[0] == "GET" else {
            sendResponse("HTTP/1.1 405 Method Not Allowed\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                         on: connection) { self.drop(connection) }
            return
        }
        let target = String(parts[1])
        guard let port = lock.withLock({ boundPort }),
              target.hasPrefix("/"),
              let url = URL(string: "http://127.0.0.1:\(port)\(target)", encodingInvalidCharacters: false),
              url.path == expectedPath else {
            sendResponse("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                         on: connection) { self.drop(connection) }
            return
        }
        let accepted: Bool = lock.withLock {
            guard !closed, capturedURL == nil else { return false }
            capturedURL = url
            return true
        }
        guard accepted else {
            sendResponse("HTTP/1.1 409 Conflict\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                         on: connection) { self.drop(connection) }
            return
        }
        let response = "HTTP/1.1 302 Found\r\nLocation: \(ChatGPTAttempt.dismissLocation)\r\nCache-Control: no-store\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        sendResponse(response, on: connection) { [weak self] in
            guard let self else { return }
            let cbCont: CheckedContinuation<URL, Error>? = self.lock.withLock {
                let c = self.callbackContinuation
                self.callbackContinuation = nil
                return c
            }
            self.drop(connection)
            cbCont?.resume(returning: url)
        }
    }

    private func sendResponse(_ text: String, on connection: NWConnection, completion: @escaping @Sendable () -> Void) {
        connection.send(content: Data(text.utf8), completion: .contentProcessed { _ in
            completion()
        })
    }
}

@MainActor final class ChatGPTBrowser: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let anchor: UIWindow
    private var session: ASWebAuthenticationSession?
    private var callback: CheckedContinuation<URL, Error>?
    private var loopback: ChatGPTLoopbackListener?
    private var loopbackTask: Task<Void, Never>?
    private var capturedLoopbackURL: URL?

    init?(_ app: UIApplication = .shared) {
        guard let window = app.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })?.keyWindow else { return nil }
        anchor = window
        super.init()
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { anchor }

    func open(_ attempt: ChatGPTAttempt, loopbackListener: ChatGPTLoopbackListener? = nil) async throws -> URL {
        let destination = try attempt.authorize()
        guard anchor.isKeyWindow else { throw ChatGPTError.unavailable }
        return try await withCheckedThrowingContinuation { continuation in
            callback = continuation
            loopback = loopbackListener
            capturedLoopbackURL = nil
            let sessionCallback: ASWebAuthenticationSession.Callback
            switch attempt.kind {
            case .registered(let registration):
                sessionCallback = .https(host: registration.host, path: registration.callback.path)
            case .openSource:
                sessionCallback = .customScheme(ChatGPTAttempt.dismissScheme)
            }
            if let loopbackListener {
                loopbackTask = Task { @MainActor [weak self] in
                    do {
                        let url = try await loopbackListener.waitForCallback()
                        guard let self, self.callback != nil else { return }
                        self.capturedLoopbackURL = url
                        // Allow ASWebAuthenticationSession a moment to process the 302 ballast:// dismiss;
                        // if the sheet is still open afterward, close it directly and finish with the captured URL.
                        try? await Task.sleep(for: .milliseconds(350))
                        guard !Task.isCancelled, self.callback != nil else { return }
                        self.finish(with: .success(url))
                    } catch is CancellationError {
                        return
                    } catch {
                        guard let self, self.callback != nil else { return }
                        self.finish(with: .failure(error))
                    }
                }
            }
            let login = ASWebAuthenticationSession(url: destination, callback: sessionCallback) { [weak self] url, _ in
                Task { @MainActor in
                    guard let self, self.callback != nil else { return }
                    switch attempt.kind {
                    case .registered:
                        if let url { self.finish(with: .success(url)) }
                        else { self.finish(with: .failure(CancellationError())) }
                    case .openSource:
                        if let captured = self.capturedLoopbackURL ?? self.loopback?.capturedCallbackURL {
                            self.finish(with: .success(captured))
                        } else if url != nil {
                            self.finish(with: .failure(ChatGPTError.invalidIdentity))
                        } else {
                            self.finish(with: .failure(CancellationError()))
                        }
                    }
                }
            }
            session = login
            login.presentationContextProvider = self
            login.prefersEphemeralWebBrowserSession = true
            if !login.start() { cancel() }
        }
    }

    private func finish(with result: Result<URL, Error>) {
        let cont = callback
        callback = nil
        capturedLoopbackURL = nil
        loopbackTask?.cancel()
        loopbackTask = nil
        loopback?.stop()
        loopback = nil
        let activeSession = session
        session = nil
        activeSession?.cancel()
        cont?.resume(with: result)
    }

    func cancel() {
        finish(with: .failure(CancellationError()))
    }
}

struct ChatGPTIdentity: Decodable {
    let iss: String
    let sub: String
    let aud: [String]
    let azp: String?
    let exp: Double
    let iat: Double
    let nonce: String
    let email: String?
    let email_verified: Bool?

    private enum CodingKeys: String, CodingKey {
        case iss, sub, aud, azp, exp, iat, nonce, email, email_verified
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        iss = try container.decode(String.self, forKey: .iss)
        sub = try container.decode(String.self, forKey: .sub)
        if let single = try? container.decode(String.self, forKey: .aud) {
            aud = [single]
        } else {
            aud = try container.decode([String].self, forKey: .aud)
        }
        azp = try container.decodeIfPresent(String.self, forKey: .azp)
        exp = try container.decode(Double.self, forKey: .exp)
        iat = try container.decode(Double.self, forKey: .iat)
        nonce = try container.decode(String.self, forKey: .nonce)
        email = try container.decodeIfPresent(String.self, forKey: .email)
        email_verified = try container.decodeIfPresent(Bool.self, forKey: .email_verified)
    }

    private struct Header: Decodable { let alg, kid: String }
    private struct Keys: Decodable {
        struct Key: Decodable {
            let kty, kid: String
            let use, alg, n, e: String?
        }
        let keys: [Key]
    }

    static func validate(token: String, keys: Data, attempt: ChatGPTAttempt,
                         expectedClientID: String? = nil, now: Date = .now) throws -> ChatGPTIdentity {
        guard let audience = expectedClientID ?? attempt.expectedClientID,
              ChatGPTRegistration.isValidClientID(audience) else {
            throw ChatGPTError.invalidIdentity
        }
        let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        let decoder = JSONDecoder()
        guard parts.count == 3, let header = Data(base64URL: parts[0]),
              let info = try? decoder.decode(Header.self, from: header), info.alg == "RS256", !info.kid.isEmpty,
              let all = try? decoder.decode(Keys.self, from: keys),
              let claims = Data(base64URL: parts[1]), let signature = Data(base64URL: parts[2]) else {
            throw ChatGPTError.invalidIdentity
        }
        let choices = all.keys.filter { $0.kid == info.kid }
        guard choices.count == 1, let key = choices.first,
              key.kty == "RSA", key.alg == nil || key.alg == info.alg, key.use == nil || key.use == "sig",
              let n = key.n.flatMap({ Data(base64URL: $0) }), (256...1024).contains(n.count),
              let e = key.e.flatMap({ Data(base64URL: $0) }), (1...8).contains(e.count) else {
            throw ChatGPTError.invalidIdentity
        }
        // Security expects a PKCS#1 sequence of two unsigned ASN.1 INTEGERs.
        func der(_ type: UInt8, _ bytes: Data) -> Data {
            var value = bytes
            if type == 2, value.first ?? 0 >= 128 { value.insert(0, at: 0) }
            let count = value.count
            let length: [UInt8] = count < 128 ? [UInt8(count)] : [0x82, UInt8(count >> 8), UInt8(count & 255)]
            return Data([type] + length) + value
        }
        let encoded = der(0x30, der(2, n) + der(2, e))
        let attributes = [kSecAttrKeyClass: kSecAttrKeyClassPublic, kSecAttrKeyType: kSecAttrKeyTypeRSA] as CFDictionary
        guard let rsa = SecKeyCreateWithData(encoded as CFData, attributes, nil),
              SecKeyVerifySignature(rsa, .rsaSignatureMessagePKCS1v15SHA256,
                                    Data((parts[0] + "." + parts[1]).utf8) as CFData, signature as CFData, nil),
              let subject = try? decoder.decode(Self.self, from: claims),
              subject.iss == ChatGPTAttempt.issuer,
              subject.aud.contains(audience),
              subject.aud.count == 1 || subject.azp == audience,
              subject.exp > now.timeIntervalSince1970, subject.iat <= now.timeIntervalSince1970 + 5,
              !subject.sub.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, subject.nonce == attempt.nonce
        else { throw ChatGPTError.invalidIdentity }
        return subject
    }
}
