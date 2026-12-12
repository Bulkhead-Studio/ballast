// PrivateEndpoint — stateless Streamable HTTP for one fixed Telegraph identity.
// INVARIANT: Only authenticated JSON-RPC requests on the configured origin reach the status tool.
// WHY: Private routing does not convey permission to use the Mac's stdio tools.

import BulkheadHealth
import Foundation

struct HTTPReply: Sendable {
    let status: Int
    let body: Data

    init(_ status: Int, _ body: Data = Data()) {
        self.status = status
        self.body = body
    }

    var wire: Data {
        var headers = "HTTP/1.1 \(status) \(HTTPURLResponse.localizedString(forStatusCode: status))\r\n"
        if !body.isEmpty { headers += "Content-Type: application/json\r\n" }
        if status == 405 { headers += "Allow: POST\r\n" }
        if status == 401 { headers += "WWW-Authenticate: Bearer\r\n" }
        headers += "Cache-Control: no-store\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        return Data(headers.utf8) + body
    }
}

struct PrivateEndpoint: Sendable {
    private let server: TelegraphMCPServer
    private let credential: AgentCredential
    private let privateHost: String?
    private static let headerLimit = 16 * 1024
    private static let bodyLimit = 1_048_576

    init(store: any HealthContainerStore, agentID: String, tokenFile: URL, origin: String?) throws {
        if let origin {
            guard let components = URLComponents(string: origin), let host = components.host,
                  !host.isEmpty, origin == "https://" + host + (components.port.map { ":\($0)" } ?? "") else {
                throw TelegraphError.invalidArguments("Expected a private HTTPS origin without a path.")
            }
            privateHost = String(origin.dropFirst("https://".count)).lowercased()
        } else {
            privateHost = nil
        }
        credential = try AgentCredential(file: tokenFile, agentID: agentID)
        server = TelegraphMCPServer(store: store, agentID: agentID)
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
        guard request[1] == "/mcp" else { return HTTPReply(404) }
        var fields: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { return HTTPReply(400) }
            let name = line[..<colon].lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !name.contains(where: \.isWhitespace),
                  fields.updateValue(value, forKey: name) == nil else { return HTTPReply(400) }
        }
        let authority = privateHost ?? "127.0.0.1:\(port)"
        let origin = (privateHost == nil ? "http://" : "https://") + authority
        guard fields["host"]?.lowercased() == authority,
              (fields["origin"]?.lowercased() ?? origin) == origin,
              fields["tailscale-funnel-request"] == nil else { return HTTPReply(403) }
        guard credential.accepts(fields["authorization"]) else { return HTTPReply(401) }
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
        if let version = fields["mcp-protocol-version"], !TelegraphMCPServer.versions.contains(version) {
            return HTTPReply(400)
        }
        let body = bytes[end.upperBound...]
        if body.count < count { return nil }
        guard body.count == count, let rpc = try? JSONDecoder().decode(MCPRequest.self, from: body),
              rpc.jsonrpc == "2.0", rpc.params == nil || rpc.params?.objectValue != nil else { return HTTPReply(400) }
        guard let id = rpc.id else {
            return HTTPReply(rpc.method.hasPrefix("notifications/") ? 202 : 400)
        }
        guard id.stringValue != nil || id.intValue != nil else { return HTTPReply(400) }
        guard let response = await server.handlePrivate(rpc),
              let encoded = try? JSONEncoder().encode(response) else { return HTTPReply(500) }
        return HTTPReply(200, encoded)
    }
}
