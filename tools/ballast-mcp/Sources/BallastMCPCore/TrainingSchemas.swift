// TrainingSchemas — Shared JSON shapes for MCP discovery and strict request decoding.
// INVARIANT: Tool arguments cannot choose an agent, override locks or bypass the phone.
// WHY: Reject unsupported fields before Codable silently drops part of a prescription.

import Foundation
import BulkheadHealth

enum ToolSchemas {
    static let string = JSONValue.object(["type": .string("string")])
    static let number = JSONValue.object(["type": .string("number")])
    static let bool = JSONValue.object(["type": .string("boolean")])
    static let uuid = JSONValue.object(["type": .string("string"), "format": .string("uuid")])
    static let day = JSONValue.object(["type": .string("string"), "format": .string("date")])
    private static let time = JSONValue.object(["type": .string("string"), "pattern": .string("^([01][0-9]|2[0-3]):[0-5][0-9]$")])
    private static let zone = JSONValue.object(["type": .string("string"), "description": .string("IANA time zone for local day and time")])

    static func object(_ fields: ToolFields, _ required: [String] = [], open: Bool = false) -> JSONValue {
        .object(["type": .string("object"), "properties": .object(fields),
                 "additionalProperties": .bool(open), "required": .array(required.map(JSONValue.string))])
    }

    static func array(_ item: JSONValue, min: Int = 0, max: Int? = nil) -> JSONValue {
        var fields: ToolFields = ["type": .string("array"), "items": item, "minItems": .int(min)]
        if let max { fields["maxItems"] = .int(max) }
        return .object(fields)
    }

    static func integer(_ min: Int = 0, _ max: Int? = nil) -> JSONValue {
        var fields: ToolFields = ["type": .string("integer"), "minimum": .int(min)]
        if let max { fields["maximum"] = .int(max) }
        return .object(fields)
    }

    static func choice(_ values: String...) -> JSONValue {
        .object(["type": .string("string"), "enum": .array(values.map(JSONValue.string))])
    }

    private static let program = object([
        "id": uuid, "name": string, "start_day": day, "time_zone": zone, "weeks": integer(1, 52)
    ], ["id", "name", "start_day", "time_zone", "weeks"])

    private static let goal = object([
        "display_name": string, "goal_kind": choice("open", "timeSeconds", "distanceMeters", "energyKcal"),
        "goal_value": number
    ], ["goal_kind"])

    private static let step = object([
        "display_name": string, "goal_kind": choice("open", "timeSeconds", "distanceMeters", "energyKcal"),
        "goal_value": number, "alert_min": number, "alert_max": number,
        "alert_kind": choice("heartRateZone", "heartRateRange", "paceRangeSecondsPerKm", "powerRangeWatts", "cadenceRange")
    ], ["goal_kind"])

    private static let blocks = array(object([
        "iterations": integer(1, 100), "work": step, "recovery": step
    ], ["iterations", "work"]), max: 64)

    private static let exercises = array(object([
        "variant_id": string, "station_id": uuid, "pair_total": bool, "seconds": integer(1, 86400), "rir": number,
        "policy": object(["max_jump_percent": integer(0, 100), "allow_more_reps": bool],
                         ["max_jump_percent", "allow_more_reps"]),
        "name": string, "group": string, "sets": integer(1, 100),
        "warmups": array(object(["count": integer(1, 86400), "load": number, "rest_seconds": integer(0, 3600)],
                                ["count"]), max: 12),
        "transition_seconds": integer(0, 3600),
        "min_reps": integer(1, 1000), "max_reps": integer(1, 1000),
        "load": number, "unit": choice("kg", "lb"), "rpe": number, "rest_seconds": integer(0, 3600)
    ], ["name"]), max: 64)

    private static let kind = choice("custom", "singleGoal", "pacer")
    private static let slot = object([
        "id": uuid, "program_id": uuid, "series_id": uuid, "day": day, "time": time, "time_zone": zone,
        "title": string, "order": integer(0, 999), "activity": string, "indoor": bool, "kind": kind,
        "goal": goal, "warmup": step, "blocks": blocks, "cooldown": step,
        "distance_meters": number, "duration_seconds": number, "exercises": exercises, "notes": string
    ], ["id", "title", "day", "time_zone"])

