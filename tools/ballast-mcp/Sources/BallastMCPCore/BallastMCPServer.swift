// BallastMCPServer — Local zero-dependency MCP JSON-RPC 2.0 server bridging iCloud Ballast data & agents.
// INVARIANT: Bind the agent at launch. Domain reads and writes go through BallastCommandRouter.
// WHY: External coaches can plan mixed training weeks without owning calendar state or Health writes.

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
    public static let serverVersion = "0.8.0"
    /// Default for clients using the initialize handshake.
    public static let protocolVersion = "2025-11-25"
    public static let modernVersion = "2026-07-28"
    static let legacyVersions = [protocolVersion, "2025-06-18", "2025-03-26"]
    static let versions = [modernVersion] + legacyVersions

    let router: BallastCommandRouter
    let agentID: String
    let embedded: Bool

    public init(inApp router: BallastCommandRouter) {
        self.router = router
        self.agentID = AgentGrant.builtInID
        self.embedded = true
    }

    public init(
        store: any HealthContainerStore,
        cloudKitNudge: (any CloudKitPushCoordinating)? = nil,
        agentID: String = "local"
    ) {
        self.embedded = false
        self.agentID = agentID
        self.router = BallastCommandRouter(store: store, cloudKitNudge: cloudKitNudge)
    }

    public init(router: BallastCommandRouter, agentID: String = "local") {
        self.embedded = false
        self.agentID = agentID
        self.router = router
    }

    /// Processes a single JSON-RPC 2.0 message and returns an encoded response line (nil for notifications).
    public func handleJSONData(_ data: Data) async -> Data? {
        let request: MCPRequest
        do {
            request = try JSONDecoder().decode(MCPRequest.self, from: data)
        } catch {
            let err = MCPResponse(id: .null, error: MCPErrorObject(code: -32700, message: "Parse error"))
            return try? encodeCompact(err)
        }

        guard let response = await handle(request) else {
            return nil
        }
        return try? encodeCompact(response)
    }

    public func handle(_ request: MCPRequest) async -> MCPResponse? {
        await dispatch(request, privateHTTP: false)
    }

    func handlePrivate(_ request: MCPRequest) async -> MCPResponse? {
        await dispatch(request, privateHTTP: true)
    }

    private func dispatch(_ request: MCPRequest, privateHTTP: Bool) async -> MCPResponse? {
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
                "protocolVersion": .string(Self.legacyVersions.contains(requested) ? requested : Self.protocolVersion),
                "capabilities": Self.capabilities,
                "serverInfo": Self.serverInfo
            ]))
        case "ping" where !modern:
            return MCPResponse(id: requestID, result: .object([:]))
        case "server/discover" where modern:
            response = MCPResponse(id: requestID, result: .object([
                "supportedVersions": .array(Self.versions.map(JSONValue.string)),
                "capabilities": Self.capabilities
            ]))
        case "tools/list", "tools/call":
            response = await handleAuthorized(request, id: requestID, privateHTTP: privateHTTP)
        default:
            return MCPResponse(id: requestID, error: .init(code: -32601, message: "Method not found"))
        }
        return modern ? response.completeResult(for: request.method) : response
    }

    // MARK: - Tool Dispatch

    func handleToolCall(id: JSONValue, name: String, params: ToolFields, grant: AgentGrant) async -> MCPResponse {
        do {
            guard let args = (params["arguments"] ?? .object([:])).objectValue else {
                throw ToolIssue("arguments", "Expected an object")
            }
            guard let input = Self.inputs[name] else { throw ToolIssue("name", "Tool unavailable") }
            try ToolSchemas.check(.object(args), against: input, field: "arguments")
            if ToolSchemas.trainingNames.contains(name) {
                let value = try await trainingTool(name, args, grant: grant)
                return try reply(id: id, value: value, legacyArrayKey: name == "list_planned_workouts" ? "workouts" : nil)
            }
            if name == "get_nutrition_targets" || name == "set_nutrition_targets" {
                return try reply(id: id, value: gramTargetsTool(name, args, grant: grant))
            }
            let nutrition = grant.allows(.nutritionRead)
            let day = args["date"]?.stringValue
            let days = args["days"]?.intValue
            let offset = args["offset"]?.intValue ?? 0
            if day != nil && (days != nil || offset != 0) { throw ToolIssue("date", "Choose one date or a page of days.") }
            let payloadJSON: String
            switch name {
            case "get_cockpit_snapshot":
                payloadJSON = try encodePretty(grant.cockpit(router.cockpitSnapshot(day: day, includeGram: nutrition)))
            case "explain_recovery":
                payloadJSON = try encodePretty(router.explainRecovery(day: day))
            case "get_trends":
                payloadJSON = try encodePretty(grant.trends(router.trends(days: days ?? 30)))
            case "get_body_trends":
                let enabled = try router.getConfig().bodyOutlierDiscovery
                payloadJSON = try encodePretty(router.store.loadBodyTrends()?.selecting(
                    enabled: enabled, days: days ?? 30, through: args["through_day"]?.stringValue))
            case "get_workouts":
                payloadJSON = try toolGetWorkouts(args: args, grant: grant)
            case "annotate_workout":
                payloadJSON = try toolAnnotateWorkout(args: args, grant: grant)
            case "get_daily_summary":
                let rows = try router.dailySummaries(days: day == nil ? (days ?? 7) + offset : nil, exactDay: day)
                payloadJSON = try encodePretty(rows.dropFirst(offset).map(grant.summary))
            case "get_medications":
                payloadJSON = try toolGetMedications(args: args)
            case "get_health_conditions":
                payloadJSON = try encodePretty(router.healthConditions())
            case "log_condition_episode":
                payloadJSON = try toolLogConditionEpisode(args: args)
            case "request_ballast_sync":
                guard let id = args["change_id"]?.stringValue.flatMap(UUID.init(uuidString:)) else {
                    throw ToolIssue("change_id", "Supply a stable request UUID")
                }
                let date = try await router.requestSync(id: id, grant: grant)
                payloadJSON = try encodePretty(["requestedAt": date])
            case "get_sync_status":
                payloadJSON = try syncStatus(grant)
            case "get_ballast_config":
                payloadJSON = try encodePretty(router.getConfig())
            case "set_ballast_config":
                payloadJSON = try toolSetBallastConfig(args: args, grant: grant)
            case "get_journal_entries":
                let count = days ?? 30
                let entries = try router.journalEntries(days: count + offset, exactDay: day, includeGram: nutrition)
                payloadJSON = try encodePretty(Array(entries.dropFirst(offset).prefix(count)))
            case "log_journal_entry":
                payloadJSON = try toolLogJournalEntry(args: args, grant: grant)
            case "remove_journal_tags":
                guard let day else { throw ToolIssue("date", "Choose a date") }
                payloadJSON = try encodePretty(router.removeJournalTags(day: day,
                    tags: args["tags"]?.arrayValue?.compactMap(\.stringValue) ?? [],
                    clearNote: args["clear_note"]?.boolValue ?? false))
            case "get_journal_impacts":
                let weight = args["outcome"] == .string("weight")
                guard grant.allows(weight ? .bodyRead : .recoveryRead) else {
                    throw ToolIssue("outcome", "This outcome is not shared with this agent.", code: "forbidden")
                }
                let minimum = max(JournalImpactCalculator.minimumPairs, args["min_samples"]?.intValue ?? 3)
                if weight {
                    payloadJSON = try encodePretty(router.weightTagImpacts(days: days ?? 90, minSamplesPerGroup: minimum, includeGram: nutrition))
                } else {
                    payloadJSON = try encodePretty(router.journalImpacts(days: days ?? 90, minSamplesPerGroup: minimum, includeGram: nutrition))
                }
            case "log_meal":
                payloadJSON = try toolLogGramMeal(args: args, grant: grant)
            case "list_meals":
                let rows = try router.listGramMeals(status: args["status"]?.stringValue.flatMap(PlannedGramMealStatus.init(rawValue:)), date: day)
                let mine = rows.lazy.filter { $0.delegation == AgentDelegation(grant) }
                payloadJSON = try encodePretty(Array(mine.dropFirst(offset).prefix(args["limit"]?.intValue ?? 50)))
            case "cancel_meal":
                let mealID = try itemID(args)
                guard let row = try router.store.loadGramMeal(id: mealID), row.delegation == AgentDelegation(grant)
                else { throw Self.unavailableItem }
                payloadJSON = try encodePretty(router.cancelGramMeal(id: mealID, delegation: AgentDelegation(grant)))
            default:
                return MCPResponse(id: id, error: MCPErrorObject(code: -32602, message: "Unknown tool: \(name)"))
            }

            let data = try JSONDecoder().decode(JSONValue.self, from: Data(payloadJSON.utf8))
            let structured: JSONValue = data.objectValue == nil ? .object(["items": data]) : data
            return MCPResponse(id: id, result: .object([
                "structuredContent": structured,
                "content": .array([.object(["type": .string("text"), "text": .string(payloadJSON)])]),
                "isError": .bool(false)
            ]))
        } catch {
            let issue = ToolIssue(error)
            return (try? reply(id: id, value: issue.result, isError: true))
                ?? MCPResponse(id: id, error: MCPErrorObject(code: -32603, message: "Cannot encode error"))
        }
    }

    // MARK: - Cockpit, Trends & Config Tools

    private func syncStatus(_ grant: AgentGrant) throws -> String {
        let status = try router.store.loadSyncStatus()
        let config = try router.getConfig()
        var fields: ToolFields = ["waitingForUnlock": .bool(status?.wasDatabaseInaccessible ?? false)]
        if let date = status?.lastSuccessAt {
            fields["lastSuccessAt"] = .string(ISO8601DateFormatter().string(from: date))
        }
        if grant.allows(.workoutsRead) {
            let allWorkoutsPermitted = config.features.map { $0.recovery && $0.strength && $0.running } ?? true
            let count = allWorkoutsPermitted
                ? try router.store.countWorkouts()
                : try permittedWorkouts(router.workouts(limit: nil)).count
            fields["workoutsOnDisk"] = .int(count)
        }
        if grant.allows(.recoveryRead) {
            fields["dailyDaysOnDisk"] = .int(try router.store.countDailySummaries())
        }
        if grant.allows(.nutritionRead), (config.features?.nutrition ?? .points) == .points {
            fields["pendingMealsOnDisk"] = .int(try router.listGramMeals(status: .pending).filter {
                $0.delegation == AgentDelegation(grant)
            }.count)
        }
        return try encodePretty(fields)
    }

    // Only non-authority preferences are accepted. The input schema rejects all other fields.
    private func toolSetBallastConfig(args: ToolFields, grant: AgentGrant) throws -> String {
        guard !args.isEmpty else { throw ToolIssue("arguments", "Supply a preference") }
        let patch = BallastConfigPatch(
            sleepGoalHours: args["sleep_goal_hours"]?.doubleValue,
            maxHeartRateBPM: args["max_heart_rate_bpm"]?.doubleValue,
            preferredSleepSource: args["preferred_sleep_source"]?.stringValue,
            bodyOutlierDiscovery: args["body_outlier_discovery"]?.boolValue,
            vitalsOutlierDiscovery: args["vitals_outlier_discovery"]?.boolValue
        )
        return try encodePretty(router.updatePreferences(patch, grant: grant))
    }

    // MARK: - Journal Tools

    private func toolLogJournalEntry(args: ToolFields, grant: AgentGrant) throws -> String {
        let read = grant.allows(.journalRead)
        guard read || (args["note"] == nil && args["merge_existing"] != .bool(false)) else {
            throw ToolIssue("arguments", "Only tags can be added with write-only access.", code: "forbidden")
        }
        guard let rawTags = args["tags"]?.arrayValue, !rawTags.isEmpty else {
            throw AgentAccessError.invalidArguments("Field 'tags' must be a non-empty array of tag strings or {tag, value, unit} objects")
        }
        var tags: [JournalTagEntry] = []
        for item in rawTags {
            if let str = item.stringValue {
                tags.append(JournalTagEntry(tag: str, source: "mcp"))
            } else if let obj = item.objectValue, let name = obj["tag"]?.stringValue {
                tags.append(JournalTagEntry(
                    tag: name,
                    value: obj["value"]?.doubleValue,
                    unit: obj["unit"]?.stringValue,
                    source: "mcp"
                ))
            } else {
                throw AgentAccessError.invalidArguments("Each tag must be a string or {tag, value?, unit?} object")
            }
        }
        let entry = try router.logJournalEntry(
            day: args["date"]?.stringValue,
            tags: tags,
            note: args["note"]?.stringValue,
            mergeExisting: args["merge_existing"]?.boolValue ?? true, appendOnly: !read
        )
        if !read { return try encodePretty(["day": entry.day]) }
        return try encodePretty(entry)
    }

    // MARK: - Raw HealthKit Read Tools

    private func permittedWorkouts(_ records: [WorkoutDeltaRecord]) throws -> [WorkoutDeltaRecord] {
        guard let features = try router.getConfig().features else { return records }
        return records.filter { features.includes($0) }
    }

    private func toolGetWorkouts(args: [String: JSONValue], grant: AgentGrant) throws -> String {
        let offset = args["offset"]?.intValue ?? 0
        let pageLimit = args["limit"]?.intValue ?? 25
        let days = args["days"]?.intValue
        let activityType = args["activity_type"]?.stringValue
        let includeSegments = args["include_segments"]?.boolValue ?? true
        let includeSupplements = args["include_supplements"]?.boolValue ?? true
        let config = try router.getConfig()
        let features = config.features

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
            if let features {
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

        guard includeSupplements, !matches.isEmpty else { return try encodePretty(matches) }
        var supplements: [UUID: WorkoutSupplement] = [:]
        for record in matches {
            if let sup = try? router.workoutSupplement(for: record.externalUUID) {
                supplements[record.externalUUID] = sup
            }
        }
        let shareStrength = grant.allows(.strengthRead) && config.scopes.strength && (features?.strength ?? true)
        var hevyByWorkoutID: [UUID: HevyWorkoutRecord] = [:]
        if shareStrength && matches.contains(where: { WorkoutActivityCatalog.isStrength($0.activityType) }) {
            let allHevy = (try? router.hevyWorkouts(since: nil, limit: nil)) ?? []
            for workout in allHevy {
                if let hid = workout.linkedHealthWorkoutID {
                    hevyByWorkoutID[hid] = workout
                }
            }
        }
        guard !supplements.isEmpty || !hevyByWorkoutID.isEmpty else { return try encodePretty(matches) }
        let encoder = BulkheadHealthCodec.makeEncoder()
        let decoder = JSONDecoder()
        let enriched: [JSONValue] = try matches.map { record in
            let raw = try encoder.encode(record)
            var obj = (try decoder.decode(JSONValue.self, from: raw)).objectValue ?? [:]
            if let sup = supplements[record.externalUUID] {
                let supRaw = try encoder.encode(sup)
                obj["supplement"] = try decoder.decode(JSONValue.self, from: supRaw)
            }
            if let hevy = hevyByWorkoutID[record.externalUUID] {
                let hevyRaw = try encoder.encode(hevy)
                obj["hevy_workout"] = try decoder.decode(JSONValue.self, from: hevyRaw)
            }
            return .object(obj)
        }
        return try encodePretty(enriched)
    }

    private func toolAnnotateWorkout(args: ToolFields, grant: AgentGrant) throws -> String {
        guard let rawID = args["workout_id"]?.stringValue, let workoutID = UUID(uuidString: rawID) else {
            throw ToolIssue("workout_id", "Supply a valid workout UUID")
        }
        let config = try router.getConfig()
        let features = config.features ?? BallastFeatures()
        let matchedWorkout = try router.workout(id: workoutID)
        let isPermittedWorkout = matchedWorkout.map { record in
            config.features.map { $0.includes(record) } ?? true
        } ?? false
        let allowSetsOnlyLift = config.scopes.strength && features.strength && grant.allows(.strengthRead)
        let knownLift: Bool
        if !isPermittedWorkout && allowSetsOnlyLift {
            let calendar = try router.trainingCalendar()
            let hasCalendarLift = calendar.entries.contains {
                features.allows($0.slot) && ($0.lift?.id == workoutID || $0.workoutID == workoutID)
            }
            let hasHevyLift = (try? router.hevyWorkout(linkedHealthWorkoutID: workoutID)) != nil
            knownLift = hasCalendarLift || hasHevyLift
        } else {
            knownLift = false
        }
        guard isPermittedWorkout || knownLift else {
            throw ToolIssue("workout_id", "Workout not found or unavailable for this agent.", code: "not_found")
        }
        let existing = try router.workoutSupplement(for: workoutID)
        let supplement = WorkoutSupplement(
            workoutID: workoutID,
            title: args["title"] != nil ? args["title"]?.stringValue : existing?.title,
            notes: args["notes"] != nil ? args["notes"]?.stringValue : existing?.notes,
            tags: args["tags"]?.arrayValue?.compactMap(\.stringValue) ?? existing?.tags ?? [],
            perceivedDifficulty: args["perceived_difficulty"] != nil ? args["perceived_difficulty"]?.intValue : existing?.perceivedDifficulty,
            sportDetails: existing?.sportDetails,
            updatedAt: Date()
        )
        let saved = try router.saveWorkoutSupplement(supplement, replacing: existing)
        if let saved {
            return try encodePretty(saved)
        }
        return try encodePretty(["workoutID": JSONValue.string(workoutID.uuidString), "deleted": .bool(true)])
    }

    private func toolGetMedications(args: [String: JSONValue]) throws -> String {
        let includeArchived = args["include_archived"]?.boolValue ?? false
        let doseDays = args["dose_days"]?.intValue ?? 30
        return try encodePretty(try router.medications(includeArchived: includeArchived, doseDays: doseDays))
    }

    private func toolLogConditionEpisode(args: [String: JSONValue]) throws -> String {
        guard let active = args["active"]?.boolValue else {
            throw ToolIssue("active", "Specify whether an episode is active (true) or ended (false).")
        }
        let id = args["condition_id"]?.stringValue.flatMap(UUID.init(uuidString:))
        let name = args["condition_name"]?.stringValue
        guard id != nil || (name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) else {
            throw ToolIssue("condition_name", "Provide condition_id or condition_name.")
        }
        let kind = args["kind"]?.stringValue.flatMap(HealthConditionKind.init(rawValue:)) ?? .chronic
        let severity = args["severity"]?.stringValue.flatMap(EpisodeSeverity.init(rawValue:)) ?? .moderate
        let saved = try router.setConditionEpisode(
            conditionID: id,
            conditionName: name,
            kind: kind,
            active: active,
            severity: severity,
            notes: args["notes"]?.stringValue
        )
        return try encodePretty(saved)
    }

    // MARK: - Points meals

    private func toolLogGramMeal(args: ToolFields, grant: AgentGrant) throws -> String {
        guard let rawLabel = args["label"]?.stringValue else {
            throw AgentAccessError.invalidArguments("Missing required string field 'label'")
        }
        let mealID = try itemID(args)
        let now = Date()
        let existing = try router.store.loadGramMeal(id: mealID)
        let dateString = args["date"]?.stringValue ?? existing?.dateString ?? BulkheadHealthCodec.dayString(from: now)
        if let existing {
            guard existing.delegation == AgentDelegation(grant), existing.status != .cancelled, existing.status != .removed else {
                throw Self.unavailableItem
            }
        }
        let emoji = args["emoji"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let note = args["note"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)

        let meal = PlannedGramMeal(
            id: mealID,
            delegation: AgentDelegation(grant),
            dateString: dateString,
            proteinPoints: try optionalDouble(args, key: "protein_points") ?? 0,
            carbPoints: try optionalDouble(args, key: "carb_points") ?? 0,
            fatPoints: try optionalDouble(args, key: "fat_points") ?? 0,
            alcoholPoints: try optionalDouble(args, key: "alcohol_points") ?? 0,
            cheatPoints: try optionalDouble(args, key: "cheat_points") ?? 0,
            fiberGrams: try optionalDouble(args, key: "fiber_grams"),
            waterMilliliters: try optionalDouble(args, key: "water_milliliters"),
            label: rawLabel.trimmingCharacters(in: .whitespacesAndNewlines),
            emoji: (emoji?.isEmpty == false) ? emoji : nil,
            note: (note?.isEmpty == false) ? note : nil,
            status: .pending,
            createdAt: existing?.createdAt ?? now,
            updatedAt: now
        )
        if let existing {
            let same = existing.withStatus(.pending, updatedAt: now) == meal
            if same { return try itemReceipt(mealID) }
            guard grant.allows(.nutritionRead) else { throw Self.unavailableItem }
        }
        _ = try router.logGramMeal(meal, replacing: existing)
        return try itemReceipt(mealID)
    }

    private static let unavailableItem = ToolIssue("id", "Item unavailable for this action.", code: "unavailable")

    private func itemReceipt(_ id: UUID) throws -> String {
        try encodePretty(["id": id.uuidString, "status": "submitted"])
    }

    private func itemID(_ args: ToolFields) throws -> UUID {
        guard let raw = args["id"]?.stringValue, let id = UUID(uuidString: raw) else {
            throw ToolIssue("id", "Supply a stable UUID")
        }
        return id
    }

    private func optionalDouble(_ args: [String: JSONValue], key: String) throws -> Double? {
        guard let value = args[key] else { return nil }
        if case .null = value { return nil }
        guard let number = value.doubleValue else {
            throw AgentAccessError.invalidArguments("Field '\(key)' must be a number")
        }
        return number
    }

    private func encodeCompact<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(value)
    }

    private func encodePretty<T: Encodable>(_ value: T) throws -> String {
        let data = try BulkheadHealthCodec.makeEncoder().encode(value)
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    // MARK: - MCP Tool Schema Registry

    private static let inputs = Dictionary(uniqueKeysWithValues: toolDefinitions().compactMap {
        definition -> (String, JSONValue)? in
        guard let fields = definition.objectValue, let name = fields["name"]?.stringValue,
              let input = fields["inputSchema"] else { return nil }
        return (name, input)
    })

    public static func toolDefinitions() -> [JSONValue] {
        ToolSchemas.healthDefinitions + ToolSchemas.training + [statusTool] + gramTargetsDefinitions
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
