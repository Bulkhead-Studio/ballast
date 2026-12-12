// OAuthResource — a private, single-agent OAuth resource server on the Mac.
// INVARIANT: Pin one issuer, audience, client and subject. No tool body goes to the authorization server.
// WHY: Reuse the owner's OAuth server for consent, PKCE, token rotation and revocation.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct OAuthResource: Sendable {
    private struct Binding: Decodable, Equatable {
        let agentID, resource, issuer, introspectionEndpoint, clientID, subject: String
        let resourceClientID, resourceClientSecret: String
    }

    private struct Token: Decodable {
        let active: Bool
        let iss, sub, client_id, scope, token_type: String?
        let exp, nbf: Int?
        let aud: JSONValue?
    }

    private let binding: Binding
    private let file: URL
    private let endpoint: URL
    private let check: @Sendable (URLRequest) async throws -> Data
    private static let scope = "ballast-mcp"
    private static let paths = ["/.well-known/oauth-protected-resource/mcp", "/.well-known/oauth-protected-resource"]
    private static let invalid = AgentAccessError.invalidArguments("Check private OAuth resource configuration.")

    init(file: URL, agentID: String, origin: String,
         check: @escaping @Sendable (URLRequest) async throws -> Data = OAuthResource.introspect) throws {
        guard let data = AgentCredential.privateData(file, limit: 16_384),
              let b = try? JSONDecoder().decode(Binding.self, from: data),
              b.agentID == agentID, b.resource == origin + "/mcp",
              !b.clientID.isEmpty, !b.subject.isEmpty, !b.resourceClientID.isEmpty, !b.resourceClientSecret.isEmpty,
              let issuer = Self.validHTTPS(b.issuer), let endpoint = Self.validHTTPS(b.introspectionEndpoint),
              issuer.host == endpoint.host, issuer.port == endpoint.port else { throw Self.invalid }
        self.file = file
        self.binding = b
        self.endpoint = endpoint
        self.check = check
    }

    private static func validHTTPS(_ raw: String) -> URL? {
        guard let url = URL(string: raw), url.scheme == "https", url.host?.isEmpty == false,
              url.user == nil, url.password == nil, url.fragment == nil, url.query == nil else { return nil }
        return url
    }

    // Forepeak's root and resource-specific discovery routes, with a Ballast MCP-only audience.
    func metadata(_ path: String, method: String) -> HTTPReply? {
        guard Self.paths.contains(path) else { return nil }
        guard method == "GET" else { return HTTPReply(405, allow: "GET") }
        let fields: JSONValue = .object([
            "resource": .string(binding.resource),
            "authorization_servers": .array([.string(binding.issuer)]),
            "scopes_supported": .array([.string(Self.scope)]),
            "bearer_methods_supported": .array([.string("header")])
        ])
        return HTTPReply(200, (try? JSONEncoder().encode(fields)) ?? Data())
    }

    private func challenge(_ code: Int = 401) -> HTTPReply {
        let url = String(binding.resource.dropLast(4)) + Self.paths[0]
        let message = "Bearer scope=\"\(Self.scope)\", resource_metadata=\"\(url)\""
        return HTTPReply(code, challenge: code == 403 ? message + ", error=\"insufficient_scope\"" : message)
    }

    private static func form(_ text: String) -> String {
        text.utf8.map { byte in
            switch byte {
            case 48...57, 65...90, 97...122, 45, 46, 95, 126: String(UnicodeScalar(byte))
            case 32: "+"
            default: String(format: "%%%02X", byte)
            }
        }.joined()
    }

    func refusal(_ authorization: String?, now: Date = Date()) async -> HTTPReply? {
        guard let parts = authorization?.split(separator: " ", maxSplits: 1), parts.count == 2,
              parts[0].lowercased() == "bearer", !parts[1].isEmpty else { return challenge() }
        // Replacing or removing the binding invalidates the worker until it is restarted.
        guard currentBinding() else { return HTTPReply(503) }
        var request = URLRequest(url: endpoint, timeoutInterval: 6)
        request.httpMethod = "POST"
        let basic = Self.form(binding.resourceClientID) + ":" + Self.form(binding.resourceClientSecret)
        request.setValue("Basic " + Data(basic.utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let fields = [("token_type_hint", "access_token"), ("token", String(parts[1]))]
        let body = fields.map { Self.form($0.0) + "=" + Self.form($0.1) }.joined(separator: "&")
        request.httpBody = Data(body.utf8)
        guard let data = try? await check(request), !Task.isCancelled, currentBinding(),
              let token = try? JSONDecoder().decode(Token.self, from: data) else { return HTTPReply(503) }
        let audience = JSONValue.string(binding.resource)
        let seconds = Int(now.timeIntervalSince1970)
        guard token.active, token.iss == binding.issuer, token.sub == binding.subject,
              token.client_id == binding.clientID, token.token_type?.lowercased() == "bearer",
              token.aud == audience || token.aud == .array([audience]),
              let expiry = token.exp, seconds < expiry, (token.nbf ?? 0) <= seconds else { return challenge() }
        guard token.scope?.split(separator: " ").contains(Substring(Self.scope)) == true else { return challenge(403) }
        return nil
    }

    private func currentBinding() -> Bool {
        guard let data = AgentCredential.privateData(file, limit: 16_384),
              let current = try? JSONDecoder().decode(Binding.self, from: data) else { return false }
        return current == binding
    }

    // Never follow a redirect with introspection credentials. No cookies, cache or shared credentials.
    private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static func introspect(_ request: URLRequest) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        let session = URLSession(configuration: config, delegate: RejectRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 64 * 1024 else { throw invalid }
        return data
    }
}