    private static let action = JSONValue.object(["oneOf": .array([
        object(["kind": choice("program"), "program": program], ["kind", "program"]),
        object(["kind": choice("put"), "slot": slot, "repeat_weeks": integer(1, 52)], ["kind", "slot"]),
        object(["kind": choice("move"), "id": uuid, "day": day, "time": time], ["kind", "id", "day"]),
        object(["kind": choice("skip", "cancel"), "id": uuid], ["kind", "id"])
    ])])

    private static let muscleGroup = JSONValue.object([
        "type": .string("string"),
        "enum": .array(MuscleGroup.allCases.map { .string($0.rawValue) })
    ])

    private static let batch: ToolFields = [
        "custom_exercises": array(object([
            "id": uuid, "name": string, "family": string, "aliases": array(string, max: 16),
            "kind": choice("dumbbell", "barbell", "stack", "assistance", "bodyweight"),
            "measure": choice("reps", "eachSide", "seconds"),
            "primary_muscles": array(muscleGroup, max: 8),
            "secondary_muscles": array(muscleGroup, max: 12)
        ], ["id", "name", "family", "kind", "measure", "aliases"]), min: 1, max: 64),
        "change_id": uuid, "base_revision": integer(), "actions": array(action, min: 1, max: 512)
    ]

    private static let receipt = object([
        "id": uuid, "status": choice("queued", "accepted", "revised", "rejected"), "revision": integer(),
        "agent_id": string, "digest": string, "applied_digest": string, "message": string
    ], ["id", "status", "revision", "agent_id", "digest"], open: true)

    private static let preview = object([
        "base_revision": integer(), "digest": string, "created": integer(), "updated": integer(),
        "cancelled": integer(), "skipped": integer(), "affected_ids": array(uuid),
        "watch_changes": integer(), "requires_approval": bool
    ], ["digest", "base_revision", "created", "updated", "cancelled", "skipped", "watch_changes", "requires_approval"], open: true)

    private static let outcomes = array(object([
        "id": uuid, "title": string, "day": day, "status": string, "workout_id": uuid
    ], ["id", "day", "status"], open: true))

    private static let context = object([
        "agent_id": string, "revision": integer(), "programs": array(program),
        "activities": array(string), "actions": array(string), "window_days": integer(),
        "capacity": integer(), "last_reconciled_at": string, "authorization": string,
        "last_health_sync": string, "recent": outcomes, "upcoming": outcomes,
        "grant": object(["agent_id": string, "program_id": uuid, "through_day": day, "actions": array(string)], open: true)
    ], ["agent_id", "revision", "programs", "actions", "activities", "window_days"], open: true)

    private static let calendar = object([
        "revision": integer(), "programs": array(program), "total": integer(), "offset": integer(),
        "next_offset": integer(), "receipt": receipt,
        "sessions": array(object([
            "id": uuid, "program_id": uuid, "series_id": uuid, "day": day, "time": time, "time_zone": zone,
            "title": string, "activity": string, "status": string, "pinned": bool, "delivery": string,
            "watch_completed": bool, "workout_id": uuid, "slot": slot
        ], ["id", "day", "title", "activity", "pinned", "status", "delivery", "watch_completed"]))
    ], ["revision", "programs", "sessions", "total", "offset"])

    static func tool(_ name: String, _ description: String, _ input: JSONValue, _ output: JSONValue,
                             write: Bool = false, destructive: Bool = false) -> JSONValue {
        .object([
            "name": .string(name), "description": .string(description), "inputSchema": input,
            "outputSchema": output,
            "annotations": .object(["readOnlyHint": .bool(!write), "idempotentHint": .bool(true),
                                    "destructiveHint": .bool(destructive), "openWorldHint": .bool(write)])
        ])
    }

