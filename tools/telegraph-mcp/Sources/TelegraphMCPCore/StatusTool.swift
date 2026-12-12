// The private HTTP endpoint can disclose one decision for a fixed caller.
// INVARIANT: Discovery and invocation require a live phone grant. Never serialize a receipt.
// WHY: The normal stdio catalogue includes health data and mutating commands.
import Foundation
import BulkheadHealth

extension TelegraphMCPServer {
    private enum Decision: String, CaseIterable { case queued, accepted, rejected }
    private static let statusName = "get_training_change_status"
    private static let statusTool: JSONValue = .object([
        "name": .string(statusName),
        "description": .string("Check whether your proposed training change is queued, accepted or rejected."),
        "annotations": .object(["readOnlyHint": .bool(true), "idempotentHint": .bool(true)]),
        "inputSchema": .object([
            "type": .string("object"), "additionalProperties": .bool(false),
            "required": .array([.string("change_id")]),
            "properties": .object(["change_id": .object(["type": .string("string"), "format": .string("uuid")])])
        ]),
        "outputSchema": .object([
            "type": .string("object"), "additionalProperties": .bool(false),
            "required": .array([.string("status")]),
            "properties": .object(["status": .object([
                "type": .string("string"), "enum": .array(Decision.allCases.map { .string($0.rawValue) })
            ])])
        ])
    ])

    func statusResponse(_ request: MCPRequest, id: JSONValue) -> MCPResponse {
        let allowed = router.canReadChangeStatus(agentID: agentID)
        switch request.method {
        case "tools/list":
            return MCPResponse(id: id, result: .object(["tools": .array(allowed ? [Self.statusTool] : [])]))
        case "tools/call":
            guard allowed, let params = request.params?.objectValue, params["name"] == .string(Self.statusName) else {
                return MCPResponse(id: id, error: .init(code: -32602, message: "Tool unavailable"))
            }
            guard let args = params["arguments"]?.objectValue, args.count == 1,
                  let raw = args["change_id"]?.stringValue, let change = UUID(uuidString: raw) else {
                return MCPResponse(id: id, error: .init(code: -32602, message: "Expected a change_id UUID"))
            }
            guard let receipt = try? router.trainingReceipt(id: change, agentID: agentID),
                  let status = Decision(rawValue: receipt.status) else {
                return MCPResponse(id: id, result: .object([
                    "content": .array([.object(["type": .string("text"), "text": .string("Change not found")])]),
                    "isError": .bool(true)
                ]))
            }
            return (try? reply(id: id, value: .object(["status": .string(status.rawValue)])))
                ?? MCPResponse(id: id, error: .init(code: -32603, message: "Status unavailable"))
        default:
            return MCPResponse(id: id, error: .init(code: -32601, message: "Method not found"))
        }
    }
}
