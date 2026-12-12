// MCPProtocol — MCP 2026-07-28 request metadata and responses across both transports.
// INVARIANT: Metadata selects the wire format. Only the host binds the agent identity.
// WHY: A stateless HTTP client can call tools without first calling server/discover.

import Foundation

extension TelegraphMCPServer {
    static let serverInfo = JSONValue.object(["name": .string(serverName), "version": .string(serverVersion)])
    static let capabilities = JSONValue.object(["tools": .object(["listChanged": .bool(false)])])
}

extension MCPRequest {
    private static let versionKey = "io.modelcontextprotocol/protocolVersion"
    private static let capabilitiesKey = "io.modelcontextprotocol/clientCapabilities"
    private var metadata: [String: JSONValue]? { params?.objectValue?["_meta"]?.objectValue }
    private var version: String? { metadata?[Self.versionKey]?.stringValue }
    var usesModernProtocol: Bool { version == TelegraphMCPServer.modernVersion }

    var protocolError: MCPErrorObject? {
        let invalid = MCPErrorObject(code: -32602, message: "Missing or invalid MCP request metadata")
        if params?.objectValue?["_meta"] != nil && metadata == nil { return invalid }
        guard let version else {
            if method == "server/discover" || metadata?[Self.versionKey] != nil || metadata?[Self.capabilitiesKey] != nil {
                return invalid
            }
            return nil
        }
        guard TelegraphMCPServer.versions.contains(version) else { return Self.unsupported(version) }
        guard usesModernProtocol else { return nil }
        guard metadata?[Self.capabilitiesKey]?.objectValue != nil else { return invalid }
        if let client = metadata?["io.modelcontextprotocol/clientInfo"] {
            guard client.objectValue?["name"]?.stringValue != nil,
                  client.objectValue?["version"]?.stringValue != nil else { return invalid }
        }
        return nil
    }

    private static func unsupported(_ version: String) -> MCPErrorObject {
        MCPErrorObject(code: -32022, message: "Unsupported protocol version", data: .object([
            "requested": .string(version), "supported": .array(TelegraphMCPServer.versions.map(JSONValue.string))
        ]))
    }

    /// Validate mirrored HTTP metadata before any tool dispatch. Earlier clients omit these headers.
    func headerError(_ fields: [String: String]) -> MCPErrorObject? {
        let mismatch = MCPErrorObject(code: -32020, message: "Missing or mismatched MCP request headers")
        let header = fields["mcp-protocol-version"]
        if let version, header != version { return mismatch }
        if let header, !TelegraphMCPServer.versions.contains(header) { return Self.unsupported(header) }
        guard header == TelegraphMCPServer.modernVersion else { return nil }
        guard version != nil else { return .init(code: -32602, message: "Missing MCP protocol version in _meta") }
        guard fields["mcp-method"] == method, Self.headerSafe(method) else { return mismatch }
        if ["tools/call", "prompts/get", "resources/read"].contains(method) {
            let argument = method == "resources/read" ? "uri" : "name"
            guard let raw = fields["mcp-name"], Self.headerSafe(raw),
                  let name = params?.objectValue?[argument]?.stringValue else { return mismatch }
            if raw.hasPrefix("=?base64?"), raw.hasSuffix("?=") {
                guard let bytes = Data(base64Encoded: String(raw.dropFirst(9).dropLast(2))),
                      bytes.elementsEqual(name.utf8) else { return mismatch }
            } else if !raw.utf8.elementsEqual(name.utf8) { return mismatch }
        }
        return nil
    }

    private static func headerSafe(_ text: String) -> Bool {
        text.utf8.allSatisfy { (0x20...0x7e).contains($0) || $0 == 0x09 }
    }
}

extension MCPResponse {
    func completeResult(for method: String) -> MCPResponse {
        guard var fields = result?.objectValue else { return self }
        fields["resultType"] = .string("complete")
        var metadata = fields["_meta"]?.objectValue ?? [:]
        metadata["io.modelcontextprotocol/serverInfo"] = TelegraphMCPServer.serverInfo
        fields["_meta"] = .object(metadata)
        if method == "server/discover" || method == "tools/list" {
            fields["cacheScope"] = .string("private")
            fields["ttlMs"] = .int(0)
        }
        return MCPResponse(id: id, result: .object(fields))
    }
}