    private static let watchReceipt = object(["session_id": uuid, "receipt": receipt], ["session_id", "receipt"])

    static let training: [JSONValue] = [
        tool("get_strength_context",
             "Read-only. Search variants by query, muscle group or gym. Supply execution_id from workout.finished, session_id or variant_id for actual sets (including synced Hevy logs with weight, reps, RPE, and estimated 1RM), skips and substitutions, newest first. Supply from_day and through_day for planned vs performed weekly muscle volume (1.0 primary, 0.5 secondary). Each history page has up to 40 rows. Station weights are individual dumbbells or one plate per available pair. Bar or stack starts at base. Use the returned IDs in a preview, seconds for timed work and pair_total only for two dumbbells.",
             object(["query": string, "gym": string, "variant_id": string, "session_id": uuid, "execution_id": uuid,
                     "from_day": day, "through_day": day, "program_id": uuid, "offset": integer(0, 1_000_000)]),
             object(["revision": integer(), "variants": array(object([:], open: true)),
                     "stations": array(object([:], open: true)), "history": array(object([:], open: true)),
                     "hevy_workouts": array(object([:], open: true)),
                     "muscle_volume": object([:], open: true),
                     "next_offset": integer()], ["revision", "variants", "stations", "history"], open: true)),
        tool("get_training_context",
             "Read program summaries, permitted actions, recent outcomes, schedule capacity and freshness. Use get_workouts for workout metrics.",
             object([:]), context),
        tool("get_training_program",
             "Read accepted sessions in an inclusive local date range, ordered by day and time. Use change_id alone for a receipt without sessions. Set detail for full prescriptions. Follow next_offset for more.",
             object(["program_id": uuid, "session_id": uuid, "from_day": day, "through_day": day,
                     "change_id": uuid, "detail": bool, "offset": integer(0, 1_000_000), "limit": integer(1, 100)]),
             calendar),
        tool("preview_training_change",
             "Validate one batch without writing. Supply stable UUIDs. Define a program before its sessions. Each put sets a whole slot. repeat_weeks includes the first week. Use custom for alerts, singleGoal for one goal, pacer for distance with time, or activity strength_training with exercises. Use custom_exercises only with strength sharing, a fresh UUID and a matching variant_id in the same batch. Changes auto-apply unless Require approval is enabled on iPhone. Strength sets exclude warmups. A warmup count uses the movement’s reps or seconds. transition_seconds is the rest between paired exercises. Only timed cardio syncs to Watch. Pinned and completed sessions are protected.",
             object(batch, ["change_id", "base_revision", "actions"]), preview),
        tool("apply_training_change",
             "Queue the exact previewed batch plus digest. Ballast checks the grant again before automatic application. Changes (including custom exercises) auto-apply unless Require approval is enabled on iPhone. A revised receipt carries applied_digest. Reuse change_id for retries. Read the receipt and scheduler state separately. Queued never means scheduled.",
             object(batch.merging(["digest": string]) { _, new in new }, ["change_id", "base_revision", "actions", "digest"]),
             receipt, write: true, destructive: true),
        tool("schedule_watch_workout",
             "Queue one standalone workout. Repeated identical requests share an ID. Use scheduled_for with an ISO 8601 offset or default to 08:00 tomorrow, Mac local time. A change to an existing workout requires its ID and current base_revision. Use preview_training_change for programs.",
             object(["id": uuid, "base_revision": integer(), "kind": kind, "activity_type": string,
                     "display_name": string, "is_indoor": bool, "scheduled_for": string,
                     "warmup": step, "blocks": blocks, "cooldown": step, "single_goal": goal,
                     "pacer_distance_meters": number, "pacer_duration_seconds": number, "notes": string],
                    ["activity_type", "display_name"]), watchReceipt, write: true, destructive: true),
        tool("list_planned_workouts",
             "List Watch workouts plus this agent's pending requests. Use get_training_program for strength and delivery states.",
             object(["status": choice("pending", "scheduled", "completed", "cancelled")]),
             object(["workouts": array(object([:], open: true))], ["workouts"])),
        tool("cancel_planned_workout",
             "Queue cancellation of one accepted standalone workout using the current calendar revision. For pending changes, wait for the phone to process them.",
             object(["id": uuid, "base_revision": integer()], ["id", "base_revision"]),
             watchReceipt, write: true, destructive: true)
    ]

