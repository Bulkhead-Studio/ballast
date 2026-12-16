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

    private static let kind = choice("custom", "singleGoal", "pacer")
    private static let slot = object([
        "id": uuid, "program_id": uuid, "series_id": uuid, "day": day, "time": time, "time_zone": zone,
        "title": string, "order": integer(0, 999), "activity": string, "indoor": bool, "kind": kind,
        "goal": goal, "warmup": step, "blocks": blocks, "cooldown": step,
        "distance_meters": number, "duration_seconds": number, "notes": string
    ], ["id", "title", "day", "time_zone"])

    private static let action = JSONValue.object(["oneOf": .array([
        object(["kind": choice("program"), "program": program], ["kind", "program"]),
        object(["kind": choice("put"), "slot": slot, "repeat_weeks": integer(1, 52)], ["kind", "slot"]),
        object(["kind": choice("move"), "id": uuid, "day": day, "time": time], ["kind", "id", "day"]),
        object(["kind": choice("skip", "cancel"), "id": uuid], ["kind", "id"])
    ])])

    private static let batch: ToolFields = [
        "change_id": uuid, "base_revision": integer(), "actions": array(action, min: 1, max: 512)
    ]

    private static func trainingTool(_ name: String, _ description: String, _ input: JSONValue,
                                     write: Bool = false) -> JSONValue {
        .object([
            "name": .string(name), "description": .string(description), "inputSchema": input,
            "annotations": .object(["readOnlyHint": .bool(!write), "idempotentHint": .bool(true),
                                    "destructiveHint": .bool(write), "openWorldHint": .bool(write)])
        ])
    }

    static let training: [JSONValue] = [
        trainingTool("read_training",
                     "context (default) gives permissions, calendar revision and capacity. program lists accepted sessions and Watch delivery, with optional filters, detail and paging. Use program + change_id for a receipt. pending lists Watch workouts and your queued session changes. Filter by status. status + change_id returns only your phone decision.",
                     object(["view": choice("context", "program", "pending", "status"),
                             "program_id": uuid, "session_id": uuid, "from_day": day, "through_day": day,
                             "change_id": uuid, "detail": bool, "offset": integer(0, 1_000_000), "limit": integer(1, 100),
                             "status": choice("pending", "scheduled", "completed", "cancelled")])),
        trainingTool("preview_training_change",
                     "Check one session or a batch without scheduling. Use stable UUIDs and the current revision. put replaces one slot, repeat_weeks includes week one. Only timed slots sync to Watch. Returns a 10-minute draft_id for apply_training_change.",
                     object(batch, ["change_id", "base_revision", "actions"])),
        trainingTool("apply_training_change",
                     "Queue the exact draft for the iPhone. Retry with the same draft_id. Check read_training for the decision and Watch delivery separately. If expired, check change_id before previewing again.",
                     object(["draft_id": uuid], ["draft_id"]), write: true)
    ]

    static let trainingNames = Set(training.compactMap { $0.objectValue?["name"]?.stringValue })

    // Only the schema vocabulary generated above is accepted. Further domain rules live in BulkheadHealth.
    static func check(_ value: JSONValue, against shape: JSONValue, field: String) throws {
        guard let schema = shape.objectValue else { throw ToolIssue(field, "Invalid input schema") }
        if let variants = schema["oneOf"]?.arrayValue {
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
        case "boolean":
            guard value.boolValue != nil else { throw ToolIssue(field, "Expected true or false") }
        case "string":
            guard let s = value.stringValue else { throw ToolIssue(field, "Expected a string") }
            if let values = schema["enum"]?.arrayValue, !values.contains(value) { throw ToolIssue(field, "Unsupported value") }
            if schema["format"] == .string("date"), !BulkheadHealthCodec.isValidDayString(s) {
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
