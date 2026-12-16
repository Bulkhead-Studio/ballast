// HealthReadTests — Check scoped schemas and data for every supported Health read.
// INVARIANT: Selecting fewer metrics also narrows the accompanying references.
// WHY: A broad grant never justifies returning an unrelated measurement by default.
import BulkheadHealth
import Foundation
import Testing
@testable import BallastMCPCore

private extension AgentSession {
    func health(_ fields: ToolFields) async throws -> ToolFields {
        let response = try await send("read_health", fields)
        let result = try #require(response.result?.objectValue)
        try #require(result["isError"] == .bool(false))
        let data = try #require(result["structuredContent"]?.objectValue)
        let text = try #require(result["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)
        #expect(try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) == .object(data))
        return data
    }

    func healthSchema() async throws -> ToolFields {
        let tools = try #require(try await send().result?.objectValue?["tools"]?.arrayValue)
        let health = tools.first { $0.objectValue?["name"] == .string("read_health") }
        return try #require(health?.objectValue?["inputSchema"]?.objectValue)
    }
}

@Suite struct HealthReadTests {
    @Test func selectedMetricsAndPrecedingBaselinesStayScoped() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = CoordinatedContainerFileStore(rootURL: dir)
        try await grantAccess(store)
        let local = AgentSession(store, "local", http: false)
        for day in 1...5 {
            try store.saveDailySummary(.init(day: "2026-01-0\(day)",
                sleep: .init(totalHours: 5 + Double(day)),
                recovery: .init(hrvSDNNMs: Double(day), hrvRMSSDMs: 10 * Double(day),
                                hrvSampleContext: day == 1 ? "native_sleep_rmssd" : "heartbeat_rmssd",
                                restingHeartRateBPM: 40 + Double(day), vo2Max: 55, respiratoryRateBPM: 19),
                activity: .init(steps: 12), bodyComposition: .init(weightKg: 78), nutrition: .init(energyKcal: 2201)))
        }
        let result = try await local.health([
            "days": .int(2), "offset": .int(1),
            "metrics": .array([.string("hrv"), .string("resting_hr"), .string("sleep")]), "include_baselines": .bool(true)
        ])
        let items = try #require(result["items"]?.arrayValue)
        #expect(items.compactMap { $0.objectValue?["day"]?.stringValue } == ["2026-01-04", "2026-01-03"])
        for item in items {
            let row = try #require(item.objectValue)
            #expect(row["sleep"] != nil && row["bodyComposition"] == nil && row["activity"] == nil && row["nutrition"] == nil)
            let recovery = try #require(row["recovery"]?.objectValue)
            #expect(Set(recovery.keys) == ["hrvRMSSDMs", "hrvSDNNMs", "hrvSampleContext", "restingHeartRateBPM"])
        }
        #expect(result["referenceDay"] == .string("2026-01-04"))
        let history = try #require(result["vitalsBaselines"]?.arrayValue)
        var medians: [String: Double] = [:]
        for baseline in history {
            let name = try #require(baseline.objectValue?["metric"]?.stringValue)
            medians[name] = baseline.objectValue?["median"]?.doubleValue
        }
        #expect(medians == ["hrv_native_rmssd": 10, "hrv_rmssd": 25, "hrv_sdnn": 2, "sleep_hours": 7, "resting_heart_rate": 42])
        let oldest = try await local.health(["date": .string("2026-01-01"), "include_baselines": .bool(true)])
        #expect(oldest["vitalsBaselines"] == .array([]))
        let empty = try await local.health(["date": .string("2026-01-06"), "include_baselines": .bool(true)])
        #expect(empty["items"] == .array([]) && empty["vitalsBaselines"] == .array([]))
    }

    @Test func discoveryAndExecutionNarrowOnGrantChange() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = CoordinatedContainerFileStore(rootURL: dir)
        let phone = try await grantAccess(store)
        let client = AgentSession(store, "local")
        let full = try await client.healthSchema()
        #expect(full["properties"]?.objectValue?["view"]?.objectValue?["enum"]?.arrayValue?.count == 6)
        try await phone.setAgentGrant(agentID: "local", grant: .init(agentID: "local", capabilities: [.privateAccess, .nutritionRead]))
        let schema = try await client.healthSchema()
        let fields = try #require(schema["properties"]?.objectValue)
        #expect(fields["view"]?.objectValue?["enum"] == .array([.string("daily")]))
        #expect(fields["metrics"]?.objectValue?["items"]?.objectValue?["enum"] == .array([.string("nutrition")]))
        #expect(fields["include_baselines"] == nil && fields["dose_days"] == nil && fields["through_day"] == nil)
        for args: ToolFields in [
            ["view": .string("recovery")], ["view": .string("medications")], ["include_baselines": .bool(true)],
            ["metrics": .array([.string("body")])], ["metrics": .array([.string("nutrition"), .string("hrv")])]
        ] {
            _ = try await client.call("read_health", args, fails: true)
        }
    }

    @Test func medicationAccessAlwaysRequiresAnExplicitView() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = CoordinatedContainerFileStore(rootURL: dir)
        try await grantAccess(store, capabilities: [.privateAccess, .medicationsRead])
        try store.saveMedicationsSnapshot(.init(updatedAt: .now, medications: [
            .init(displayName: "Current"), .init(displayName: "Past", isArchived: true)
        ], recentDoses: [
            .init(medicationName: "Current", loggedAt: Date().addingTimeInterval(-86400 * 7),
                  scheduleType: "fixture", status: "taken", unit: "unit")
        ]))
        let client = AgentSession(store, "local")
        let schema = try await client.healthSchema()
        #expect(schema["required"] == .array([.string("view")]))
        #expect(schema["properties"]?.objectValue?["view"]?.objectValue?["enum"] == .array([.string("medications")]))
        _ = try await client.call("read_health", fails: true)
        let current = try await client.health(["view": .string("medications"), "dose_days": .int(1)])
        #expect(current["medications"]?.arrayValue?.count == 1 && current["recentDoses"] == .array([]))
        let all = try await client.health(["view": .string("medications"), "include_archived": .bool(true)])
        #expect(all["medications"]?.arrayValue?.count == 2 && all["recentDoses"]?.arrayValue?.count == 1)
    }

    @Test func wrongViewOptionsAndUnboundedInputsAreRejected() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = CoordinatedContainerFileStore(rootURL: dir)
        try await grantAccess(store)
        let client = AgentSession(store, "local")
        for fields: ToolFields in [
            ["include_archived": .bool(true)], ["view": .string("medications"), "days": .int(30)],
            ["view": .string("trends"), "date": .string("2026-01-01")], ["view": .string("unknown")],
            ["metrics": .array([])], ["metrics": .array([.string("hrv"), .string("hrv")])],
            ["metrics": .array([.string("body")]), "include_baselines": .bool(true)],
            ["date": .string("2026-01-01"), "offset": .int(0)], ["days": .int(366)],
            ["query": .string("everything")]
        ] {
            _ = try await client.call("read_health", fields, fails: true)
        }
    }
}
