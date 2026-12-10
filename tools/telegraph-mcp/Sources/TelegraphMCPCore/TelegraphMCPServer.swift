// TelegraphMCPServer — Local zero-dependency MCP JSON-RPC 2.0 server bridging iCloud Ballast data & agents.
// INVARIANT: Delegates every domain read/write through BallastCommandRouter (zero duplicated scoring or
// validation logic); stdout is strictly reserved for JSON-RPC frames in stdio mode; zero studio servers.
// WHY: Gives Claude, Codex, ChatGPT, Gemini, and T3 instant local access to Ballast cockpit scores,
// HealthKit deltas, config/scopes, Journal, Watch plans, Gram meals, and Option B dietary macros.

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

    public init(code: Int, message: String) {
        self.code = code
        self.message = message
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

public actor TelegraphMCPServer {
    public static let serverName = "telegraph-mcp"
    public static let serverVersion = "0.2.0"
    public static let protocolVersion = "2025-03-26"

    private let router: BallastCommandRouter

    public init(
        store: any HealthContainerStore,
        cloudKitNudge: (any CloudKitPushCoordinating)? = nil
    ) {
        self.router = BallastCommandRouter(store: store, cloudKitNudge: cloudKitNudge)
    }

    public init(router: BallastCommandRouter) {
        self.router = router
    }

    /// Processes a single JSON-RPC 2.0 message and returns an encoded response line (nil for notifications).
    public func handleJSONData(_ data: Data) async -> Data? {
        let request: MCPRequest
        do {
            request = try JSONDecoder().decode(MCPRequest.self, from: data)
        } catch {
            let err = MCPResponse(id: .null, error: MCPErrorObject(code: -32700, message: "Parse error: \(error.localizedDescription)"))
            return try? encodeCompact(err)
        }

        guard let response = await handle(request) else {
            return nil
        }
        return try? encodeCompact(response)
    }

    public func handle(_ request: MCPRequest) async -> MCPResponse? {
        guard let requestID = request.id else {
            return nil
        }

        switch request.method {
        case "initialize":
            return MCPResponse(id: requestID, result: .object([
                "protocolVersion": .string(Self.protocolVersion),
                "capabilities": .object([
                    "tools": .object(["listChanged": .bool(false)])
                ]),
                "serverInfo": .object([
                    "name": .string(Self.serverName),
                    "version": .string(Self.serverVersion)
                ])
            ]))

        case "ping":
            return MCPResponse(id: requestID, result: .object([:]))

        case "tools/list":
            return MCPResponse(id: requestID, result: .object([
                "tools": .array(Self.toolDefinitions())
            ]))

        case "tools/call":
            return await handleToolCall(id: requestID, params: request.params)

        default:
            return MCPResponse(
                id: requestID,
                error: MCPErrorObject(code: -32601, message: "Method not found: \(request.method)")
            )
        }
    }

    // MARK: - Tool Dispatch

    private func handleToolCall(id: JSONValue, params: JSONValue?) async -> MCPResponse {
        guard let obj = params?.objectValue,
              let name = obj["name"]?.stringValue else {
            return MCPResponse(id: id, error: MCPErrorObject(code: -32602, message: "Missing tool 'name'"))
        }
        let args = obj["arguments"]?.objectValue ?? [:]

        do {
            let payloadJSON: String
            switch name {
            case "get_cockpit_snapshot":
                payloadJSON = try toolGetCockpitSnapshot(args: args)
            case "explain_recovery":
                payloadJSON = try toolExplainRecovery(args: args)
            case "get_trends":
                payloadJSON = try toolGetTrends(args: args)
            case "get_workouts":
                payloadJSON = try toolGetWorkouts(args: args)
            case "get_daily_summary":
                payloadJSON = try toolGetDailySummary(args: args)
            case "get_medications":
                payloadJSON = try toolGetMedications(args: args)
            case "get_sync_status":
                payloadJSON = try encodePretty(try router.syncStatus())
            case "get_ballast_config":
                payloadJSON = try encodePretty(try router.getConfig())
            case "set_ballast_config":
                payloadJSON = try toolSetBallastConfig(args: args)
            case "log_journal_entry":
                payloadJSON = try toolLogJournalEntry(args: args)
            case "get_journal_impacts":
                payloadJSON = try toolGetJournalImpacts(args: args)
            case "schedule_watch_workout":
                payloadJSON = try await toolScheduleWatchWorkout(args: args)
            case "list_planned_workouts":
                payloadJSON = try toolListPlannedWorkouts(args: args)
            case "cancel_planned_workout":
                payloadJSON = try toolCancelPlannedWorkout(args: args)
            case "log_gram_meal":
                payloadJSON = try toolLogGramMeal(args: args)
            case "list_gram_meals":
                payloadJSON = try toolListGramMeals(args: args)
            case "cancel_gram_meal":
                payloadJSON = try toolCancelGramMeal(args: args)
            case "log_dietary_macros":
                payloadJSON = try toolLogDietaryMacros(args: args)
            case "list_dietary_macros":
                payloadJSON = try toolListDietaryMacros(args: args)
            case "cancel_dietary_macros":
                payloadJSON = try toolCancelDietaryMacros(args: args)
            default:
                return MCPResponse(id: id, error: MCPErrorObject(code: -32602, message: "Unknown tool: \(name)"))
            }

            return MCPResponse(id: id, result: .object([
                "content": .array([
                    .object([
                        "type": .string("text"),
                        "text": .string(payloadJSON)
                    ])
                ]),
                "isError": .bool(false)
            ]))
        } catch {
            return MCPResponse(id: id, result: .object([
                "content": .array([
                    .object([
                        "type": .string("text"),
                        "text": .string(error.localizedDescription)
                    ])
                ]),
                "isError": .bool(true)
            ]))
        }
    }

    // MARK: - Cockpit, Trends & Config Tools

    private func toolGetCockpitSnapshot(args: [String: JSONValue]) throws -> String {
        let day = args["date"]?.stringValue
        return try encodePretty(try router.cockpitSnapshot(day: day))
    }

    private func toolExplainRecovery(args: [String: JSONValue]) throws -> String {
        let day = args["date"]?.stringValue
        return try encodePretty(try router.explainRecovery(day: day))
    }

    private func toolGetTrends(args: [String: JSONValue]) throws -> String {
        let days = args["days"]?.intValue ?? 30
        return try encodePretty(try router.trends(days: days))
    }

    private func toolSetBallastConfig(args: [String: JSONValue]) throws -> String {
        var aiMode: BallastAIMode?
        if let rawMode = args["ai_mode"]?.stringValue, !rawMode.isEmpty {
            guard let parsed = BallastAIMode(rawValue: rawMode) else {
                throw TelegraphError.invalidArguments("Invalid ai_mode '\(rawMode)' (expected off, onDeviceOnly, applePrivateCloudCompute)")
            }
            aiMode = parsed
        }
        let patch = BallastConfigPatch(
            journalScope: args["journal_scope"]?.boolValue,
            strengthScope: args["strength_scope"]?.boolValue,
            telegraphMCPScope: args["telegraph_mcp_scope"]?.boolValue,
            privateWebhooksScope: args["private_webhooks_scope"]?.boolValue,
            rawMacroMCPWriteScope: args["raw_macro_mcp_write_scope"]?.boolValue,
            healthspanScope: args["healthspan_scope"]?.boolValue,
            aiMode: aiMode,
            sleepGoalHours: try optionalDouble(args, key: "sleep_goal_hours"),
            maxHeartRateBPM: try optionalDouble(args, key: "max_heart_rate_bpm"),
            preferredSleepSource: args["preferred_sleep_source"]?.stringValue,
            allowRawMacroWriteAlongsideGram: args["allow_raw_macro_write_alongside_gram"]?.boolValue
        )
        return try encodePretty(try router.updateConfig(patch))
    }

    // MARK: - Journal Tools

    private func toolLogJournalEntry(args: [String: JSONValue]) throws -> String {
        guard let rawTags = args["tags"]?.arrayValue, !rawTags.isEmpty else {
            throw TelegraphError.invalidArguments("Field 'tags' must be a non-empty array of tag strings or {tag, value, unit} objects")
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
                throw TelegraphError.invalidArguments("Each tag must be a string or {tag, value?, unit?} object")
            }
        }
        let entry = try router.logJournalEntry(
            day: args["date"]?.stringValue,
            tags: tags,
            note: args["note"]?.stringValue,
            mergeExisting: args["merge_existing"]?.boolValue ?? true
        )
        return try encodePretty(entry)
    }

    private func toolGetJournalImpacts(args: [String: JSONValue]) throws -> String {
        let days = args["days"]?.intValue ?? 90
        let minSamples = args["min_samples"]?.intValue ?? 3
        return try encodePretty(try router.journalImpacts(days: days, minSamplesPerGroup: max(1, minSamples)))
    }

    // MARK: - Raw HealthKit Read Tools

    private func toolGetWorkouts(args: [String: JSONValue]) throws -> String {
        let workouts = try router.workouts(
            days: args["days"]?.intValue,
            activityType: args["activity_type"]?.stringValue,
            limit: args["limit"]?.intValue ?? 25,
            includeSegments: args["include_segments"]?.boolValue ?? true
        )
        return try encodePretty(workouts)
    }

    private func toolGetDailySummary(args: [String: JSONValue]) throws -> String {
        let exactDay = args["date"]?.stringValue
        let days = args["days"]?.intValue ?? 7
        return try encodePretty(try router.dailySummaries(days: exactDay == nil ? days : nil, exactDay: exactDay))
    }

    private func toolGetMedications(args: [String: JSONValue]) throws -> String {
        let includeArchived = args["include_archived"]?.boolValue ?? false
        let doseDays = args["dose_days"]?.intValue ?? 30
        return try encodePretty(try router.medications(includeArchived: includeArchived, doseDays: doseDays))
    }

    // MARK: - Watch Workout Write Tools

    private func toolScheduleWatchWorkout(args: [String: JSONValue]) async throws -> String {
        guard let activityType = args["activity_type"]?.stringValue, !activityType.isEmpty else {
            throw TelegraphError.invalidArguments("Missing required string field 'activity_type'")
        }
        guard let displayName = args["display_name"]?.stringValue, !displayName.isEmpty else {
            throw TelegraphError.invalidArguments("Missing required string field 'display_name'")
        }
        let kindRaw = args["kind"]?.stringValue ?? WorkoutPlanKind.custom.rawValue
        guard let kind = WorkoutPlanKind(rawValue: kindRaw) else {
            throw TelegraphError.invalidArguments("Invalid 'kind' (expected custom, singleGoal, or pacer)")
        }

        let scheduledFor: Date
        if let iso = args["scheduled_for"]?.stringValue {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let fallback = ISO8601DateFormatter()
            guard let parsed = formatter.date(from: iso) ?? fallback.date(from: iso) else {
                throw TelegraphError.invalidArguments("Invalid ISO-8601 'scheduled_for': \(iso)")
            }
            scheduledFor = parsed
        } else {
            scheduledFor = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date().addingTimeInterval(86400)
        }

        let planID = try parseOptionalUUID(args["id"]?.stringValue)
        let warmup = try args["warmup"].flatMap { try decodeStep($0, field: "warmup") }
        let cooldown = try args["cooldown"].flatMap { try decodeStep($0, field: "cooldown") }
        let singleGoal = try args["single_goal"].flatMap { try decodeStep($0, field: "single_goal") }
        let blocks: [PlannedIntervalBlock] = try (args["blocks"]?.arrayValue ?? []).enumerated().map { idx, item in
            try decodeBlock(item, index: idx)
        }

        let now = Date()
        let planned = PlannedWatchWorkout(
            id: planID,
            kind: kind,
            activityType: activityType,
            isIndoor: args["is_indoor"]?.boolValue ?? false,
            displayName: displayName,
            scheduledFor: scheduledFor,
            warmup: warmup,
            blocks: blocks,
            cooldown: cooldown,
            singleGoal: singleGoal,
            pacerDistanceMeters: args["pacer_distance_meters"]?.doubleValue,
            pacerDurationSeconds: args["pacer_duration_seconds"]?.doubleValue,
            notes: args["notes"]?.stringValue,
            status: .pending,
            createdAt: now,
            updatedAt: now
        )
        return try encodePretty(try await router.scheduleWatchWorkout(planned))
    }

    private func toolListPlannedWorkouts(args: [String: JSONValue]) throws -> String {
        let statusFilter: PlannedWorkoutStatus?
        if let raw = args["status"]?.stringValue, !raw.isEmpty {
            guard let parsed = PlannedWorkoutStatus(rawValue: raw) else {
                throw TelegraphError.invalidArguments("Invalid status '\(raw)' (expected pending, scheduled, completed, cancelled)")
            }
            statusFilter = parsed
        } else {
            statusFilter = nil
        }
        return try encodePretty(try router.listPlannedWorkouts(status: statusFilter))
    }

    private func toolCancelPlannedWorkout(args: [String: JSONValue]) throws -> String {
        guard let rawID = args["id"]?.stringValue, let id = UUID(uuidString: rawID) else {
            throw TelegraphError.invalidArguments("Missing or invalid UUID 'id'")
        }
        let hardDelete = args["hard_delete"]?.boolValue ?? false
        return try encodePretty(try router.cancelPlannedWorkout(id: id, hardDelete: hardDelete))
    }

    // MARK: - Gram Meal Write Tools (Gram-Exclusive)

    private func toolLogGramMeal(args: [String: JSONValue]) throws -> String {
        guard let rawLabel = args["label"]?.stringValue else {
            throw TelegraphError.invalidArguments("Missing required string field 'label'")
        }
        let mealID = try parseOptionalUUID(args["id"]?.stringValue)
        let dateString = (args["date"]?.stringValue?.isEmpty == false)
            ? args["date"]!.stringValue!
            : BulkheadHealthCodec.dayString(from: Date())
        let now = Date()
        let existing = try router.store.loadGramMeal(id: mealID)
        let emoji = args["emoji"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let note = args["note"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)

        let meal = PlannedGramMeal(
            id: mealID,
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
        return try encodePretty(try router.logGramMeal(meal))
    }

    private func toolListGramMeals(args: [String: JSONValue]) throws -> String {
        let statusFilter: PlannedGramMealStatus?
        if let raw = args["status"]?.stringValue, !raw.isEmpty {
            guard let parsed = PlannedGramMealStatus(rawValue: raw) else {
                throw TelegraphError.invalidArguments("Invalid status '\(raw)' (expected pending, ingested, cancelled)")
            }
            statusFilter = parsed
        } else {
            statusFilter = nil
        }
        return try encodePretty(try router.listGramMeals(status: statusFilter, date: args["date"]?.stringValue))
    }

    private func toolCancelGramMeal(args: [String: JSONValue]) throws -> String {
        guard let rawID = args["id"]?.stringValue, let id = UUID(uuidString: rawID) else {
            throw TelegraphError.invalidArguments("Missing or invalid UUID 'id'")
        }
        let hardDelete = args["hard_delete"]?.boolValue ?? false
        return try encodePretty(try router.cancelGramMeal(id: id, hardDelete: hardDelete))
    }

    // MARK: - Option B: Raw-Macro Dietary Entry Tools (Ballast-Owned)

    private func toolLogDietaryMacros(args: [String: JSONValue]) throws -> String {
        guard let rawLabel = args["label"]?.stringValue else {
            throw TelegraphError.invalidArguments("Missing required string field 'label'")
        }
        let entryID = try parseOptionalUUID(args["id"]?.stringValue)
        let dateString = (args["date"]?.stringValue?.isEmpty == false)
            ? args["date"]!.stringValue!
            : BulkheadHealthCodec.dayString(from: Date())
        let now = Date()
        let existing = try router.store.loadDietaryEntry(id: entryID)
        let note = args["note"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)

        let entry = PlannedDietaryEntry(
            id: entryID,
            dateString: dateString,
            label: rawLabel.trimmingCharacters(in: .whitespacesAndNewlines),
            energyKcal: try optionalDouble(args, key: "energy_kcal"),
            proteinGrams: try optionalDouble(args, key: "protein_grams"),
            carbohydratesGrams: try optionalDouble(args, key: "carbohydrates_grams"),
            fatGrams: try optionalDouble(args, key: "fat_grams"),
            fiberGrams: try optionalDouble(args, key: "fiber_grams"),
            waterMilliliters: try optionalDouble(args, key: "water_milliliters"),
            loggedAt: now,
            note: (note?.isEmpty == false) ? note : nil,
            status: .pending,
            syncVersion: (existing?.syncVersion ?? 0) + 1,
            createdAt: existing?.createdAt ?? now,
            updatedAt: now
        )
        return try encodePretty(try router.logDietaryEntry(entry))
    }

    private func toolListDietaryMacros(args: [String: JSONValue]) throws -> String {
        let statusFilter: PlannedDietaryEntryStatus?
        if let raw = args["status"]?.stringValue, !raw.isEmpty {
            guard let parsed = PlannedDietaryEntryStatus(rawValue: raw) else {
                throw TelegraphError.invalidArguments("Invalid status '\(raw)' (expected pending, ingested, cancelled)")
            }
            statusFilter = parsed
        } else {
            statusFilter = nil
        }
        return try encodePretty(try router.listDietaryEntries(status: statusFilter, date: args["date"]?.stringValue))
    }

    private func toolCancelDietaryMacros(args: [String: JSONValue]) throws -> String {
        guard let rawID = args["id"]?.stringValue, let id = UUID(uuidString: rawID) else {
            throw TelegraphError.invalidArguments("Missing or invalid UUID 'id'")
        }
        let hardDelete = args["hard_delete"]?.boolValue ?? false
        return try encodePretty(try router.cancelDietaryEntry(id: id, hardDelete: hardDelete))
    }

    // MARK: - Parsing Helpers

    private func parseOptionalUUID(_ raw: String?) throws -> UUID {
        guard let raw, !raw.isEmpty else { return UUID() }
        guard let parsed = UUID(uuidString: raw) else {
            throw TelegraphError.invalidArguments("Invalid UUID 'id': \(raw)")
        }
        return parsed
    }

    private func optionalDouble(_ args: [String: JSONValue], key: String) throws -> Double? {
        guard let value = args[key] else { return nil }
        if case .null = value { return nil }
        guard let number = value.doubleValue else {
            throw TelegraphError.invalidArguments("Field '\(key)' must be a number")
        }
        return number
    }

    private func decodeStep(_ value: JSONValue, field: String) throws -> PlannedWorkoutStep {
        guard let obj = value.objectValue else {
            throw TelegraphError.invalidArguments("Field '\(field)' must be an object")
        }
        let goalKindRaw = obj["goal_kind"]?.stringValue ?? obj["goalKind"]?.stringValue ?? "open"
        guard let goalKind = PlannedWorkoutStep.GoalKind(rawValue: goalKindRaw) else {
            throw TelegraphError.invalidArguments("Invalid goal_kind '\(goalKindRaw)' in '\(field)'")
        }
        let alertKind: PlannedWorkoutStep.AlertKind?
        if let alertRaw = obj["alert_kind"]?.stringValue ?? obj["alertKind"]?.stringValue {
            guard let parsed = PlannedWorkoutStep.AlertKind(rawValue: alertRaw) else {
                throw TelegraphError.invalidArguments("Invalid alert_kind '\(alertRaw)' in '\(field)'")
            }
            alertKind = parsed
        } else {
            alertKind = nil
        }

        return PlannedWorkoutStep(
            displayName: obj["display_name"]?.stringValue ?? obj["displayName"]?.stringValue,
            goalKind: goalKind,
            goalValue: obj["goal_value"]?.doubleValue ?? obj["goalValue"]?.doubleValue,
            alertKind: alertKind,
            alertMin: obj["alert_min"]?.doubleValue ?? obj["alertMin"]?.doubleValue,
            alertMax: obj["alert_max"]?.doubleValue ?? obj["alertMax"]?.doubleValue
        )
    }

    private func decodeBlock(_ value: JSONValue, index: Int) throws -> PlannedIntervalBlock {
        guard let obj = value.objectValue else {
            throw TelegraphError.invalidArguments("blocks[\(index)] must be an object")
        }
        let iterations = obj["iterations"]?.intValue ?? 1
        guard let workVal = obj["work"] else {
            throw TelegraphError.invalidArguments("blocks[\(index)] missing required 'work' step")
        }
        let work = try decodeStep(workVal, field: "blocks[\(index)].work")
        let recovery = try obj["recovery"].flatMap { try decodeStep($0, field: "blocks[\(index)].recovery") }
        return PlannedIntervalBlock(iterations: iterations, work: work, recovery: recovery)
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

    public static func toolDefinitions() -> [JSONValue] {
        let stepSchema: JSONValue = .object([
            "type": .string("object"),
            "properties": .object([
                "display_name": .object(["type": .string("string")]),
                "goal_kind": .object([
                    "type": .string("string"),
                    "enum": .array([.string("open"), .string("timeSeconds"), .string("distanceMeters"), .string("energyKcal")])
                ]),
                "goal_value": .object(["type": .string("number")]),
                "alert_kind": .object([
                    "type": .string("string"),
                    "enum": .array([
                        .string("heartRateZone"),
                        .string("heartRateRange"),
                        .string("paceRangeSecondsPerKm"),
                        .string("powerRangeWatts"),
                        .string("cadenceRange")
                    ])
                ]),
                "alert_min": .object(["type": .string("number")]),
                "alert_max": .object(["type": .string("number")])
            ])
        ])

        let blockSchema: JSONValue = .object([
            "type": .string("object"),
            "required": .array([.string("iterations"), .string("work")]),
            "properties": .object([
                "iterations": .object(["type": .string("integer"), "minimum": .int(1)]),
                "work": stepSchema,
                "recovery": stepSchema
            ])
        ])

        return [
            .object([
                "name": .string("get_cockpit_snapshot"),
                "description": .string("Compute Ballast's full Recovery, Sleep Performance & Debt, dynamic Strain, Energy Bank, Daytime Stress, cycle-aware Health Monitor, Healthspan, Daily Timeline, and Cardio PRs."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "date": .object(["type": .string("string"), "description": .string("Optional YYYY-MM-DD target day (defaults to latest synced day)")])
                    ])
                ])
            ]),
            .object([
                "name": .string("explain_recovery"),
                "description": .string("Return transparent score drivers (nocturnal HRV RMSSD/SDNN, RHR, sleep, vitals vs 60d baseline) explaining today's Recovery score."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "date": .object(["type": .string("string"), "description": .string("Optional YYYY-MM-DD day")])
                    ])
                ])
            ]),
            .object([
                "name": .string("get_trends"),
                "description": .string("Return multi-day Recovery, Sleep, Strain, HRV, RHR, Weight, Nutrition trends plus 30/90d Healthspan velocity and Cardio PRs."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "days": .object(["type": .string("integer"), "default": .int(30)])
                    ])
                ])
            ]),
            .object([
                "name": .string("get_workouts"),
                "description": .string("Read synced Apple Health workouts with per-lap workoutActivities segments, HR, running dynamics, and effort score."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "days": .object(["type": .string("integer"), "description": .string("Lookback window in days (optional)")]),
                        "activity_type": .object(["type": .string("string"), "description": .string("Filter by canonical activity type, e.g. running, cycling, strength_training")]),
                        "limit": .object(["type": .string("integer"), "default": .int(25)]),
                        "include_segments": .object(["type": .string("boolean"), "default": .bool(true)])
                    ])
                ])
            ]),
            .object([
                "name": .string("get_daily_summary"),
                "description": .string("Read daily Apple Health rollups: deduped sleep stages, nocturnal HRV, RHR, VO2max, breathing disturbances, hypertension events, activity, Tare body composition, and dietary nutrition."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "days": .object(["type": .string("integer"), "default": .int(7)]),
                        "date": .object(["type": .string("string"), "description": .string("Exact YYYY-MM-DD day to fetch")])
                    ])
                ])
            ]),
            .object([
                "name": .string("get_medications"),
                "description": .string("Read synced Apple Health medications (iOS 26 HKUserAnnotatedMedication) and recent dose adherence logs (HKMedicationDoseEvent) for clinical confounder context."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "include_archived": .object(["type": .string("boolean"), "default": .bool(false)]),
                        "dose_days": .object(["type": .string("integer"), "default": .int(30)])
                    ])
                ])
            ]),
            .object([
                "name": .string("get_sync_status"),
                "description": .string("Read Ballast iPhone sync health, last sync timestamps, locked-phone deferral flag, active config, and local iCloud container counts."),
                "inputSchema": .object(["type": .string("object"), "properties": .object([:])])
            ]),
            .object([
                "name": .string("get_ballast_config"),
                "description": .string("Read Ballast's synced scopes, AI mode, sleep goal, max HR, preferred sleep source, and raw-macro double-write guard."),
                "inputSchema": .object(["type": .string("object"), "properties": .object([:])])
            ]),
            .object([
                "name": .string("set_ballast_config"),
                "description": .string("Patch Ballast's synced scopes, AI mode, sleep goal, max HR, preferred sleep source, or raw-macro guard in private iCloud config/."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "journal_scope": .object(["type": .string("boolean")]),
                        "strength_scope": .object(["type": .string("boolean")]),
                        "telegraph_mcp_scope": .object(["type": .string("boolean")]),
                        "private_webhooks_scope": .object(["type": .string("boolean")]),
                        "raw_macro_mcp_write_scope": .object(["type": .string("boolean")]),
                        "healthspan_scope": .object(["type": .string("boolean")]),
                        "ai_mode": .object([
                            "type": .string("string"),
                            "enum": .array([.string("off"), .string("onDeviceOnly"), .string("applePrivateCloudCompute")])
                        ]),
                        "sleep_goal_hours": .object(["type": .string("number")]),
                        "max_heart_rate_bpm": .object(["type": .string("number")]),
                        "preferred_sleep_source": .object(["type": .string("string")]),
                        "allow_raw_macro_write_alongside_gram": .object(["type": .string("boolean")])
                    ])
                ])
            ]),
            .object([
                "name": .string("log_journal_entry"),
                "description": .string("Log daily lifestyle Journal tags (e.g. caffeine, alcohol, sauna, magnesium, late_meal) for paired Recovery/Sleep/HRV impact tracking."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "required": .array([.string("tags")]),
                    "properties": .object([
                        "date": .object(["type": .string("string"), "description": .string("Optional YYYY-MM-DD day (defaults to today)")]),
                        "tags": .object(["type": .string("array"), "description": .string("Array of tag strings or {tag, value?, unit?} objects")]),
                        "note": .object(["type": .string("string")]),
                        "merge_existing": .object(["type": .string("boolean"), "default": .bool(true)])
                    ])
                ])
            ]),
            .object([
                "name": .string("get_journal_impacts"),
                "description": .string("Compute paired next-day Recovery, Sleep, and HRV impact deltas for logged Journal tags (including read-only Gram alcohol/late-meal context)."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "days": .object(["type": .string("integer"), "default": .int(90)]),
                        "min_samples": .object(["type": .string("integer"), "default": .int(3)])
                    ])
                ])
            ]),
            .object([
                "name": .string("schedule_watch_workout"),
                "description": .string("Validate against WorkoutKit rules and enqueue a PlannedWatchWorkout into iCloud inbox for Ballast to push onto Apple Watch."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "required": .array([.string("activity_type"), .string("display_name")]),
                    "properties": .object([
                        "id": .object(["type": .string("string"), "description": .string("Optional UUID for idempotent updates")]),
                        "kind": .object([
                            "type": .string("string"),
                            "enum": .array([.string("custom"), .string("singleGoal"), .string("pacer")]),
                            "default": .string("custom")
                        ]),
                        "activity_type": .object(["type": .string("string"), "description": .string("e.g. running, cycling, walking, swimming, hiit")]),
                        "display_name": .object(["type": .string("string")]),
                        "is_indoor": .object(["type": .string("boolean"), "default": .bool(false)]),
                        "scheduled_for": .object(["type": .string("string"), "description": .string("ISO-8601 timestamp (defaults to tomorrow)")]),
                        "warmup": stepSchema,
                        "blocks": .object(["type": .string("array"), "items": blockSchema]),
                        "cooldown": stepSchema,
                        "single_goal": stepSchema,
                        "pacer_distance_meters": .object(["type": .string("number")]),
                        "pacer_duration_seconds": .object(["type": .string("number")]),
                        "notes": .object(["type": .string("string")])
                    ])
                ])
            ]),
            .object([
                "name": .string("list_planned_workouts"),
                "description": .string("List planned Apple Watch workouts in the iCloud inbox with optional status filter."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "status": .object([
                            "type": .string("string"),
                            "enum": .array([.string("pending"), .string("scheduled"), .string("completed"), .string("cancelled")])
                        ])
                    ])
                ])
            ]),
            .object([
                "name": .string("cancel_planned_workout"),
                "description": .string("Mark a planned workout cancelled so Ballast removes it from Apple Watch WorkoutScheduler (or hard-delete immediately)."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "required": .array([.string("id")]),
                    "properties": .object([
                        "id": .object(["type": .string("string"), "description": .string("UUID of the planned workout")]),
                        "hard_delete": .object(["type": .string("boolean"), "default": .bool(false)])
                    ])
                ])
            ]),
            .object([
                "name": .string("log_gram_meal"),
                "description": .string("Validate macro points (P=200kcal/22.5g, C=200kcal/50g, F=120kcal/13g, A=200kcal, X=200kcal) and enqueue a PlannedGramMeal into iCloud inbox/gram-meals/ for idempotent Gram ingest."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "required": .array([.string("label")]),
                    "properties": .object([
                        "id": .object(["type": .string("string"), "description": .string("Optional UUID for idempotent upsert/updates")]),
                        "date": .object(["type": .string("string"), "description": .string("Local YYYY-MM-DD day string (defaults to today)")]),
                        "label": .object(["type": .string("string"), "description": .string("Concise meal title")]),
                        "protein_points": .object(["type": .string("number"), "default": .int(0)]),
                        "carb_points": .object(["type": .string("number"), "default": .int(0)]),
                        "fat_points": .object(["type": .string("number"), "default": .int(0)]),
                        "alcohol_points": .object(["type": .string("number"), "default": .int(0)]),
                        "cheat_points": .object(["type": .string("number"), "default": .int(0)]),
                        "fiber_grams": .object(["type": .string("number")]),
                        "water_milliliters": .object(["type": .string("number")]),
                        "emoji": .object(["type": .string("string")]),
                        "note": .object(["type": .string("string")])
                    ])
                ])
            ]),
            .object([
                "name": .string("list_gram_meals"),
                "description": .string("List planned Gram meals in iCloud inbox/gram-meals/ with optional status and date filters."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "status": .object([
                            "type": .string("string"),
                            "enum": .array([.string("pending"), .string("ingested"), .string("cancelled")])
                        ]),
                        "date": .object(["type": .string("string")])
                    ])
                ])
            ]),
            .object([
                "name": .string("cancel_gram_meal"),
                "description": .string("Mark a planned Gram meal cancelled so Gram removes its ingested entries and resyncs Apple Health (or hard-delete immediately)."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "required": .array([.string("id")]),
                    "properties": .object([
                        "id": .object(["type": .string("string")]),
                        "hard_delete": .object(["type": .string("boolean"), "default": .bool(false)])
                    ])
                ])
            ]),
            .object([
                "name": .string("log_dietary_macros"),
                "description": .string("Option B raw-macro fallback: enqueue kcal/grams into Ballast-owned inbox/dietary-entries/ for non-Gram Apple Health Dietary* sync (guarded against double-write if Gram is installed)."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "required": .array([.string("label")]),
                    "properties": .object([
                        "id": .object(["type": .string("string")]),
                        "date": .object(["type": .string("string"), "description": .string("Local YYYY-MM-DD day string (defaults to today)")]),
                        "label": .object(["type": .string("string")]),
                        "energy_kcal": .object(["type": .string("number")]),
                        "protein_grams": .object(["type": .string("number")]),
                        "carbohydrates_grams": .object(["type": .string("number")]),
                        "fat_grams": .object(["type": .string("number")]),
                        "fiber_grams": .object(["type": .string("number")]),
                        "water_milliliters": .object(["type": .string("number")]),
                        "note": .object(["type": .string("string")])
                    ])
                ])
            ]),
            .object([
                "name": .string("list_dietary_macros"),
                "description": .string("List Option B raw-macro dietary entries in inbox/dietary-entries/ with optional status and date filters."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "status": .object([
                            "type": .string("string"),
                            "enum": .array([.string("pending"), .string("ingested"), .string("cancelled")])
                        ]),
                        "date": .object(["type": .string("string")])
                    ])
                ])
            ]),
            .object([
                "name": .string("cancel_dietary_macros"),
                "description": .string("Mark an Option B raw-macro dietary entry cancelled (or hard-delete immediately)."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "required": .array([.string("id")]),
                    "properties": .object([
                        "id": .object(["type": .string("string")]),
                        "hard_delete": .object(["type": .string("boolean"), "default": .bool(false)])
                    ])
                ])
            ])
        ]
    }
}

public enum TelegraphError: Error, LocalizedError, Sendable {
    case invalidArguments(String)

    public var errorDescription: String? {
        switch self {
        case .invalidArguments(let msg): return msg
        }
    }
}