    static let trainingNames = Set(training.compactMap { $0.objectValue?["name"]?.stringValue })

    // Only the schema vocabulary generated above is accepted. Further domain rules live in BulkheadHealth.
    static func check(_ value: JSONValue, against shape: JSONValue, field: String) throws {
        guard let schema = shape.objectValue else { throw ToolIssue(field, "Invalid input schema") }
        if let variants = schema["oneOf"]?.arrayValue {
            if variants.contains(where: { $0.objectValue?["type"] == .string("string") }) {
                guard let match = variants.first(where: {
                    $0.objectValue?["type"] == .string(value.stringValue == nil ? "object" : "string")
                }) else { throw ToolIssue(field, "Expected a string or object") }
                return try check(value, against: match, field: field)
            }
            guard let kind = value.objectValue?["kind"], let variant = variants.first(where: {
                $0.objectValue?["properties"]?.objectValue?["kind"]?.objectValue?["enum"]?.arrayValue?.contains(kind) == true
            }) else { throw ToolIssue(field + ".kind", "Use program, put, move, skip or cancel") }
            try check(value, against: variant, field: field)
            return
        }
        switch schema["type"]?.stringValue {
        case "object":
            guard let obj = value.objectValue, let fields = schema["properties"]?.objectValue else {
                throw ToolIssue(field, "Expected an object")
            }
            for key in (schema["required"]?.arrayValue ?? []).compactMap(\.stringValue) where obj[key] == nil {
                throw ToolIssue(field + "." + key, "Required field")
            }
            for (key, v) in obj {
                guard let nested = fields[key] else { throw ToolIssue(field + "." + key, "Unsupported field") }
                try check(v, against: nested, field: field + "." + key)
            }
        case "array":
            guard let list = value.arrayValue, let item = schema["items"],
                  list.count >= (schema["minItems"]?.intValue ?? 0),
                  list.count <= (schema["maxItems"]?.intValue ?? .max) else {
                throw ToolIssue(field, "Expected an array within the declared size range")
            }
            for (index, v) in list.enumerated() { try check(v, against: item, field: "\(field)[\(index)]") }
        case "integer":
            guard let n = value.intValue, n >= (schema["minimum"]?.intValue ?? .min),
                  n <= (schema["maximum"]?.intValue ?? .max) else { throw ToolIssue(field, "Integer outside range") }
        case "number":
            guard let n = value.doubleValue, n.isFinite,
                  n >= (schema["minimum"]?.doubleValue ?? -.infinity),
                  n <= (schema["maximum"]?.doubleValue ?? .infinity) else {
                throw ToolIssue(field, "Expected a number within the declared range")
            }
            if let step = schema["multipleOf"]?.doubleValue, n.truncatingRemainder(dividingBy: step) != 0 {
                throw ToolIssue(field, "Value must use the declared step")
            }
        case "boolean":
            guard value.boolValue != nil else { throw ToolIssue(field, "Expected true or false") }
        case "string":
            guard let s = value.stringValue else { throw ToolIssue(field, "Expected a string") }
            if let values = schema["enum"]?.arrayValue, !values.contains(value) { throw ToolIssue(field, "Unsupported value") }
            if schema["format"] == .string("date"), !GramMealValidator.isValidDayString(s) {
                throw ToolIssue(field, "Expected YYYY-MM-DD")
            }
            if schema["format"] == .string("uuid"), UUID(uuidString: s) == nil {
                throw ToolIssue(field, "Expected a UUID")
            }
            if let pattern = schema["pattern"]?.stringValue, s.range(of: pattern, options: .regularExpression) == nil {
                throw ToolIssue(field, "Expected HH:mm")
            }
        default: throw ToolIssue(field, "Unsupported input schema")
        }
    }
}
