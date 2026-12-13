// ToolAccess — one policy for discovery and invocation on every transport.
// INVARIANT: A credential identifies one server worker. Only the managing phone delegates actions.
// WHY: Authentication alone, cached discovery and client-provided metadata cannot authorize a call.

import BulkheadHealth
import Foundation

extension BallastMCPServer {
    // Like Forepeak's allowed(), check on both list and call. Unclassified tools stay unavailable.
    private func allowed(_ name: String, grant: AgentGrant, config: BallastConfig) -> Bool {
        let caps = grant.capabilities
        switch name {
        case Self.statusName: return caps.contains(.trainingRead)
        case "get_strength_context": return config.scopes.strength && caps.isSuperset(of: [.trainingRead, .strengthRead])
        case "list_planned_workouts": return config.features?.running != false && caps.contains(.trainingRead)
        case "get_training_context", "get_training_program":
            return caps.contains(.trainingRead)
        case "schedule_watch_workout", "cancel_planned_workout":
            return config.features?.running != false && caps.isSuperset(of: [.trainingRead, .trainingWrite])
        case "preview_training_change", "apply_training_change":
            return caps.isSuperset(of: [.trainingRead, .trainingWrite])
        case "get_cockpit_snapshot", "get_trends", "explain_recovery": return caps.contains(.recoveryRead)
        case "get_daily_summary": return !caps.isDisjoint(with: [.recoveryRead, .nutritionRead, .bodyRead])
        case "get_workouts": return caps.contains(.workoutsRead)
        case "annotate_workout": return caps.isSuperset(of: [.workoutsRead, .trainingWrite])
        case "get_body_trends": return caps.contains(.bodyRead)
        case "get_medications": return caps.contains(.medicationsRead)
        case "get_health_conditions": return caps.contains(.recoveryRead)
        case "log_condition_episode":
            return caps.contains(.recoveryRead) &&
                (caps.contains(.journalWrite) || caps.contains(.trainingWrite) || caps.contains(.settingsWrite))
        case "get_ballast_config", "get_sync_status": return caps.contains(.settingsRead)
        case "request_ballast_sync": return caps.contains(.sync)
        case "set_ballast_config": return caps.isSuperset(of: [.settingsRead, .settingsWrite])
        case "get_journal_entries": return config.scopes.journal && caps.contains(.journalRead)
        case "log_journal_entry": return config.scopes.journal && caps.contains(.journalWrite)
        case "remove_journal_tags": return config.scopes.journal && caps.isSuperset(of: [.journalRead, .journalWrite])
        case "get_journal_impacts":
            return config.scopes.journal && caps.contains(.journalRead) &&
                (caps.contains(.recoveryRead) || caps.contains(.bodyRead))
        case "list_meals", "get_nutrition_targets":
            return (config.features?.nutrition ?? .points) == .points && caps.contains(.nutritionRead)
        case "log_meal": return caps.contains(.nutritionWrite)
        case "set_nutrition_targets", "cancel_meal":
            return caps.isSuperset(of: [.nutritionRead, .nutritionWrite])
        default: return false
        }
    }

    func handleAuthorized(_ request: MCPRequest, id: JSONValue, privateHTTP: Bool) async -> MCPResponse {
        let ownTransport = embedded == (agentID == AgentGrant.builtInID)
        let grant = ownTransport ? router.agentGrant(agentID: agentID) : nil
        let config = try? router.store.loadConfig()
        let legacyStatus = ownTransport && privateHTTP && grant == nil && router.canReadChangeStatus(agentID: agentID)
        func permits(_ name: String) -> Bool {
            if legacyStatus { return config?.features?.training != false && name == Self.statusName }
            guard let grant, let config, config.permitsAgent(agentID),
                  !privateHTTP || grant.allows(.privateAccess) else { return false }
            return allowed(name, grant: grant, config: config)
        }
        if request.method == "tools/list" {
            let tools = Self.toolDefinitions().filter {
                guard let name = $0.objectValue?["name"]?.stringValue else { return false }
                return permits(name)
            }
            return MCPResponse(id: id, result: .object(["tools": .array(tools)]))
        }
        guard request.method == "tools/call", let params = request.params?.objectValue,
              let name = params["name"]?.stringValue, permits(name) else {
            return MCPResponse(id: id, error: .init(code: -32602, message: "Tool unavailable"))
        }
        if name == Self.statusName { return statusResponse(id: id, params: params) }
        guard let grant else { return MCPResponse(id: id, error: .init(code: -32602, message: "Tool unavailable")) }
        let response = await handleToolCall(id: id, name: name, params: params, grant: grant)
        if let action = AgentActivity.Action(rawValue: name), action != .refresh,
           response.result?.objectValue?["isError"] == .bool(false) {
            let change = params["arguments"]?.objectValue?["change_id"]?.stringValue.flatMap(UUID.init(uuidString:))
            // An unavailable history must not make a successful edit look like a failed call.
            _ = try? router.recordAction(action, grant: grant, id: change ?? UUID())
        }
        return response
    }
}
