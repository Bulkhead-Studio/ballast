// EmbeddedAgent — In-process client of Ballast MCP for native provider adapters.
// INVARIANT: The catalogue and every call pass through the same grant checks as a Mac request.
// WHY: Background review may inspect a programme, but it cannot approve or apply a change.
import Foundation
import BulkheadHealth

public actor EmbeddedAgent {
    public enum Purpose: Sendable { case conversation, review, estimate }
    public enum Failure: Error, LocalizedError {
        case disabled, denied, limit
        public var errorDescription: String? {
            switch self {
            case .disabled: "The assistant or its permissions changed. Start again."
            case .denied: "This tool is unavailable. Check the assistant’s permissions."
            case .limit: "The tool limit was reached. Try a narrower question."
            }
        }
    }

    private let server: BallastMCPServer
    private let router: BallastCommandRouter
    private let mode: BallastAIMode
    private let purpose: Purpose
    private let grantID: UUID?
    private var calls = 0
    private var available = Set<String>()

    public init(router: BallastCommandRouter, mode: BallastAIMode, purpose: Purpose) {
        self.router = router
        self.mode = mode
        self.purpose = purpose
        self.grantID = router.agentGrant(agentID: AgentGrant.builtInID)?.id
        self.server = BallastMCPServer(inApp: router)
    }

    private func validate() throws {
        try Task.checkCancellation()
        guard mode != .off, try router.store.loadConfig()?.aiMode == mode,
              router.agentGrant(agentID: AgentGrant.builtInID)?.id == grantID else { throw Failure.disabled }
    }

    public func tools() async throws -> [JSONValue] {
        try validate()
        guard purpose != .estimate, grantID != nil else { return [] }
        let response = await server.handle(MCPRequest(jsonrpc: "2.0", id: .int(0), method: "tools/list", params: nil))
        let definitions = response?.result?.objectValue?["tools"]?.arrayValue ?? []
        let selected = definitions.filter { definition in
            guard let name = definition.objectValue?["name"]?.stringValue else { return false }
            // A hosted provider may see only the user-authored programme and selected exercise log.
            if mode == .chatGPT && !Self.programmeTools.contains(name) { return false }
            return purpose != .review || Self.reviewTools.contains(name)
        }
        available = Set(selected.compactMap { $0.objectValue?["name"]?.stringValue })
        return selected
    }

    private static let programmeTools: Set<String> = [
        "get_training_context", "get_training_program", "get_strength_context", "preview_training_change",
        "schedule_watch_workout", "cancel_planned_workout",
        "apply_training_change", "get_training_change_status", "list_planned_workouts"
    ]
    private static let reviewTools: Set<String> = [
        "get_training_context", "get_training_program", "get_strength_context", "get_workouts",
        "get_daily_summary", "get_trends", "explain_recovery", "get_body_trends", "preview_training_change"
    ]

    public func call(_ name: String, arguments: JSONValue) async throws -> String {
        try validate()
        guard available.contains(name), arguments.objectValue != nil else { throw Failure.denied }
        guard calls < 16 else { throw Failure.limit }
        calls += 1
        let request = MCPRequest(jsonrpc: "2.0", id: .int(calls), method: "tools/call",
                                 params: .object(["name": .string(name), "arguments": arguments]))
        let response = await server.handle(request)
        try validate()
        guard let result = response?.result?.objectValue,
              let value = result["structuredContent"] ?? result["content"] else { throw Failure.denied }
        let bytes = try JSONEncoder().encode(value)
        guard bytes.count <= 128_000 else { throw Failure.limit }
        return String(decoding: bytes, as: UTF8.self)
    }
}
