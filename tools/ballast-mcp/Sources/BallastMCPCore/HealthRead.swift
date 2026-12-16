// HealthRead — Serve scoped evidence through one typed Health query.
// INVARIANT: A view and every requested metric must be permitted before reading any samples.
// WHY: Omitting a selector must never opt a client into medication or other sensitive views.
import BulkheadHealth
import Foundation

extension BallastMCPServer {
    func readHealth(_ args: ToolFields, grant: AgentGrant) throws -> JSONValue {
        let caps = grant.capabilities
        guard hasHealth, let view = HealthView(rawValue: args["view"]?.stringValue ?? "daily"),
              view.allowed(caps) else { throw ToolIssue("view", "This view is unavailable.") }
        // Discovery describes the union. Check just this view to reject unrelated options.
        let fields = view.fields(caps)
        try ToolSchemas.check(.object(args.filter { $0.key != "view" }), against: ToolSchemas.object(fields), field: "arguments")
        let day = args["date"]?.stringValue
        let days = args["days"]?.intValue
        switch view {
        case .daily:
            return try dailyHealth(args, grant: grant)
        case .cockpit:
            return try healthJSON(grant.cockpit(router.cockpitSnapshot(day: day, includeGram: false)))
        case .recovery:
            var evidence = try healthJSON(router.explainRecovery(day: day)).objectValue ?? [:]
            evidence.removeValue(forKey: "headline")
            return .object(evidence)
        case .trends:
            return try healthJSON(grant.trends(router.trends(days: days ?? 30)))
        case .body:
            let enabled = try router.getConfig().bodyOutlierDiscovery
            guard let snapshot = try router.store.loadBodyTrends() else { return .object(["items": .null]) }
            return try healthJSON(snapshot.selecting(enabled: enabled, days: days ?? 30, through: args["through_day"]?.stringValue))
        case .medications:
            return try healthJSON(router.medications(includeArchived: args["include_archived"]?.boolValue ?? false,
                                                     doseDays: args["dose_days"]?.intValue ?? 30))
        }
    }

    private func dailyHealth(_ args: ToolFields, grant: AgentGrant) throws -> JSONValue {
        let date = args["date"]?.stringValue
        if date != nil && (args["days"] != nil || args["offset"] != nil) {
            throw ToolIssue("date", "Choose one date or a page of days.")
        }
        let offset = args["offset"]?.intValue ?? 0
        let days = args["days"]?.intValue ?? 7
        let requested = args["metrics"]?.arrayValue
        let metrics = Set(requested?.compactMap { $0.stringValue.flatMap(DailyMetric.init(rawValue:)) }
                          ?? DailyMetric.allCases.filter { grant.allows($0.capability) })
        if let requested, metrics.count != requested.count { throw ToolIssue("metrics", "Select each metric once.") }
        let baselines = args["include_baselines"]?.boolValue == true
        if baselines && metrics.isDisjoint(with: [.hrv, .restingHR, .recovery, .sleep]) {
            throw ToolIssue("include_baselines", "Include a vital or sleep metric.")
        }
        let rows = try router.dailySummaries(days: days + offset, exactDay: date).dropFirst(offset)
        var result: ToolFields = ["items": try healthJSON(rows.map { grant.summary($0).selecting(metrics) })]
        if baselines {
            if let day = rows.first?.day {
                result["referenceDay"] = .string(day)
                let history = try router.vitalsBaselines(before: day)
                result["vitalsBaselines"] = try healthJSON(history.filter { $0.matches(metrics) })
            } else {
                result["vitalsBaselines"] = .array([])
            }
        }
        return .object(result)
    }

    private func healthJSON(_ value: some Encodable) throws -> JSONValue {
        let encoder = BulkheadHealthCodec.makeEncoder()
        encoder.outputFormatting = []
        return try JSONDecoder().decode(JSONValue.self, from: encoder.encode(value))
    }
}

private extension DailyHealthSummary {
    func selecting(_ metrics: Set<DailyMetric>) -> Self {
        let hrv = metrics.contains(.hrv), resting = metrics.contains(.restingHR)
        var selected = recovery
        if !metrics.contains(.recovery) {
            let subset = RecoverySummary(
                hrvSDNNMs: hrv ? recovery?.hrvSDNNMs : nil,
                hrvRMSSDMs: hrv ? recovery?.hrvRMSSDMs : nil,
                hrvSampleContext: hrv ? recovery?.hrvSampleContext : nil,
                restingHeartRateBPM: resting ? recovery?.restingHeartRateBPM : nil)
            selected = subset.isEmpty ? nil : subset
        }
        return Self(schemaVersion: schemaVersion, day: day, updatedAt: updatedAt,
                    sleep: metrics.contains(.sleep) ? sleep : nil, recovery: selected,
                    activity: metrics.contains(.activity) ? activity : nil,
                    bodyComposition: metrics.contains(.body) ? bodyComposition : nil,
                    nutrition: metrics.contains(.nutrition) ? nutrition : nil)
    }
}

private extension VitalsBaseline {
    func matches(_ metrics: Set<DailyMetric>) -> Bool {
        if metric == "sleep_hours" { return metrics.contains(.sleep) }
        return metrics.contains(.recovery)
            || (metrics.contains(.hrv) && metric.hasPrefix("hrv_"))
            || (metrics.contains(.restingHR) && metric == "resting_heart_rate")
    }
}
