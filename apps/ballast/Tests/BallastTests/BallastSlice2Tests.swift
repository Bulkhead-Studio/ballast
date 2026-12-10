import Foundation
import HealthKit
import Testing
import BulkheadHealth
@testable import Ballast

@Test func deepLinkRouterMapsEveryBallastURLCleanly() throws {
    #expect(BallastTab.fromDeepLink(try #require(URL(string: "ballast://cockpit"))) == (.cockpit, false))
    #expect(BallastTab.fromDeepLink(try #require(URL(string: "ballast://trends"))) == (.trends, false))
    #expect(BallastTab.fromDeepLink(try #require(URL(string: "ballast://journal"))) == (.journal, false))
    #expect(BallastTab.fromDeepLink(try #require(URL(string: "ballast://watch"))) == (.watch, false))
    #expect(BallastTab.fromDeepLink(try #require(URL(string: "ballast://settings"))) == (.settings, false))
    #expect(BallastTab.fromDeepLink(try #require(URL(string: "ballast://sync"))) == (.cockpit, true))
    #expect(BallastTab.fromDeepLink(try #require(URL(string: "https://example.com"))) == (nil, false))
}

@Test func ballastAIServiceDeterministicFallbacksWorkWithAIModeOff() async throws {
    let tags = BallastAIService.deterministicKeywordTags(from: "Had 2 espressos at 4pm and 20m sauna + magnesium")
    let tagNames = Set(tags.map(\.tag))
    #expect(tagNames == ["caffeine", "sauna", "magnesium"])

    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ballast-ai-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let store = CoordinatedContainerFileStore(rootURL: tempDir)
    try store.saveDailySummary(DailyHealthSummary(
        day: "2026-12-10",
        sleep: SleepSummary(totalHours: 7.8, deepHours: 1.6, remHours: 1.9, coreHours: 4.3, awakeHours: 0.2),
        recovery: RecoverySummary(hrvSDNNMs: 68, hrvRMSSDMs: 64, hrvSampleContext: "sleep_rmssd", restingHeartRateBPM: 50)
    ))
    let router = BallastCommandRouter(store: store)
    let cockpit = try router.cockpitSnapshot(day: "2026-12-10")

    let service = BallastAIService()
    let brief = await service.generateMorningBrief(cockpit: cockpit, mode: .off)
    #expect(brief.backend == .deterministic)
    #expect(!brief.headline.isEmpty)
    #expect(brief.focusAction.contains("Target Strain"))

    let answer = await service.askBoundedQuestion("Why is my recovery what it is?", router: router, mode: .off)
    #expect(answer.backend == .deterministic)
    #expect(answer.answer.contains("Recovery"))
}

@Test func ballastAppIntentsExecuteOfflineAgainstCommandRouter() throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ballast-intents-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let store = CoordinatedContainerFileStore(rootURL: tempDir)
    try store.saveDailySummary(DailyHealthSummary(
        day: "2026-12-10",
        sleep: SleepSummary(totalHours: 7.6, deepHours: 1.5, remHours: 1.8, coreHours: 4.3),
        recovery: RecoverySummary(hrvSDNNMs: 65, hrvRMSSDMs: 61, hrvSampleContext: "sleep_rmssd", restingHeartRateBPM: 51)
    ))
    let router = BallastCommandRouter(store: store)

    let readiness = GetBallastReadinessIntent.execute(router: router, day: "2026-12-10")
    #expect(readiness.contains("Recovery"))
    #expect(readiness.contains("Strain"))
    #expect(readiness.contains("Energy Bank"))

    let explained = ExplainBallastRecoveryIntent.execute(router: router, day: "2026-12-10")
    #expect(explained.contains("Recovery"))

    let journalMsg = LogBallastJournalIntent.execute(tagsText: "morning coffee and cold plunge", day: "2026-12-10", router: router)
    #expect(journalMsg.contains("caffeine"))
    #expect(journalMsg.contains("cold_plunge"))

    let scopeMsg = ToggleBallastScopeIntent.execute(scope: .rawMacroMCPWrite, enabled: true, router: router)
    #expect(scopeMsg.contains("Enabled"))
    #expect(try router.getConfig().scopes.rawMacroMCPWrite == true)

    let goalMsg = SetBallastSleepGoalIntent.execute(hours: 8.25, router: router)
    #expect(goalMsg.contains("8.2") || goalMsg.contains("8.3"))
    #expect(try router.getConfig().sleepGoalHours == 8.25)
}

@Test func healthKitReadTypesNeverContainPerObjectTypesAndPassStoreValidation() async throws {
    let readTypes = BallastHealthKitPermissions.readTypes()
    let perObjectTypes = readTypes.filter { $0.requiresPerObjectAuthorization() }
    #expect(perObjectTypes.isEmpty, "Per-object types crash bulk requestAuthorization: \(perObjectTypes.map(\.identifier))")

    guard HKHealthStore.isHealthDataAvailable() else { return }
    let store = HKHealthStore()
    let status = try await store.statusForAuthorizationRequest(toShare: [], read: readTypes)
    #expect(status == .shouldRequest || status == .unnecessary || status == .unknown)
}
