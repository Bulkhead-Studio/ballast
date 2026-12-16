// SignalsTests — End-to-end checks across the shared Tare engine, Ballast reader and MCP.
// INVARIANT: Config changes must be reversible against the same private snapshot.
// WHY: Simulated samples live exclusively under a unique disposable test directory.

import BulkheadHealth
import BulkheadSignals
import Foundation
import Testing
@testable import BallastMCPCore

private func query(
    _ server: BallastMCPServer, _ name: String, _ args: [String: JSONValue] = [:], fails: Bool = false
) async throws -> Data {
    let request = JSONValue.object([
        "jsonrpc": .string("2.0"), "id": .int(1), "method": .string("tools/call"),
        "params": .object(["name": .string(name), "arguments": .object(args)])
    ])
    let sent = try JSONEncoder().encode(request)
    let reply = await server.handleJSONData(sent)
    let decoded = try JSONDecoder().decode(MCPResponse.self, from: #require(reply))
    if fails, decoded.error == MCPErrorObject(code: -32602, message: "Tool unavailable") { return Data() }
    let result = try #require(decoded.result?.objectValue)
    #expect(result["isError"] == .bool(fails))
    let text = try #require(result["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)
    return Data(text.utf8)
}

@Test func fiveMetricArchiveAgreesAcrossTareBallastAndBallastMCP() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let router = BallastCommandRouter(store: store, timeZone: .gmt)
    try await grantAccess(store)
    let server = BallastMCPServer(router: router)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    let first = try #require(BulkheadHealthCodec.date(fromDayString: "2026-09-01", timeZone: .gmt))
    func date(_ day: Int) -> Date { first.addingTimeInterval(Double(day) * 86400 + 28800) }
    func key(_ day: Int) -> String { BulkheadHealthCodec.dayString(from: date(day), timeZone: .gmt) }
    func samples(_ base: Double) -> [NormalizedBodySample] {
        (0..<72).map { day in
            let extra = [48, 57, 65].contains(day) ? 3.0 : 0
            return NormalizedBodySample(uuid: UUID(), startDate: date(day), value: base + extra,
                                        sourceName: "Fixture", sourceBundleID: "test.scale", externalUUID: String(day))
        }
    }
    var weights = samples(70)
    weights.append(NormalizedBodySample(uuid: UUID(), startDate: date(0).addingTimeInterval(3600),
                                        value: 72, sourceName: "Fixture", sourceBundleID: "test.scale"))
    let fats = samples(21), bmis = samples(23), leans = samples(55), waists = samples(84)
    let reference = BodyArchiveJoin.join(weights: weights, fats: fats, bmis: bmis, leans: leans, waists: waists, calendar: calendar)
    let snapshot = BodyTrendSnapshot.analyze(weights: weights, fats: fats, bmis: bmis, leans: leans, waists: waists, calendar: calendar)
    try store.saveBodyTrends(snapshot)
    for day in 0..<72 {
        try store.saveDailySummary(DailyHealthSummary(
            day: key(day), sleep: SleepSummary(totalHours: 7.5),
            recovery: RecoverySummary(hrvRMSSDMs: day == 65 ? 15 : 60, hrvSampleContext: "native_sleep_rmssd", restingHeartRateBPM: 50),
            bodyComposition: BodyCompositionSummary(weightKg: day == 0 ? 72 : weights[day].value)
        ))
    }
    for day in [47, 56] {
        try store.saveGramSiblingContext(.init(day: key(day), alcoholPoints: 1, mealCount: 2))
    }
    for day in [49, 58, 66] {
        try store.saveJournalEntry(.init(day: key(day), tags: [.init(tag: "sauna")]))
    }
    let decoder = BulkheadHealthCodec.makeDecoder()
    let weightQuery: [String: JSONValue] = ["outcome": .string("weight"), "min_samples": .int(1)]
    for enabled in [false, true] {
        let saved = try router.updateConfig(.init(bodyOutlierDiscovery: enabled))
        #expect(saved.bodyOutlierDiscovery == enabled && !saved.vitalsOutlierDiscovery)
        let expected = BodyMeasurementTrendEngine.analyzeAll(
            reference.records.map(\.measurement), calendar: calendar, outlierSettings: .init(isEnabled: enabled)
        )
        let trends = try await query(server, "read_health", ["view": .string("trends"), "days": .int(72)])
        let response = try decoder.decode(BallastTrendsReport.self, from: trends)
        let actual = try #require(response.bodyTrends)
        let app = try router.trends(days: 72)
        #expect(actual == app.bodyTrends)
        #expect(actual.metrics.count == 5)
        for metric in actual.metrics {
            let metricID = try #require(BodyMetric(rawValue: metric.id))
            let series = try #require(expected[metricID])
            #expect(metric.points.map(\.trendValue) == series.dailyPoints.map(\.rollingAverage))
            #expect(metric.points.map(\.classification) == series.dailyPoints.map { $0.outlier?.confirmation.rawValue })
            #expect(metric.points.map(\.kind) == series.dailyPoints.map { $0.outlier?.kind.rawValue })
        }
        #expect(actual.trendWeightKg == expected[.weight]?.latestEligiblePoint?.rollingAverage)
        let historical = try await query(server, "read_health", [
            "view": .string("body"), "through_day": .string(key(60)), "days": .int(3)
        ])
        let body = try decoder.decode(BodyTrendSnapshot.self, from: historical)
        #expect(body.isRobustMode == enabled && body.lastDay == key(60))
        #expect(body.metrics.count == 5)
        for metric in body.metrics {
            #expect(metric.points.map(\.day) == [key(58), key(59), key(60)])
        }
        let firstDay = try await query(server, "read_health", ["view": .string("cockpit"), "date": .string(key(0))])
        let firstView = try decoder.decode(BallastCockpitSnapshot.self, from: firstDay)
        #expect(firstView.bodyComposition?.weightKg == 72)
        #expect(firstView.bodyTrends?.weight?.latest?.rawValue == 71)
        #expect(try router.weightTagImpacts(minSamplesPerGroup: 1).isEmpty)
    }
    try store.saveJournalEntry(.init(day: key(64), tags: [.init(tag: "alcohol")]))
    let alcohol = try #require(try router.weightTagImpacts(minSamplesPerGroup: 1).first)
    #expect(alcohol.tag == "alcohol")
    #expect(alcohol.withTagPairs == 3 && alcohol.comparisonPairs == 3)
    #expect(alcohol.residualDeltaKg > 2)
    #expect(alcohol.transientRateWithTag == 1 && alcohol.transientRateWithoutTag == 0)
    try router.toggleJournalTag("sauna", now: date(66))
    #expect(try router.weightTagImpacts().isEmpty)
    try store.saveGramSiblingContext(.init(day: key(66), mealCount: 1))
    #expect(try router.weightTagImpacts().first?.comparisonPairs == 3)
    let settings = try router.updateConfig(.init(vitalsOutlierDiscovery: true))
    #expect(settings.bodyOutlierDiscovery && settings.vitalsOutlierDiscovery)
    let explanation = try await query(server, "read_health", ["view": .string("recovery"), "date": .string(key(66))])
    let evidence = try decoder.decode(JSONValue.self, from: explanation).objectValue
    #expect(evidence?["vitalsBaselines"]?.arrayValue?.first?.objectValue?["withheldCount"] == .int(1))
    #expect(evidence?["headline"] == nil)
    #expect(evidence?["drivers"]?.arrayValue?.isEmpty == false)
    let daily = try await query(server, "read_health", [
        "date": .string(key(66)), "metrics": .array([.string("hrv")]), "include_baselines": .bool(true)
    ])
    let baseline = try decoder.decode(JSONValue.self, from: daily).objectValue?["vitalsBaselines"]?.arrayValue
    #expect(baseline == evidence?["vitalsBaselines"]?.arrayValue?.filter {
        $0.objectValue?["metric"]?.stringValue?.hasPrefix("hrv_") == true
    })
    let before = try router.cockpitSnapshot(day: key(64))
    #expect(before.timeline.contains { $0.kind == .journal })
    _ = try router.updateConfig(.init(journalScope: false))
    let off = try await query(server, "read_health", ["view": .string("cockpit"), "date": .string(key(64))])
    let hidden = try decoder.decode(BallastCockpitSnapshot.self, from: off)
    #expect(!hidden.timeline.contains { $0.kind == .journal })
    #expect(!String(decoding: off, as: UTF8.self).contains("healthspan"))
    #expect(hidden.recovery == before.recovery)
    let scopedTrends = try await query(server, "read_health", ["view": .string("trends")])
    #expect(!String(decoding: scopedTrends, as: UTF8.self).contains("healthspan"))
    for arguments in [[:], weightQuery] {
        _ = try await query(server, "get_journal_impacts", arguments, fails: true)
    }
    _ = try await query(server, "log_journal_entry", ["tags": .array([.string("sauna")])], fails: true)
    _ = try await query(server, "set_ballast_config", ["journal_scope": .bool(true)], fails: true)
    _ = try await query(server, "set_ballast_config", ["healthspan_scope": .bool(true)], fails: true)
    _ = try await query(server, "set_ballast_config", ["body_outlier_discovery": .int(1)], fails: true)
    _ = try router.updateConfig(.init(ballastMCPScope: false))
    for name in ["read_health", "get_sync_status", "get_journal_impacts", "set_ballast_config"] {
        _ = try await query(server, name, fails: true)
    }
}
