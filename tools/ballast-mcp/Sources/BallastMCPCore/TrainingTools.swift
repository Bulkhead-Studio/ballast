// TrainingTools — MCP views of the shared calendar and the phone's change queue.
// INVARIANT: The host fixes the principal. Only the phone commits calendar changes.
// WHY: All clients use the same preview, approval, replay and scheduler rules as the app.

import BulkheadHealth
import Foundation

typealias ToolFields = [String: JSONValue]

struct ToolIssue: Error {
    let code: String
    let field: String
    let message: String

    init(_ field: String, _ message: String, code: String = "invalid_argument") {
        self.field = field
        self.message = message
        self.code = code
    }

    init(_ error: any Error) {
        switch error {
        case let problem as ToolIssue:
            self = problem
        case let problem as TrainingError:
            self.init(problem.field, problem.message, code: problem.code)
        case let problem as AgentAccessError:
            self.init("arguments", problem.localizedDescription)
        default:
            self.init("arguments", "Could not complete this operation.", code: "tool_error")
        }
    }

    var result: JSONValue {
        .object(["error": .object(["code": .string(code), "field": .string(field), "message": .string(message)])])
    }
}

extension BallastMCPServer {
    /// Use an object envelope for structured results. Older clients still read the original JSON text.
    func reply(id: JSONValue, value: JSONValue, isError: Bool = false) throws -> MCPResponse {
        // Identical structured errors (including unknown and foreign changes) need identical text.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let text = String(decoding: try encoder.encode(value), as: UTF8.self)
        return MCPResponse(id: id, result: .object([
            "structuredContent": value,
            "content": .array([.object(["type": .string("text"), "text": .string(text)])]),
            "isError": .bool(isError)
        ]))
    }

    private func wire<T: Encodable>(_ value: T) throws -> JSONValue {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        // Keep ID and IDs as single words on the wire, including affected_ids.
        encoder.keyEncodingStrategy = .custom { path in
            let key = path.last?.stringValue ?? ""
            var name = ""
            for ch in key {
                if ch.isUppercase && name.last?.isLowercase == true { name.append("_") }
                name.append(ch)
            }
            return WireKey(stringValue: name.lowercased())
        }
        return try JSONDecoder().decode(JSONValue.self, from: encoder.encode(value))
    }

