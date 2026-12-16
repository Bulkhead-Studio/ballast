// BallastMCPServer — Local zero-dependency MCP JSON-RPC 2.0 server connecting paired Health reads and the Watch calendar.
// INVARIANT: Bind the agent at launch. Domain reads and writes go through BallastCommandRouter.
// WHY: External coaches can schedule structured workouts without owning calendar state or Health writes.

import Foundation
import BulkheadCore
import BulkheadHealth

public struct MCPRequest: Codable, Sendable {
    public let jsonrpc: String?
    public let id: JSONValue?
    public let method: String
    public let params: JSONValue?
}

public struct MCPErrorObject: Codable, Equatable, Sendable {
    public let code: Int
    public let message: String
    public let data: JSONValue?

    public init(code: Int, message: String, data: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }
}

public struct MCPResponse: Codable, Equatable, Sendable {
    public let jsonrpc: String
    public let id: JSONValue
    public let result: JSONValue?
    public let error: MCPErrorObject?

    public init(id: JSONValue, result: JSONValue) {
        self.jsonrpc = "2.0"
        self.id = id
        self.result = result
        self.error = nil
    }

    public init(id: JSONValue, error: MCPErrorObject) {
        self.jsonrpc = "2.0"
        self.id = id
        self.result = nil
        self.error = error
    }
}

