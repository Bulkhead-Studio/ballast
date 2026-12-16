// MCPWorker — Share protocol validation before routing a call to Ballast.
// INVARIANT: A missing Mac app cannot make a production client open a container directly.
// WHY: Handshakes work without data access. Every tool operation goes through the pause gate.
import Foundation
import BulkheadHealth

public enum MCPWorker: Sendable {
    case local(BallastMCPServer)
    #if os(macOS)
    case menu(String)
    #endif

    public init(store: (any HealthContainerStore)?, agentID: String, nudge: (any CloudKitPushCoordinating)? = nil) {
        if let store {
            self = .local(BallastMCPServer(store: store, cloudKitNudge: nudge, agentID: agentID))
        } else {
            #if os(macOS)
            self = .menu(agentID)
            #else
            preconditionFailure("A local store is required on iOS.")
            #endif
        }
    }

    /// Processes a single JSON-RPC 2.0 message and returns an encoded response line (nil for notifications).
    public func handleJSONData(_ data: Data) async -> Data? {
        let request: MCPRequest
        do {
            request = try JSONDecoder().decode(MCPRequest.self, from: data)
        } catch {
            let err = MCPResponse(id: .null, error: MCPErrorObject(code: -32700, message: "Parse error"))
            return try? JSONEncoder().encode(err)
        }

        guard let response = await dispatch(request, privateHTTP: false) else {
            return nil
        }
        return try? JSONEncoder().encode(response)
    }

    func dispatch(_ request: MCPRequest, privateHTTP: Bool) async -> MCPResponse? {
        guard let requestID = request.id else {
            return nil
        }

        guard request.jsonrpc == "2.0", requestID.intValue != nil || requestID.stringValue != nil,
              request.params == nil || request.params?.objectValue != nil else {
            return MCPResponse(id: .null, error: .init(code: -32600, message: "Invalid request"))
        }
        if let error = request.protocolError {
            return MCPResponse(id: requestID, error: error)
        }
        let modern = request.usesModernProtocol
        let response: MCPResponse
        switch request.method {
        case "initialize" where !modern:
            let requested = request.params?.objectValue?["protocolVersion"]?.stringValue ?? ""
            return MCPResponse(id: requestID, result: .object([
                "protocolVersion": .string(BallastMCPServer.legacyVersions.contains(requested) ? requested : BallastMCPServer.protocolVersion),
                "capabilities": BallastMCPServer.capabilities,
                "serverInfo": BallastMCPServer.serverInfo
            ]))
        case "ping" where !modern:
            return MCPResponse(id: requestID, result: .object([:]))
        case "server/discover" where modern:
            response = MCPResponse(id: requestID, result: .object([
                "supportedVersions": .array(BallastMCPServer.versions.map(JSONValue.string)),
                "capabilities": BallastMCPServer.capabilities
            ]))
        case "tools/list", "tools/call":
            switch self {
            case .local(let server):
                response = await server.handleAuthorized(request, id: requestID, privateHTTP: privateHTTP)
            #if os(macOS)
            case .menu(let id):
                return await RippleIPC.send(RippleCall(agentID: id, privateHTTP: privateHTTP, request: request))
            #endif
            }
        default:
            return MCPResponse(id: requestID, error: .init(code: -32601, message: "Method not found"))
        }
        return modern ? response.completeResult(for: request.method) : response
    }
}