    private struct WireKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }

    private func decode<T: Decodable>(_ input: JSONValue) throws -> T {
        let decoder = JSONDecoder()
        // Foundation's convertFromSnakeCase would turn program_id into programId and discard the association.
        decoder.keyDecodingStrategy = .custom { path in
            let parts = path.last?.stringValue.split(separator: "_") ?? []
            let prefix = parts.first.map(String.init) ?? ""
            return WireKey(stringValue: prefix + parts.dropFirst().map { $0 == "id" ? "ID" : $0.capitalized }.joined())
        }
        return try decoder.decode(T.self, from: JSONEncoder().encode(input))
    }

    func trainingTool(_ name: String, _ args: ToolFields, grant: AgentGrant) async throws -> JSONValue {
        switch name {
        case "read_training":
            var filters = args
            let view = filters.removeValue(forKey: "view")?.stringValue ?? "context"
            switch view {
            case "context" where filters.isEmpty:
                return try trainingContext(grant: grant)
            case "program" where filters["status"] == nil:
                return try program(filters, grant: grant)
            case "pending" where filters.keys.allSatisfy({ $0 == "status" }):
                return try plannedWorkouts(filters)
            case "status" where filters.count == 1 && filters["change_id"] != nil:
                // Keep status responses minimal, including identical errors for unknown and foreign IDs.
                guard let change = filters["change_id"]?.stringValue.flatMap(UUID.init(uuidString:)),
                      let receipt = try router.trainingReceipt(id: change, agentID: agentID),
                      ["queued", "accepted", "revised", "rejected"].contains(receipt.status) else {
                    throw ToolIssue("change_id", "Unknown change for this agent", code: "not_found")
                }
                return .object(["status": .string(receipt.status)])
            default:
                throw ToolIssue("view", "Choose context alone, program with filters, pending with optional status, or status with change_id.")
            }
        case "preview_training_change":
            guard let change = args["change_id"]?.stringValue.flatMap(UUID.init(uuidString:)),
                  let revision = args["base_revision"]?.intValue, let input = args["actions"] else {
                throw ToolIssue("arguments", "Supply change_id, base_revision and actions")
            }
            let batch = TrainingBatch(id: change, baseRevision: revision, actions: try decode(input))
            let preview = try router.trainingPreview(batch, agentID: agentID, grantID: grant.id)
            let id = try await drafts.save(batch, digest: preview.digest, grant: grant)
            var fields = try wire(preview).objectValue ?? [:]
            fields["draft_id"] = .string(id.uuidString)
            return .object(fields)
        case "apply_training_change":
            guard let id = args["draft_id"]?.stringValue.flatMap(UUID.init(uuidString:)) else {
                throw ToolIssue("draft_id", "Preview the change first")
            }
            return try await wire(drafts.submit(id, grant: grant, router: router))
        default:
            throw ToolIssue("name", "Unsupported training tool")
        }
    }

    private func trainingContext(grant: AgentGrant) throws -> JSONValue {
        var context = try wire(router.trainingContext(agentID: agentID)).objectValue ?? [:]
        context["agent_id"] = .string(agentID)
        context["actions"] = grant.allows(.trainingWrite) ? context["actions"] : .array([])
        let requireApproval = try router.getConfig().scopes.requireAgentApproval
        context["automatic"] = .bool(grant.allows(.trainingWrite) && !requireApproval)
        if !grant.allows(.settingsRead) { context["last_health_sync"] = nil }
        if !grant.allows(.workoutsRead) {
            for key in ["recent", "upcoming"] {
                context[key] = .array((context[key]?.arrayValue ?? []).map { row in
                    .object(row.objectValue?.filter { $0.key != "workout_id" } ?? [:])
                })
            }
        }
        return .object(context)
    }

    private func program(_ args: ToolFields, grant: AgentGrant) throws -> JSONValue {
        let features = BallastFeatures.bridge
        let calendar = try router.trainingCalendar()
        var output: ToolFields = ["revision": .int(calendar.revision)]
        if let raw = args["change_id"]?.stringValue, let id = UUID(uuidString: raw) {
            guard let receipt = try router.trainingReceipt(id: id, agentID: agentID) else {
                throw ToolIssue("change_id", "Unknown change for this agent", code: "not_found")
            }
            output["receipt"] = try wire(receipt)
            if args.count == 1 {
                output["programs"] = .array([])
                output["sessions"] = .array([])
                output["total"] = .int(0)
                output["offset"] = .int(0)
                return .object(output)
            }
        }
        let programID = args["program_id"]?.stringValue.flatMap(UUID.init(uuidString:))
        let sessionID = args["session_id"]?.stringValue.flatMap(UUID.init(uuidString:))
        let first = args["from_day"]?.stringValue
        let last = args["through_day"]?.stringValue
        if let first, let last, first > last { throw ToolIssue("through_day", "Must be on or after from_day") }
        let detail = args["detail"]?.boolValue ?? (sessionID != nil)
        let offset = args["offset"]?.intValue ?? 0
        let limit = args["limit"]?.intValue ?? 50
        let entries = calendar.entries.filter { entry in
            features.allows(entry.slot) &&
            (programID == nil || entry.slot.programID == programID) &&
            (sessionID == nil || entry.id == sessionID) &&
            (first.map { entry.slot.day >= $0 } ?? true) &&
            (last.map { entry.slot.day <= $0 } ?? true)
        }.sorted {
            ($0.slot.day, $0.slot.time ?? "", $0.slot.order, $0.id.uuidString) <
            ($1.slot.day, $1.slot.time ?? "", $1.slot.order, $1.id.uuidString)
        }
        let page = try entries.dropFirst(offset).prefix(limit).map { entry -> JSONValue in
            let slot = entry.slot
            var row: ToolFields = [
                "id": .string(entry.id.uuidString), "title": .string(slot.title), "day": .string(slot.day),
                "time_zone": .string(slot.timeZone), "activity": .string(slot.activity),
                "status": .string(entry.status.rawValue), "pinned": .bool(entry.pinned),
                "delivery": .string(entry.delivery.rawValue), "watch_completed": .bool(entry.watchCompleted)
            ]
            if let time = slot.time { row["time"] = .string(time) }
            if let id = slot.programID { row["program_id"] = .string(id.uuidString) }
            if let id = slot.seriesID { row["series_id"] = .string(id.uuidString) }
            if grant.allows(.workoutsRead), let id = entry.workoutID { row["workout_id"] = .string(id.uuidString) }
            if detail {
                var plan = try wire(slot).objectValue ?? [:]
                plan["exercises"] = nil
                row["slot"] = .object(plan)
            }
            return .object(row)
        }
        output["programs"] = try wire(calendar.visiblePrograms(for: features).filter { programID == nil || $0.id == programID })
        output["sessions"] = .array(page)
        output["total"] = .int(entries.count)
        output["offset"] = .int(offset)
        if offset + page.count < entries.count { output["next_offset"] = .int(offset + page.count) }
        return .object(output)
    }

    private func plannedWorkouts(_ args: ToolFields) throws -> JSONValue {
        let calendar = try router.trainingCalendar()
        var plans: [UUID: (plan: PlannedWatchWorkout, status: PlannedWorkoutStatus)] = [:]
        for entry in calendar.entries {
            guard BallastFeatures.bridge.allows(entry.slot), let plan = entry.slot.watchPlan else { continue }
            let status: PlannedWorkoutStatus = switch entry.status {
            case .completed: .completed
            case .cancelled, .skipped: .cancelled
            case .planned: entry.delivery == .scheduled ? .scheduled : .pending
            }
            plans[entry.id] = (plan, status)
        }
        let filter = args["status"]?.stringValue
        var changes: [JSONValue] = []
        if filter == nil || filter == "pending" {
            for request in try router.pendingTraining(agentID: agentID) {
                for action in try request.expanded() {
                    guard let id = action.kind == .put ? action.slot?.id : action.id else { continue }
                    var change: ToolFields = ["change_id": .string(request.id.uuidString),
                                              "session_id": .string(id.uuidString), "kind": .string(action.kind.rawValue)]
                    if let day = action.day ?? action.slot?.day { change["day"] = .string(day) }
                    if let time = action.time ?? action.slot?.time { change["time"] = .string(time) }
                    changes.append(.object(change))
                    // Never mark an accepted workout moved or cancelled before the phone decides.
                    if let plan = action.slot?.watchPlan, plans[plan.id] == nil { plans[plan.id] = (plan, .pending) }
                }
            }
        }
        let sorted = plans.values.filter { filter == nil || $0.status.rawValue == filter }
            .sorted { ($0.plan.scheduledFor, $0.plan.id.uuidString) < ($1.plan.scheduledFor, $1.plan.id.uuidString) }
        let encoder = BulkheadHealthCodec.makeEncoder()
        let decoder = JSONDecoder()
        let workouts: [JSONValue] = try sorted.map { item in
            var fields = try decoder.decode(ToolFields.self, from: encoder.encode(item.plan))
            fields["status"] = .string(item.status.rawValue)
            return .object(fields)
        }
        return .object(["workouts": .array(workouts), "changes": .array(changes)])
    }
}