public actor BallastMCPServer {
    public static let serverName = "ballast-mcp"
    public static let serverVersion = "2.0.0"
    /// Default for clients using the initialize handshake.
    public static let protocolVersion = "2025-11-25"
    public static let modernVersion = "2026-07-28"
    static let legacyVersions = [protocolVersion, "2025-06-18", "2025-03-26"]
    static let versions = [modernVersion] + legacyVersions

    let router: BallastCommandRouter
    let agentID: String
    let hasHealth: Bool
    let drafts: TrainingDrafts

    public init(
        store: any HealthContainerStore,
        cloudKitNudge: (any CloudKitPushCoordinating)? = nil,
        agentID: String = "local",
        hasHealth: Bool = true,
        drafts: TrainingDrafts = TrainingDrafts()
    ) {
        self.hasHealth = hasHealth
        self.drafts = drafts
        self.agentID = agentID
        self.router = BallastCommandRouter(store: store, cloudKitNudge: cloudKitNudge)
    }

    public init(router: BallastCommandRouter, agentID: String = "local") {
        self.agentID = agentID
        self.hasHealth = true
        self.drafts = TrainingDrafts()
        self.router = router
    }

    public func handleJSONData(_ data: Data) async -> Data? {
        await MCPWorker.local(self).handleJSONData(data)
    }

    public func handle(_ request: MCPRequest) async -> MCPResponse? {
        await MCPWorker.local(self).dispatch(request, privateHTTP: false)
    }

    func handlePrivate(_ request: MCPRequest) async -> MCPResponse? {
        await MCPWorker.local(self).dispatch(request, privateHTTP: true)
    }

    // MARK: - Tool Dispatch

    func handleToolCall(id: JSONValue, name: String, params: ToolFields, input: JSONValue, grant: AgentGrant) async -> MCPResponse {
        do {
            guard let args = (params["arguments"] ?? .object([:])).objectValue else {
                throw ToolIssue("arguments", "Expected an object")
            }
            try ToolSchemas.check(.object(args), against: input, field: "arguments")
            if ToolSchemas.trainingNames.contains(name) {
                let value = try await trainingTool(name, args, grant: grant)
                return try reply(id: id, value: value)
            }
            switch name {
            case "read_health":
                return try reply(id: id, value: readHealth(args, grant: grant))
            case "get_workouts":
                let workouts = try toolGetWorkouts(args: args)
                let data = try JSONDecoder().decode(JSONValue.self, from: Data(workouts.utf8))
                return MCPResponse(id: id, result: .object([
                    "structuredContent": .object(["items": data]),
                    "content": .array([.object(["type": .string("text"), "text": .string(workouts)])]),
                    "isError": .bool(false)
                ]))
            case "request_ballast_sync":
                guard let changeID = args["change_id"]?.stringValue.flatMap(UUID.init(uuidString:)) else {
                    throw ToolIssue("change_id", "Supply a stable request UUID")
                }
                let date = try await router.requestSync(id: changeID, grant: grant)
                return try reply(id: id, value: .object(["requestedAt": .string(ISO8601DateFormatter().string(from: date))]))
            case "get_sync_status":
                return try reply(id: id, value: syncStatus(grant, includeConfig: args["include_config"] == .bool(true)))
            default:
                throw ToolIssue("name", "Tool unavailable")
            }
        } catch {
            let issue = ToolIssue(error)
            return (try? reply(id: id, value: issue.result, isError: true))
                ?? MCPResponse(id: id, error: MCPErrorObject(code: -32603, message: "Cannot encode error"))
        }
    }

    // MARK: - Status and recorded workouts

    private func syncStatus(_ grant: AgentGrant, includeConfig: Bool) throws -> JSONValue {
        let config = try router.getConfig()
        // A successfully delivered snapshot tells us nothing about the phone's current lock state.
        var fields: ToolFields = ["snapshotAvailable": .bool(hasHealth)]
        if includeConfig {
            fields["config"] = try JSONDecoder().decode(JSONValue.self, from: BulkheadHealthCodec.makeEncoder().encode(config))
        }
        guard hasHealth else { return .object(fields) }
        if let date = try router.store.loadSyncStatus()?.lastSuccessAt {
            fields["lastSuccessAt"] = .string(ISO8601DateFormatter().string(from: date))
        }
        if grant.allows(.workoutsRead) {
            let allWorkoutsPermitted = config.features?.readsAllSports ?? true
            let count = allWorkoutsPermitted
                ? try router.store.countWorkouts()
                : try permittedWorkouts(router.workouts(limit: nil)).count
            fields["workoutsOnDisk"] = .int(count)
        }
        if grant.allows(.recoveryRead) {
            fields["dailyDaysOnDisk"] = .int(try router.store.countDailySummaries())
        }
        return .object(fields)
    }

    private func permittedWorkouts(_ records: [WorkoutDeltaRecord]) throws -> [WorkoutDeltaRecord] {
        guard let features = try router.getConfig().features else { return records }
        return records.filter { features.includes($0) }
    }

    private func toolGetWorkouts(args: ToolFields) throws -> String {
        let offset = args["offset"]?.intValue ?? 0
        let pageLimit = args["limit"]?.intValue ?? 25
        let days = args["days"]?.intValue
        let activityType = args["activity_type"]?.stringValue
        let includeSegments = args["include_segments"]?.boolValue ?? true
        let features = try router.getConfig().features

        let matches: [WorkoutDeltaRecord]
        if let execution = args["execution_id"]?.stringValue.flatMap(UUID.init(uuidString:)) {
            if offset == 0, let record = try router.workout(id: execution, includeSegments: includeSegments) {
                let filterActivity = activityType?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                let matchesActivity = filterActivity.map { $0.isEmpty || record.activityType.lowercased() == $0 } ?? true
                let matchesDays: Bool = {
                    guard let days, days > 0,
                          let since = Calendar.current.date(byAdding: .day, value: -days, to: Date()) else {
                        return true
                    }
                    return record.start >= since
                }()
                let matchesFeatures = features.map { $0.includes(record) } ?? true
                matches = (matchesActivity && matchesDays && matchesFeatures) ? [record] : []
            } else {
                matches = []
            }
        } else {
            let (sum, overflow) = offset.addingReportingOverflow(pageLimit)
            let fetchLimit: Int? = overflow ? nil : sum
            let featureFilter: (@Sendable (WorkoutDeltaRecord) -> Bool)?
            if let features, !features.readsAllSports {
                featureFilter = { features.includes($0) }
            } else {
                featureFilter = nil
            }
            let workouts = try router.workouts(
                days: days,
                activityType: activityType,
                limit: fetchLimit,
                includeSegments: includeSegments,
                matching: featureFilter
            )
            matches = Array(workouts.dropFirst(offset).prefix(pageLimit))
        }

        return try encodePretty(matches)
    }

    private func encodePretty<T: Encodable>(_ value: T) throws -> String {
        let data = try BulkheadHealthCodec.makeEncoder().encode(value)
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    // MARK: - MCP Tool Schema Registry

    public static func toolDefinitions() -> [JSONValue] {
        ToolSchemas.healthDefinitions + ToolSchemas.training
    }
}

public enum AgentAccessError: Error, LocalizedError, Sendable {
    case invalidArguments(String)

    public var errorDescription: String? {
        switch self {
        case .invalidArguments(let msg): return msg
        }
    }
}
