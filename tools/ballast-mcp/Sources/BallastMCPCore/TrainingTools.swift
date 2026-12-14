// TrainingTools — MCP views of the shared calendar and the phone's change queue.
// INVARIANT: The host fixes the principal. Only the phone commits calendar changes.
// WHY: All clients use the same preview, approval, replay and scheduler rules as Train.

import BulkheadHealth
import CryptoKit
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
    func reply(id: JSONValue, value: JSONValue, isError: Bool = false, legacyArrayKey: String? = nil) throws -> MCPResponse {
        let text = String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
        let object = legacyArrayKey.map { JSONValue.object([$0: value]) } ?? value
        return MCPResponse(id: id, result: .object([
            "structuredContent": object,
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
        case "get_strength_context":
            return try strength(args)
        case "get_training_context":
            var context = try wire(router.trainingContext(agentID: agentID)).objectValue ?? [:]
            context["agent_id"] = .string(agentID)
            context["actions"] = grant.allows(.trainingWrite) ? context["actions"] : .array([])
            context["automatic"] = .bool(grant.allows(.trainingWrite))
            if !grant.allows(.settingsRead) { context["last_health_sync"] = nil }
            if !grant.allows(.workoutsRead) {
                for key in ["recent", "upcoming"] {
                    context[key] = .array((context[key]?.arrayValue ?? []).map { row in
                        .object(row.objectValue?.filter { $0.key != "workout_id" } ?? [:])
                    })
                }
            }
            return .object(context)
        case "get_training_program":
            return try program(args, grant: grant)
        case "preview_training_change", "apply_training_change":
            guard let raw = args["change_id"]?.stringValue, let change = UUID(uuidString: raw),
                  let revision = args["base_revision"]?.intValue, let input = args["actions"] else {
                throw ToolIssue("arguments", "Supply change_id, base_revision and actions")
            }
            let batch = TrainingBatch(id: change, baseRevision: revision, actions: try decode(input),
                                      customExercises: try args["custom_exercises"].map { try decode($0) })
            if name == "preview_training_change" {
                return try wire(router.trainingPreview(batch, agentID: agentID, grantID: grant.id))
            }
            guard let digest = args["digest"]?.stringValue else { throw ToolIssue("digest", "Preview the batch first") }
            return try await wire(router.submitTraining(batch, digest: digest, agentID: agentID, grantID: grant.id))
        case "schedule_watch_workout":
            return try await oneOff(plan: decodeWatchWorkout(args), args: args, grant: grant)
        case "cancel_planned_workout":
            return try await oneOff(plan: nil, args: args, grant: grant)
        case "list_planned_workouts":
            return try plannedWorkouts(args)
        default:
            throw ToolIssue("name", "Unsupported training tool")
        }
    }

    private func strength(_ args: ToolFields) throws -> JSONValue {
        let config = try router.getConfig()
        guard config.scopes.strength, config.features?.strength != false else {
            throw ToolIssue("strength_scope", "Enable strength sharing in Ballast first.", code: "disabled")
        }
        let calendar = try router.trainingCalendar()
        let library = calendar.strengthLibrary
        let gym = args["gym"]?.stringValue
        let variant = args["variant_id"]?.stringValue
        let execution = args["execution_id"]?.stringValue.flatMap(UUID.init(uuidString:))
        let session = args["session_id"]?.stringValue.flatMap(UUID.init(uuidString:))
        let offset = args["offset"]?.intValue ?? 0
        let variants = library.search(args["query"]?.stringValue ?? "", gym: gym, recent: calendar.recentVariants(gym: gym))
            .filter { variant == nil || $0.id == variant }
        let stations = library.stations.filter { gym == nil || $0.gym == gym }
        var output: ToolFields = [
            "revision": .int(calendar.revision), "stations": try wire(stations),
            "variants": try wire(Array(variants.prefix(40))), "history": .array([])
        ]
        let fromDay = args["from_day"]?.stringValue
        let throughDay = args["through_day"]?.stringValue
        let allHevy = (try? router.hevyWorkouts(since: nil, limit: nil)) ?? []
        let hevyTemplates = (try? router.hevyState())?.templatesByID ?? [:]
        if fromDay != nil || throughDay != nil {
            guard let fromDay, let throughDay else {
                throw ToolIssue("from_day", "Supply both from_day and through_day for muscle volume.")
            }
            if fromDay > throughDay { throw ToolIssue("through_day", "Must be on or after from_day") }
            let programID = args["program_id"]?.stringValue.flatMap(UUID.init(uuidString:))
            let volume = MuscleVolumeEngine.weeklyVolume(
                calendar: calendar,
                hevyWorkouts: allHevy,
                hevyTemplates: hevyTemplates,
                fromDay: fromDay,
                throughDay: throughDay,
                programID: programID
            )
            output["muscle_volume"] = try wire(volume)
            let programSessionIDs: Set<UUID>? = programID.map { pid in
                Set(calendar.entries.filter { $0.slot.programID == pid }.map(\.id))
            }
            let rangeHevy = allHevy.filter { workout in
                let day = BulkheadHealthCodec.dayString(from: workout.startTime)
                guard day >= fromDay && day <= throughDay else { return false }
                if let programSessionIDs {
                    guard let sid = workout.linkedSessionID, programSessionIDs.contains(sid) else { return false }
                }
                return true
            }
            if !rangeHevy.isEmpty {
                output["hevy_workouts"] = try wire(Array(rangeHevy.prefix(25)))
            }
        }
        guard session != nil || execution != nil || variant != nil else { return .object(output) }
        let entries = calendar.entries.filter {
            $0.lift != nil && (session == nil || $0.id == session) && (execution == nil || $0.lift?.id == execution)
        }
            .sorted { ($0.lift?.startedAt ?? .distantPast, $0.id.uuidString) > ($1.lift?.startedAt ?? .distantPast, $1.id.uuidString) }
        var results = [JSONValue]()
        var seen = 0
        var representedSessionIDs = Set<UUID>()
        var representedExecutionIDs = Set<UUID>()
        for entry in entries {
            guard let log = entry.lift else { continue }
            representedSessionIDs.insert(entry.id)
            representedExecutionIDs.insert(log.id)
            if let wid = entry.workoutID { representedExecutionIDs.insert(wid) }
            for row in log.rows.reversed() {
                guard variant == nil || variant == row.exercise.variantID,
                      gym == nil || gym == library.station(row.exercise.stationID)?.gym else { continue }
                defer { seen += 1 }
                if seen < offset { continue }
                if results.count == 40 {
                    output["next_offset"] = .int(seen)
                    output["history"] = .array(results)
                    return .object(output)
                }
                var item = try wire(row).objectValue ?? [:]
                item["source"] = .string("ballast")
                item["session_id"] = .string(entry.id.uuidString)
                item["execution_id"] = .string(log.id.uuidString)
                item["skipped"] = .bool(row.performance == nil)
                item["warmup"] = .bool(row.isWarmup)
                item["set_type"] = .string(row.setKind.rawValue)
                if log.plan.indices.contains(row.index) {
                    item["planned"] = try wire(log.plan[row.index])
                } else {
                    item["added_during_session"] = .bool(true)
                }
                item["finished"] = .bool(log.finishedAt != nil)
                if let effort = log.workoutEffort { item["workout_effort"] = .int(effort) }
                results.append(.object(item))
            }
        }
        let matchingHevy = allHevy.filter { workout in
            if let sid = workout.linkedSessionID, representedSessionIDs.contains(sid) { return false }
            if let hid = workout.linkedHealthWorkoutID, representedExecutionIDs.contains(hid) { return false }
            if let session, workout.linkedSessionID != session { return false }
            if let execution, workout.linkedHealthWorkoutID != execution && UUID(uuidString: workout.id) != execution { return false }
            return true
        }
        if !matchingHevy.isEmpty, (session != nil || execution != nil) {
            output["hevy_workouts"] = try wire(Array(matchingHevy.prefix(10)))
        }
        for workout in matchingHevy {
            for exercise in workout.exercises.reversed() {
                let matchedVariant = HevyExerciseMatcher.matchVariant(title: exercise.title, library: library)
                if let variant, matchedVariant?.id != variant { continue }
                for set in exercise.sets.reversed() {
                    defer { seen += 1 }
                    if seen < offset { continue }
                    if results.count == 40 {
                        output["next_offset"] = .int(seen)
                        output["history"] = .array(results)
                        return .object(output)
                    }
                    var item: ToolFields = [
                        "source": .string("hevy"),
                        "hevy_workout_id": .string(workout.id),
                        "workout_title": .string(workout.title),
                        "exercise_title": .string(exercise.title),
                        "exercise_template_id": .string(exercise.exerciseTemplateId),
                        "started_at": .string(BulkheadHealthCodec.iso8601String(from: workout.startTime)),
                        "finished_at": .string(BulkheadHealthCodec.iso8601String(from: workout.endTime)),
                        "set_index": .int(set.index),
                        "set_type": .string(set.type.rawValue),
                        "warmup": .bool(!set.type.isWorking),
                        "skipped": .bool(false),
                        "finished": .bool(true)
                    ]
                    if let matchedVariant { item["variant_id"] = .string(matchedVariant.id) }
                    if let sid = workout.linkedSessionID { item["session_id"] = .string(sid.uuidString) }
                    if let hid = workout.linkedHealthWorkoutID { item["execution_id"] = .string(hid.uuidString) }
                    if let w = set.weightKg { item["weight_kg"] = .double(w) }
                    if let r = set.reps { item["reps"] = .int(r) }
                    if let d = set.durationSeconds { item["duration_seconds"] = .int(d) }
                    if let rpe = set.rpe { item["rpe"] = .double(rpe) }
                    if let e1rm = set.estimated1RMKg { item["estimated_1rm_kg"] = .double((e1rm * 10.0).rounded() / 10.0) }
                    results.append(.object(item))
                }
            }
        }
        output["history"] = .array(results)
        return .object(output)
    }

    private func program(_ args: ToolFields, grant: AgentGrant) throws -> JSONValue {
        let config = try router.getConfig()
        let features = config.features ?? BallastFeatures()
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
        let shareStrength = features.strength && config.scopes.strength && grant.allows(.strengthRead)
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
                var plan = slot
                if !shareStrength {
                    for i in plan.exercises.indices {
                        plan.exercises[i].stationID = nil
                        if plan.exercises[i].variantID.flatMap(UUID.init(uuidString:)) != nil {
                            plan.exercises[i].variantID = nil
                        }
                    }
                }
                row["slot"] = try wire(plan)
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

    private func decodeWatchWorkout(_ args: ToolFields) throws -> PlannedWatchWorkout {
        let scheduledFor: Date
        if let iso = args["scheduled_for"]?.stringValue {
            let timestamp = ISO8601DateFormatter()
            timestamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            guard let date = timestamp.date(from: iso) ?? ISO8601DateFormatter().date(from: iso) else {
                throw ToolIssue("scheduled_for", "Expected an ISO 8601 timestamp with an offset")
            }
            scheduledFor = date
        } else {
            let calendar = Calendar.current
            guard let day = calendar.date(byAdding: .day, value: 1, to: Date()),
                  let date = calendar.date(bySettingHour: 8, minute: 0, second: 0, of: day) else {
                throw ToolIssue("scheduled_for", "Choose a start time")
            }
            scheduledFor = date
        }
        return PlannedWatchWorkout(
            kind: args["kind"]?.stringValue.flatMap(WorkoutPlanKind.init(rawValue:)) ?? .custom,
            activityType: args["activity_type"]?.stringValue ?? "", isIndoor: args["is_indoor"]?.boolValue ?? false,
            displayName: args["display_name"]?.stringValue ?? "", scheduledFor: scheduledFor,
            warmup: try args["warmup"].map { try decode($0) },
            blocks: try args["blocks"].map { try decode($0) } ?? [],
            cooldown: try args["cooldown"].map { try decode($0) },
            singleGoal: try args["single_goal"].map { try decode($0) },
            pacerDistanceMeters: args["pacer_distance_meters"]?.doubleValue,
            pacerDurationSeconds: args["pacer_duration_seconds"]?.doubleValue, notes: args["notes"]?.stringValue
        )
    }

    // The compatibility surface accepts a single standalone session. Edits need an observed revision.
    private func oneOff(plan: PlannedWatchWorkout?, args: ToolFields, grant: AgentGrant) async throws -> JSONValue {
        let features = try router.getConfig().features ?? BallastFeatures()
        guard features.running else { throw ToolIssue("activity", "Running is disabled.", code: "disabled") }
        let explicitID = args["id"]?.stringValue.flatMap(UUID.init(uuidString:))
        let sessionID = try explicitID ?? stableID("session", args.filter { $0.key != "base_revision" })
        let changeID = try stableID(plan == nil ? "cancel" : "schedule", args)
        func result(_ receipt: TrainingReceipt) throws -> JSONValue {
            .object(["session_id": .string(sessionID.uuidString), "receipt": try wire(receipt)])
        }
        if let existing = try router.trainingReceipt(id: changeID, agentID: agentID) {
            return try result(existing)
        }
        let calendar = try router.trainingCalendar()
        let revision = args["base_revision"]?.intValue
        if let current = calendar.entries.first(where: { $0.id == sessionID && features.allows($0.slot) }) {
            guard current.slot.programID == nil, current.slot.watchPlan != nil else {
                throw ToolIssue("id", "Use preview_training_change for program sessions or strength")
            }
            guard revision != nil else { throw ToolIssue("base_revision", "Read the calendar revision before changing a workout") }
        } else if plan == nil {
            throw ToolIssue("id", "Wait until the phone has processed the queued request.")
        } else if try router.pendingTraining(agentID: agentID).contains(where: { request in
            request.actions.contains { $0.slot?.id == sessionID }
        }) {
            throw ToolIssue("id", "A change to this workout is already queued", code: "conflict")
        }
        let action: TrainingAction
        if let plan {
            var slot = TrainingSlot(watchPlan: plan)
            slot.id = sessionID
            action = .put(slot)
        } else {
            action = .cancel(sessionID)
        }
        let batch = TrainingBatch(id: changeID, baseRevision: revision ?? calendar.revision, actions: [action])
        let preview = try router.trainingPreview(batch, agentID: agentID, grantID: grant.id)
        return try await result(router.submitTraining(batch, digest: preview.digest, agentID: agentID, grantID: grant.id))
    }

    /// UUIDv8 content key for pre-batch callers. Missing dates use a local day, never a subsecond clock.
    private func stableID(_ purpose: String, _ args: ToolFields) throws -> UUID {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let fallback = args["scheduled_for"] == nil && purpose != "cancel" ? BulkheadHealthCodec.dayString(from: Date()) : ""
        var data = Data("\(agentID)|\(purpose)|\(fallback)|".utf8)
        data.append(try encoder.encode(args))
        var b = Array(SHA256.hash(data: data).prefix(16))
        b[6] = b[6] & 0x0f | 0x80
        b[8] = b[8] & 0x3f | 0x80
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                           b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    private func plannedWorkouts(_ args: ToolFields) throws -> JSONValue {
        guard try router.getConfig().features?.running != false else { return .array([]) }
        let calendar = try router.trainingCalendar()
        var plans: [UUID: (plan: PlannedWatchWorkout, status: PlannedWorkoutStatus)] = [:]
        for entry in calendar.entries {
            guard let plan = entry.slot.watchPlan else { continue }
            let status: PlannedWorkoutStatus = switch entry.status {
            case .completed: .completed
            case .cancelled, .skipped: .cancelled
            case .planned: entry.delivery == .scheduled ? .scheduled : .pending
            }
            plans[entry.id] = (plan, status)
        }
        for request in try router.pendingTraining(agentID: agentID) {
            for action in request.actions {
                if let plan = action.slot?.watchPlan, plans[plan.id] == nil { plans[plan.id] = (plan, .pending) }
            }
        }
        let filter = args["status"]?.stringValue
        let sorted = plans.values.filter { filter == nil || $0.status.rawValue == filter }
            .sorted { ($0.plan.scheduledFor, $0.plan.id.uuidString) < ($1.plan.scheduledFor, $1.plan.id.uuidString) }
        let encoder = BulkheadHealthCodec.makeEncoder()
        let decoder = JSONDecoder()
        return .array(try sorted.map { item in
            var fields = try decoder.decode(ToolFields.self, from: encoder.encode(item.plan))
            fields["status"] = .string(item.status.rawValue)
            return .object(fields)
        })
    }
}
