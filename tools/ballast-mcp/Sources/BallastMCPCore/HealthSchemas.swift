// HealthSchemas — Describe only the Health views and metrics granted to this client.
// INVARIANT: The same view and field definitions gate discovery and execution.
// WHY: A nutrition reader may see daily totals without access to medications or recovery.
import BulkheadHealth

enum DailyMetric: String, CaseIterable {
    case hrv, restingHR = "resting_hr", sleep, activity, recovery, body, nutrition

    var capability: AgentCapability {
        switch self {
        case .body: .bodyRead
        case .nutrition: .nutritionRead
        default: .recoveryRead
        }
    }
}

enum HealthView: String, CaseIterable {
    case daily, cockpit, recovery, trends, body, medications

    func allowed(_ caps: Set<AgentCapability>) -> Bool {
        switch self {
        case .daily: DailyMetric.allCases.contains { caps.contains($0.capability) }
        case .cockpit, .recovery, .trends: caps.contains(.recoveryRead)
        case .body: caps.contains(.bodyRead)
        case .medications: caps.contains(.medicationsRead)
        }
    }

    var help: String {
        switch self {
        case .daily: "daily (default) returns newest first. Use date or days/offset. Select metrics to limit fields."
        case .cockpit: "cockpit returns readiness and timeline for date or latest."
        case .recovery: "recovery returns drivers for date or latest."
        case .trends: "trends accepts days."
        case .body: "body accepts days and through_day."
        case .medications: "Explicit medications view accepts include_archived and dose_days."
        }
    }

    func fields(_ caps: Set<AgentCapability>) -> ToolFields {
        let days = ToolSchemas.integer(1, 365)
        switch self {
        case .daily:
            let metrics = DailyMetric.allCases.filter { caps.contains($0.capability) }
            var fields: ToolFields = [
                "date": ToolSchemas.day, "days": days, "offset": ToolSchemas.integer(0, 1_000_000),
                "metrics": ToolSchemas.array(ToolSchemas.options(metrics), min: 1, max: metrics.count)
            ]
            if caps.contains(.recoveryRead) {
                fields["include_baselines"] = .object([
                    "type": .string("boolean"),
                    "description": .string("Daily sleep and vital medians from nights before the newest returned day.")
                ])
            }
            return fields
        case .cockpit, .recovery: return ["date": ToolSchemas.day]
        case .trends: return ["days": days]
        case .body: return ["days": days, "through_day": ToolSchemas.day]
        case .medications: return ["include_archived": ToolSchemas.bool, "dose_days": days]
        }
    }
}

extension ToolSchemas {
    fileprivate static func options<T: RawRepresentable>(_ values: [T]) -> JSONValue where T.RawValue == String {
        .object(["type": .string("string"), "enum": .array(values.map { .string($0.rawValue) })])
    }

    static let healthDefinitions = healthDefinitions(capabilities: AgentCapability.bridge)

    static func healthDefinitions(for grant: AgentGrant) -> [JSONValue] {
        healthDefinitions(capabilities: grant.capabilities)
    }

    private static func healthDefinitions(capabilities caps: Set<AgentCapability>) -> [JSONValue] {
        func entry(_ name: String, _ description: String, _ fields: ToolFields, _ required: [String] = [],
                   write: Bool = false) -> JSONValue {
            .object([
                "name": .string(name), "description": .string(description),
                "inputSchema": object(fields, required),
                "annotations": .object(["readOnlyHint": .bool(!write), "destructiveHint": .bool(false),
                                        "openWorldHint": .bool(false)])
            ])
        }
        var definitions: [JSONValue] = []
        let views = HealthView.allCases.filter { $0.allowed(caps) }
        if !views.isEmpty {
            var fields: ToolFields = ["view": options(views)]
            for view in views { fields.merge(view.fields(caps)) { existing, _ in existing } }
            let help = views.map(\.help).joined(separator: " ")
            definitions.append(entry("read_health", "Read Apple Health. " + help, fields,
                                     views.contains(.daily) ? [] : ["view"]))
        }
        return definitions + [
            entry("get_workouts", "Read Apple Health workouts. Use execution_id to match a workout.finished event.",
                  ["days": integer(1, 365), "offset": integer(0, 1_000_000), "execution_id": uuid,
                   "activity_type": string, "limit": integer(1, 250), "include_segments": bool]),
            entry("request_ballast_sync", "Request an iPhone refresh at its next wake. Reuse change_id on retry. Check get_sync_status for completion.",
                  ["change_id": uuid], ["change_id"], write: true),
            entry("get_sync_status", "Check snapshot availability, last successful Health read and permitted counts. Set include_config to read preferences.",
                  ["include_config": bool])
        ]
    }
}
