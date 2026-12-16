// ToolAccess — One capability check and schema for discovery and invocation on every transport.
// INVARIANT: A credential identifies one worker. Only the managing phone delegates actions.
// WHY: A caller can retain a stale tool list or supply a hidden view without discovering it.
import BulkheadHealth
import Foundation

extension BallastMCPServer {
    private func definitions(_ grant: AgentGrant) -> [JSONValue] {
        let caps = grant.capabilities
        return (ToolSchemas.healthDefinitions(for: grant) + ToolSchemas.training).filter { tool in
            switch tool.objectValue?["name"]?.stringValue {
            case "read_training": caps.contains(.trainingRead)
            case "preview_training_change", "apply_training_change":
                caps.isSuperset(of: [.trainingRead, .trainingWrite])
            case "read_health":
                hasHealth && !caps.isDisjoint(with: [.recoveryRead, .nutritionRead, .bodyRead, .medicationsRead])
            case "get_workouts": hasHealth && caps.contains(.workoutsRead)
            case "get_sync_status": caps.contains(.settingsRead)
            case "request_ballast_sync": caps.contains(.sync)
            default: false
            }
        }
    }

    func handleAuthorized(_ request: MCPRequest, id: JSONValue, privateHTTP: Bool) async -> MCPResponse {
        let grant = router.agentGrant(agentID: agentID)
        let tools: [JSONValue]
        if let grant, !privateHTTP || grant.allows(.privateAccess) {
            tools = definitions(grant)
        } else {
            tools = []
        }
        if request.method == "tools/list" {
            return MCPResponse(id: id, result: .object(["tools": .array(tools)]))
        }
        guard request.method == "tools/call", let params = request.params?.objectValue,
              let name = params["name"]?.stringValue, let grant,
              let definition = tools.first(where: { $0.objectValue?["name"] == .string(name) }),
              let input = definition.objectValue?["inputSchema"] else {
            return MCPResponse(id: id, error: .init(code: -32602, message: "Tool unavailable"))
        }
        let response = await handleToolCall(id: id, name: name, params: params, input: input, grant: grant)
        guard router.agentGrant(agentID: agentID) == grant else {
            return MCPResponse(id: id, error: .init(code: -32602, message: "Agent permission changed"))
        }
        // The request now carries only a temporary draft ID. The receipt carries the durable change ID.
        if name == "apply_training_change", let result = response.result?.objectValue, result["isError"] == .bool(false),
           let raw = result["structuredContent"]?.objectValue?["id"]?.stringValue, let change = UUID(uuidString: raw) {
            // An unavailable history must never make a successful edit look like a failed call.
            _ = try? router.recordAction(.programme, grant: grant, id: change)
        }
        return response
    }
}
