// DiscoveryScopeTests — Local permission changes and usable next-day observation pairs.
// INVARIANT: Old configs opt into neither filter. A tag alone cannot force a calculation.
// WHY: The same checks cover Shortcuts, the app, local AI and the agent bridge.

import Foundation
import Testing
@testable import BulkheadHealth

@Test func oldDiscoveryPreferencesDefaultToOffAndCanChangeIndependently() throws {
    let config = try BulkheadHealthCodec.makeDecoder().decode(BallastConfig.self, from: Data("{}".utf8))
    #expect(!config.bodyOutlierDiscovery && !config.vitalsOutlierDiscovery)
    let body = config.applying(.init(bodyOutlierDiscovery: true))
    #expect(body.bodyOutlierDiscovery && !body.vitalsOutlierDiscovery)
    let both = body.applying(.init(vitalsOutlierDiscovery: true))
    let vitals = both.applying(.init(bodyOutlierDiscovery: false))
    #expect(!vitals.bodyOutlierDiscovery && vitals.vitalsOutlierDiscovery)
}

@Test func disabledJournalBlocksAllManualAndGramPaths() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let router = BallastCommandRouter(store: store)
    let day = "2026-10-01"
    _ = try router.logJournalEntry(day: day, tags: [.init(tag: "illness")])
    try store.saveGramSiblingContext(.init(day: day, alcoholPoints: 1))
    #expect(try router.journalEntries().first?.tags.count == 2)
    _ = try router.updateConfig(.init(journalScope: false))
    #expect(try router.journalEntries(exactDay: day).isEmpty)
    #expect(try router.journalImpacts().isEmpty)
    #expect(try router.weightTagImpacts().isEmpty)
    #expect(try router.syncStatus().journalDaysOnDisk == 0)
    #expect(throws: BallastCommandError.journalDisabled) { try router.toggleJournalTag("travel") }
    #expect(throws: BallastCommandError.journalDisabled) {
        _ = try router.logJournalEntry(day: day, tags: [.init(tag: "alcohol")])
    }
    _ = try router.updateConfig(.init(journalScope: true))
    #expect(try router.journalEntries().first?.tags.count == 2)
}

@Test func journalFloorAppliesToEachUsableMetricAndHRVSource() {
    func day(_ index: Int) -> String { String(format: "2026-11-%02d", index) }
    let entries = (1...3).map { JournalEntry(day: day($0), tags: [.init(tag: "travel")]) }
    let readings = (1...9).map { index in
        DailyHealthSummary(
            day: day(index), sleep: SleepSummary(totalHours: 7),
            recovery: RecoverySummary(hrvRMSSDMs: 60, hrvSampleContext: index == 2 ? "sleep_rmssd" : "native_sleep_rmssd")
        )
    }
    let incomplete = JournalImpactCalculator.computeImpacts(
        entries: Array(entries.prefix(2)), dailySummaries: readings, workouts: [], minSamplesPerGroup: 1
    )
    #expect(incomplete.isEmpty)
    let impacts = JournalImpactCalculator.computeImpacts(
        entries: entries, dailySummaries: readings, workouts: [], minSamplesPerGroup: 1
    )
    #expect(impacts.count == 1)
    #expect(impacts.first?.nextDayHRVPercentDelta == nil)
    #expect(impacts.first?.nextDaySleepHoursDelta == 0)
}
