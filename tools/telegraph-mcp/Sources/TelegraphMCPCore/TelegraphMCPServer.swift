// TelegraphMCPServer — Local zero-dependency MCP JSON-RPC 2.0 server bridging iCloud Ballast data & agents.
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
    public static let serverVersion = "0.5.1"
    public static let protocolVersion = "2025-11-25"

    static let versions = ["2025-03-26", "2025-06-18", protocolVersion]

    let router: BallastCommandRouter
    let agentID: String

    public init(
        store: any HealthContainerStore,
        cloudKitNudge: (any CloudKitPushCoordinating)? = nil,
        agentID: String = "local"
    ) {
        self.agentID = agentID
        self.router = BallastCommandRouter(store: store, cloudKitNudge: cloudKitNudge)
    }

    public init(router: BallastCommandRouter, agentID: String = "local") {
        self.agentID = agentID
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
        await dispatch(request, privateHTTP: false)
    }

    func handlePrivate(_ request: MCPRequest) async -> MCPResponse? {
        await dispatch(request, privateHTTP: true)
    }

    private func dispatch(_ request: MCPRequest, privateHTTP: Bool) async -> MCPResponse? {
        guard let requestID = request.id else {
            return nil
        }

        if privateHTTP && request.method != "initialize" && request.method != "ping" {
            return statusResponse(request, id: requestID)
        }
        switch request.method {
        case "initialize":
            let requested = request.params?.objectValue?["protocolVersion"]?.stringValue ?? ""
            return MCPResponse(id: requestID, result: .object([
                "protocolVersion": .string(Self.versions.contains(requested) ? requested : Self.protocolVersion),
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
        do {
            guard try router.getConfig().scopes.telegraphMCP else {
                throw ToolIssue("telegraph_mcp_scope", "Enable Telegraph in Ballast Settings", code: "disabled")
            }
            guard let args = (obj["arguments"] ?? .object([:])).objectValue else {
                throw ToolIssue("arguments", "Expected an object")
            }
            if TrainingSchemas.inputs[name] != nil {
                let value = try await trainingTool(name, args)
                return try reply(id: id, value: value, legacyArrayKey: name == "list_planned_workouts" ? "workouts" : nil)
            }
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
            let issue = ToolIssue(error)
            return (try? reply(id: id, value: issue.result, isError: true))
                ?? MCPResponse(id: id, error: MCPErrorObject(code: -32603, message: "Cannot encode error"))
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
        if let key = args.keys.sorted().first(where: {
            $0 == "telegraph_mcp_scope" || $0 == "strength_scope" || $0.contains("grant") || $0.hasPrefix("training_")
        }) {
            throw ToolIssue(key, "Only Ballast can change agent or training access", code: "forbidden")
        }
        let scopes = try router.getConfig().scopes
        for (field, granted) in [("journal_scope", scopes.journal), ("healthspan_scope", scopes.healthspan)] {
            if !granted && args[field] == .bool(true) {
                throw ToolIssue(field, "Re-enable this scope in Ballast Settings", code: "forbidden")
            }
        }
        for key in ["body_outlier_discovery", "vitals_outlier_discovery", "journal_scope", "healthspan_scope"]
        where args[key] != nil && args[key]?.boolValue == nil {
            throw ToolIssue(key, "Expected a Boolean")
        }
        var aiMode: BallastAIMode?
        if let rawMode = args["ai_mode"]?.stringValue, !rawMode.isEmpty {
            guard let parsed = BallastAIMode(rawValue: rawMode) else {
                throw TelegraphError.invalidArguments("Invalid ai_mode '\(rawMode)' (expected off, onDeviceOnly, applePrivateCloudCompute)")
            }
            aiMode = parsed
        }
        let patch = BallastConfigPatch(
            journalScope: args["journal_scope"]?.boolValue,
            privateWebhooksScope: args["private_webhooks_scope"]?.boolValue,
            rawMacroMCPWriteScope: args["raw_macro_mcp_write_scope"]?.boolValue,
            healthspanScope: args["healthspan_scope"]?.boolValue,
            aiMode: aiMode,
            sleepGoalHours: try optionalDouble(args, key: "sleep_goal_hours"),
            maxHeartRateBPM: try optionalDouble(args, key: "max_heart_rate_bpm"),
            preferredSleepSource: args["preferred_sleep_source"]?.stringValue,
            bodyOutlierDiscovery: args["body_outlier_discovery"]?.boolValue,
            vitalsOutlierDiscovery: args["vitals_outlier_discovery"]?.boolValue,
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
        let minimum = max(JournalImpactCalculator.minimumPairs, args["min_samples"]?.intValue ?? 3)
        switch args["outcome"] {
        case .string("weight"):
            return try encodePretty(try router.weightTagImpacts(days: days, minSamplesPerGroup: minimum))
        case nil, .string("recovery"):
            return try encodePretty(try router.journalImpacts(days: days, minSamplesPerGroup: minimum))
        default:
            throw ToolIssue("outcome", "Choose recovery or weight")
        }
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
        let health: [JSONValue] = [
            .object([
                "name": .string("get_cockpit_snapshot"),
                "description": .string("Return scores, Health Monitor, latest measured body values and trend estimates, daily timeline, and permitted Healthspan and Journal details."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "date": .object(["type": .string("string"), "description": .string("Optional YYYY-MM-DD target day (defaults to latest synced day)")])
                    ])
                ])
            ]),
            .object([
                "name": .string("explain_recovery"),
                "description": .string("Explain Recovery from the day's readings and preceding 60-day baselines, including samples withheld by vitals discovery."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "date": .object(["type": .string("string"), "description": .string("Optional YYYY-MM-DD day")])
                    ])
                ])
            ]),
            .object([
                "name": .string("get_trends"),
                "description": .string("Return 1–365 days of scores, body trends, cardio records and permitted Healthspan data. Vitals discovery adds markers, raw and typical means and weekly rhythms."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "days": .object(["type": .string("integer"), "minimum": .int(1), "maximum": .int(365), "default": .int(30)])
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
                "description": .string("Read Ballast scopes, independent body and vitals discovery modes, calibration, AI mode and nutrition safeguards."),
                "inputSchema": .object(["type": .string("object"), "properties": .object([:])])
            ]),
            .object([
                "name": .string("set_ballast_config"),
                "description": .string("Patch discovery modes, AI mode, calibration and sharing preferences. Restore disabled Journal or Healthspan access on iPhone."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "body_outlier_discovery": .object(["type": .string("boolean"), "description": .string("Use Tare’s robust trend and flag unusual measurements. Off by default.")]),
                        "vitals_outlier_discovery": .object(["type": .string("boolean"), "description": .string("Protect Recovery baselines and report weekly patterns. Off by default.")]),
                        "journal_scope": .object(["type": .string("boolean")]),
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
                "description": .string("Compare next-day readings by Journal and Gram tags. Weight requires body discovery and compares logged days by mean residual (kg) and confirmed spike rates (0–1). Associations do not establish cause."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "days": .object(["type": .string("integer"), "default": .int(90)]),
                        "outcome": .object(["type": .string("string"), "enum": .array([.string("recovery"), .string("weight")]), "default": .string("recovery")]),
                        "min_samples": .object(["type": .string("integer"), "minimum": .int(3), "default": .int(3)])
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
        return health + TrainingSchemas.definitions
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
