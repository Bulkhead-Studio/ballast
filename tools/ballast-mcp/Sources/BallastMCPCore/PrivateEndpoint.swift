// PrivateEndpoint — stateless Streamable HTTP for one fixed Ballast MCP identity.
// INVARIANT: Revalidate the configured origin and agent credential for each request.
// WHY: A private network route alone grants no access to a tool or its data.

import BulkheadHealth
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct HTTPReply: Sendable {
    let status: Int
    let body: Data

    let challenge: String?
    let allow: String

    init(_ status: Int, _ body: Data = Data(), challenge: String? = nil, allow: String = "POST") {
        self.challenge = challenge
        self.allow = allow
        self.status = status
        self.body = body
    }

    var wire: Data {
        var headers = "HTTP/1.1 \(status) \(HTTPURLResponse.localizedString(forStatusCode: status))\r\n"
        if !body.isEmpty { headers += "Content-Type: application/json\r\n" }
        if status == 405 { headers += "Allow: \(allow)\r\n" }
        if let challenge { headers += "WWW-Authenticate: \(challenge)\r\n" }
        else if status == 401 { headers += "WWW-Authenticate: Bearer\r\n" }
        headers += "Cache-Control: no-store\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        return Data(headers.utf8) + body
    }
}

struct PrivateEndpoint: Sendable {
    private let server: BallastMCPServer
    private enum Access: Sendable {
        case file(AgentCredential)
        case oauth(OAuthResource)
    }
    private let access: Access
    private let privateHost: String?
    private static let headerLimit = 16 * 1024
    private static let bodyLimit = 1_048_576

    init(store: any HealthContainerStore, agentID: String, tokenFile: URL?, origin: String?,
         oauthFile: URL? = nil, nudge: (any CloudKitPushCoordinating)? = nil) throws {
        if let origin {
            guard let components = URLComponents(string: origin), let host = components.host,
                  !host.isEmpty, origin == "https://" + host + (components.port.map { ":\($0)" } ?? "") else {
                throw AgentAccessError.invalidArguments("Expected a private HTTPS origin without a path.")
            }
            privateHost = String(origin.dropFirst("https://".count)).lowercased()
        } else {
            privateHost = nil
        }
        if let tokenFile, oauthFile == nil {
            access = .file(try AgentCredential(file: tokenFile, agentID: agentID))
        } else if let oauthFile, tokenFile == nil, let origin, TrainingCalendar.validAgentID(agentID) {
            access = .oauth(try OAuthResource(file: oauthFile, agentID: agentID, origin: origin))
        } else {
            throw AgentAccessError.invalidArguments("Choose a private credential or an OAuth binding and HTTPS origin.")
        }
        server = BallastMCPServer(store: store, cloudKitNudge: nudge, agentID: agentID)
    }

    /// nil requests more bytes. Process one bounded, length-delimited message per connection.
    func respond(to bytes: Data, port: UInt16 = 0) async -> HTTPReply? {
        guard let end = bytes.range(of: Data("\r\n\r\n".utf8)) else {
            return bytes.count > Self.headerLimit ? HTTPReply(413) : nil
        }
        guard end.upperBound <= Self.headerLimit else { return HTTPReply(413) }
        guard let header = String(data: bytes[..<end.lowerBound], encoding: .utf8) else { return HTTPReply(400) }
        let lines = header.components(separatedBy: "\r\n")
        let request = lines[0].split(separator: " ")
        guard request.count == 3, request[2] == "HTTP/1.1" else { return HTTPReply(400) }
        var fields: [String: String] = [:]
        var duplicateMetadata = false
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { return HTTPReply(400) }
            let name = line[..<colon].lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !name.contains(where: \.isWhitespace) else { return HTTPReply(400) }
            if let prior = fields[name] {
                switch name {
                case "accept": fields[name] = prior + "," + value
                case "mcp-method", "mcp-name", "mcp-protocol-version": duplicateMetadata = true
                default: return HTTPReply(400)
                }
            } else {
                fields[name] = value
            }
        }
        let authority = privateHost ?? "127.0.0.1:\(port)"
        let origin = (privateHost == nil ? "http://" : "https://") + authority
        guard fields["host"]?.lowercased() == authority,
              (fields["origin"]?.lowercased() ?? origin) == origin,
              fields["tailscale-funnel-request"] == nil else { return HTTPReply(403) }
        if case .oauth(let resource) = access,
           let reply = resource.metadata(String(request[1]), method: String(request[0])) { return reply }
        guard request[1] == "/mcp" else { return HTTPReply(404) }
        switch access {
        case .file(let credential):
            guard credential.accepts(fields["authorization"]) else { return HTTPReply(401) }
        case .oauth(let resource):
            // Wait for the complete request before making a single introspection call.
            if request[0] != "POST" || fields["authorization"] == nil,
               let refusal = await resource.refusal(fields["authorization"]) { return refusal }
        }
        guard request[0] == "POST" else { return HTTPReply(405) }
        guard fields["transfer-encoding"] == nil,
              let length = fields["content-length"], length.wholeMatch(of: /[0-9]+/) != nil,
              let count = Int(length) else { return HTTPReply(400) }
        guard count <= Self.bodyLimit else { return HTTPReply(413) }
        guard fields["content-type"]?.split(separator: ";").first?.lowercased() == "application/json"
        else { return HTTPReply(415) }
        let accept = (fields["accept"] ?? "").lowercased().split(separator: ",").compactMap {
            $0.split(separator: ";").first?.trimmingCharacters(in: .whitespaces)
        }
        guard accept.contains("application/json"), accept.contains("text/event-stream") else { return HTTPReply(406) }
        let body = bytes[end.upperBound...]
        if body.count < count { return nil }
        guard body.count == count else { return HTTPReply(400) }
        if case .oauth(let resource) = access,
           let refusal = await resource.refusal(fields["authorization"]) { return refusal }
        guard let rpc = try? JSONDecoder().decode(MCPRequest.self, from: body),
              rpc.jsonrpc == "2.0", rpc.params == nil || rpc.params?.objectValue != nil else { return HTTPReply(400) }
        guard let id = rpc.id else {
            if duplicateMetadata || rpc.headerError(fields) != nil { return HTTPReply(400) }
            return HTTPReply(rpc.method.hasPrefix("notifications/") ? 202 : 400)
        }
        guard id.stringValue != nil || id.intValue != nil else { return HTTPReply(400) }
        let error = duplicateMetadata ? MCPErrorObject(code: -32020, message: "Repeated MCP request header")
            : rpc.headerError(fields) ?? rpc.protocolError
        if let error {
            return HTTPReply(400, (try? JSONEncoder().encode(MCPResponse(id: id, error: error))) ?? Data())
        }
        guard let response = await server.handlePrivate(rpc),
              let encoded = try? JSONEncoder().encode(response) else { return HTTPReply(500) }
        let unknownMethod = rpc.usesModernProtocol && response.error?.code == -32601
        return HTTPReply(unknownMethod ? 404 : 200, encoded)
    }
}
