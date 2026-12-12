// StatusTool — preserve the narrow, time-limited change lookup.
// INVARIANT: Discovery and invocation require a live phone grant. Never serialize a receipt.
// WHY: Old status-only grants must never turn into training access.
import Foundation
import BulkheadHealth

extension TelegraphMCPServer {
    private enum Decision: String, CaseIterable { case queued, accepted, revised, rejected }
    static let statusName = "get_training_change_status"
    static let statusTool: JSONValue = .object([
        "name": .string(statusName),
        "description": .string("Check whether your proposed training change is queued, accepted, revised or rejected."),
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

    func statusResponse(id: JSONValue, params: ToolFields) -> MCPResponse {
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
    }
}
