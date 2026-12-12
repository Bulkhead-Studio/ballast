// BodyTrendTests — Cross-client parity, latest measurements and private cache lifetime.
// INVARIANT: The webhook test captures bytes dispatched by a real sync to a local test double.
// WHY: A day with multiple readings must show different values for measured and trend weight.

import Foundation
import Testing
import BulkheadCore
import BulkheadSignals
@testable import BulkheadHealth
#if canImport(HealthKit)
import HealthKit
#endif

private func reading(_ date: Date, _ value: Double, link: String? = nil) -> NormalizedBodySample {
    NormalizedBodySample(uuid: UUID(), startDate: date, value: value, sourceName: "Scale",
                         sourceBundleID: "test.scale", externalUUID: link)
}

@Test func fullArchiveMatchesTareInBothModesEvenAfterPersistence() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
    calendar.firstWeekday = 2
    let start = try #require(calendar.date(from: DateComponents(year: 2026, month: 1, day: 5, hour: 8)))
    var weights = [NormalizedBodySample](), fats = [NormalizedBodySample](), bmis = [NormalizedBodySample]()
    var leans = [NormalizedBodySample](), waists = [NormalizedBodySample]()
    for index in 0..<100 {
        let day = try #require(calendar.date(byAdding: .day, value: index, to: start))
        let offset = index == 95 ? 3.0 : 0
        let link = String(index)
        weights.append(reading(day, 70 + offset, link: link))
        fats.append(reading(day.addingTimeInterval(300), 20 + offset, link: link))
        bmis.append(reading(day.addingTimeInterval(-64), 24 + offset))
        leans.append(reading(day, 54 + offset))
        waists.append(reading(day.addingTimeInterval(3600), 85 + offset))
    }
    weights.append(reading(start.addingTimeInterval(3600), 68))
    let reference = BodyArchiveJoin.join(weights: weights, fats: fats, bmis: bmis,
                                         leans: leans, waists: waists, calendar: calendar)
    let snapshot = BodyTrendSnapshot.analyze(weights: weights, fats: fats, bmis: bmis, leans: leans,
                                             waists: waists, calendar: calendar, generatedAt: start)
    let bytes = try BulkheadHealthCodec.makeEncoder().encode(snapshot)
    #expect(!String(decoding: bytes, as: UTF8.self).contains("test.scale"))
    let stored = try BulkheadHealthCodec.makeDecoder().decode(BodyTrendSnapshot.self, from: bytes)
    #expect(stored.timeZoneIdentifier == calendar.timeZone.identifier)
    #expect(stored.calendar.firstWeekday == 2)
    for enabled in [false, true] {
        let expected = BodyMeasurementTrendEngine.analyzeAll(
            reference.records.map(\.measurement), calendar: calendar, outlierSettings: .init(isEnabled: enabled)
        )
        let result = stored.selecting(enabled: enabled)
        #expect(result.metrics.count == 5)
        #expect(result.weight?.dayCount == 100)
        #expect(result.weight?.sampleCount == 101)
        for metric in result.metrics {
            let id = try #require(BodyMetric(rawValue: metric.id))
            let tare = try #require(expected[id])
            #expect(metric.points.map(\.rawValue) == tare.dailyPoints.map(\.rawValue))
            #expect(metric.points.map(\.trendValue) == tare.dailyPoints.map(\.rollingAverage))
            #expect(metric.points.map(\.classification) == tare.dailyPoints.map { $0.outlier?.confirmation.rawValue })
            #expect(metric.points.map(\.kind) == tare.dailyPoints.map { $0.outlier?.kind.rawValue })
        }
        let compact = stored.selecting(enabled: enabled, days: 1)
        #expect(compact.weight?.points.count == 1)
        #expect(compact.trendWeightKg == expected[.weight]?.latestEligiblePoint?.rollingAverage)
    }
    let robust = stored.selecting(enabled: true)
    let spike = try #require(robust.weight?.points[95])
    #expect(spike.classification == "confirmedTransient")
    let asOf = robust.selecting(enabled: true, through: spike.day)
    #expect(asOf.lastDay == spike.day)
    #expect(asOf.weight?.latest?.classification == "pending")
    #expect(robust.weight?.typicalMean30 == 70)
    #expect(robust.weight?.rawMean30 == 70.1)
    #expect(robust.selecting(enabled: false).metrics == snapshot.metrics)
}

#if canImport(HealthKit)
@Test func observedBodyStreamsKeepIndependentDailyValuesAndJoinedMeans() throws {
    let observed = Set(BallastHealthKitPermissions.observedSampleTypes().map { $0.type.identifier })
    for metric: HealthMetricKind in [.weight, .bodyFatPercentage, .bmi, .leanBodyMass, .waistCircumference] {
        #expect(observed.contains(metric.quantityTypeIdentifier.rawValue))
    }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    let start = try #require(BulkheadHealthCodec.date(fromDayString: "2026-03-07", timeZone: .gmt))
    let later = start.addingTimeInterval(3600)
    let read = BodyArchiveRead(
        weights: [reading(later, 72), reading(start, 68)], fats: [reading(start, 19), reading(later.addingTimeInterval(1800), 22)],
        bmis: [], leans: [], waists: [reading(start.addingTimeInterval(86400), 84)], calendar: calendar,
        dailyStart: start, generatedAt: later, enabled: false
    )
    #expect(read.measured(on: start)?.weightKg == 72)
    #expect(read.measured(on: start)?.bodyFatPercent == 22)
    #expect(read.measured(on: start.addingTimeInterval(86400))?.waistCircumferenceCm == 84)
    #expect(read.trends.weight?.latest?.rawValue == 70)
    #expect(read.trends.metrics.first { $0.id == "bodyFat" }?.latest?.rawValue == 19)
    #expect(read.trends.trendWeightKg == nil)
}

private struct BodyHistorySource: HealthKitDataSource {
    let samples: [NormalizedBodySample]
    var locked = false

    func isHealthDataAvailable() -> Bool { true }
    func requestReadAuthorization() async throws {}
    func enableBackgroundObservers(onChange: @escaping @Sendable () async -> Void) async throws -> Bool { true }
    func fetchWorkoutDeltas(anchorData: Data?) async throws -> WorkoutDeltaBatch {
        WorkoutDeltaBatch(workouts: [], nextAnchorData: nil)
    }
    func fetchDailyHistory(days: Int, referenceDate: Date, bodyOutlierDiscovery: Bool) async throws -> DailyHealthBatch {
        if locked { throw HealthSyncError.databaseInaccessible }
        let trends = BodyTrendSnapshot.analyze(weights: samples, generatedAt: referenceDate, enabled: bodyOutlierDiscovery)
        let measured = samples.last.map { BodyCompositionSummary(weightKg: $0.value) }
        let day = DailyHealthSummary(day: BulkheadHealthCodec.dayString(from: referenceDate), updatedAt: referenceDate,
                                     bodyComposition: measured)
        return DailyHealthBatch(summaries: [day], bodyTrends: trends)
    }
}

private actor WebhookCapture: WebhookTransport {
    private(set) var payload: Data?
    func send(_ request: URLRequest, body: Data, preferBackground: Bool) async throws -> Int {
        payload = body
        return 200
    }
}

@Test func derivedSnapshotStaysPrivateAndEmptyOrLockedReadsNeverReportOldWeight() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    try store.saveConfig(BallastConfig(bodyOutlierDiscovery: true, vitalsOutlierDiscovery: true))
    try store.saveJournalEntry(JournalEntry(day: BulkheadHealthCodec.dayString(from: now), tags: [JournalTagEntry(tag: "travel")]))
    let transport = WebhookCapture()
    let dispatcher = WebhookDispatcher(
        configuration: WebhookConfiguration(endpointURL: URL(string: "https://example.test/health"), isEnabled: true, authMode: .none),
        keychain: InMemoryKeychainStore(), transport: transport, queueFileURL: dir.appendingPathComponent("queue.json")
    )
    let source = BodyHistorySource(samples: [reading(now.addingTimeInterval(-86400), 70), reading(now, 72)])
    let engine = HealthDeltaSyncEngine(dataSource: source, containerStore: store, anchorStore: InMemoryAnchorStore(),
                                       webhookDispatcher: dispatcher)
    let result = await engine.syncNow(dailyLookbackDays: 1, now: now)
    #expect(result.status.lastError == nil)
    let snapshot = try #require(try store.loadBodyTrends())
    #expect(snapshot.isRobustMode && snapshot.weight?.dayCount == 2)
    let captured = await transport.payload
    let body = try #require(captured)
    let event = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
    let daily = try #require(event["dailySummary"] as? [String: Any])
    #expect(Set(event.keys) == ["schemaVersion", "deliveryID", "event", "vessel", "timestamp", "dailySummary"])
    #expect(Set(daily.keys) == ["schemaVersion", "day", "updatedAt", "bodyComposition"])
    let composition = try #require(daily["bodyComposition"] as? [String: Double])
    #expect(composition == ["weightKg": 72])

    let locked = HealthDeltaSyncEngine(dataSource: BodyHistorySource(samples: [], locked: true),
                                       containerStore: store, anchorStore: InMemoryAnchorStore())
    let deferred = await locked.syncNow(now: now.addingTimeInterval(30))
    #expect(deferred.deferredUntilUnlock)
    #expect(try store.loadBodyTrends() == nil)
    let empty = HealthDeltaSyncEngine(dataSource: BodyHistorySource(samples: []),
                                     containerStore: store, anchorStore: InMemoryAnchorStore())
    _ = await empty.syncNow(now: now.addingTimeInterval(60))
    let replacement = try #require(try store.loadBodyTrends())
    #expect(replacement.lastDay == nil && replacement.trendWeightKg == nil)
    #expect(replacement.generatedAt == now.addingTimeInterval(60))
}
#endif

@Test func sparseWeightWindowIsMeasuredInCivilDays() throws {
    let start = try #require(BulkheadHealthCodec.date(fromDayString: "2026-02-01", timeZone: .gmt))
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    let weights = (0..<6).map { reading(start.addingTimeInterval(Double($0) * 7 * 86400), 70) }
    let snapshot = BodyTrendSnapshot.analyze(weights: weights, waists: [reading(start, 85)], calendar: calendar)
    let week = snapshot.selecting(enabled: false, days: 7)
    #expect(week.weight?.points.map(\.day) == ["2026-03-08"])
    #expect(week.metrics.first { $0.id == "waist" }?.points.isEmpty == true)
    #expect(week.weight?.dayCount == 6)
    #expect(snapshot.selecting(enabled: false, days: 7, through: "2026-03-15").trendWeightKg == nil)
    #expect(snapshot.selecting(enabled: true, latestOnly: true).metrics.first { $0.id == "waist" }?.latest?.day == "2026-02-01")
}

#if canImport(HealthKit)
private actor ObservedScale: HealthKitDataSource {
    private(set) var onChange: (@Sendable () async -> Void)?
    private(set) var reads = 0
    private(set) var release: CheckedContinuation<Void, Never>?
    nonisolated let started = AsyncStream.makeStream(of: Void.self)
    private var request: HKAuthorizationRequestStatus = .shouldRequest
    func setRequest(_ status: HKAuthorizationRequestStatus) { request = status }
    nonisolated func isHealthDataAvailable() -> Bool { true }
    func readRequestStatus() async throws -> HKAuthorizationRequestStatus { request }
    func requestReadAuthorization() async throws { Issue.record("Restoring observers must never prompt") }
    func enableBackgroundObservers(onChange: @escaping @Sendable () async -> Void) async throws -> Bool {
        self.onChange = onChange
        return true
    }
    func fetchWorkoutDeltas(anchorData: Data?) async throws -> WorkoutDeltaBatch {
        WorkoutDeltaBatch(workouts: [], nextAnchorData: anchorData)
    }
    func fetchDailyHistory(days: Int, referenceDate: Date, bodyOutlierDiscovery: Bool) async throws -> DailyHealthBatch {
        reads += 1
        let weight = [reading(referenceDate, 70)]
        let fat = reads == 1 ? [] : [reading(referenceDate, 19)]
        if reads == 1 {
            await withCheckedContinuation {
                release = $0
                started.continuation.yield()
            }
        }
        return DailyHealthBatch(summaries: [], bodyTrends: .analyze(weights: weight, fats: fat, generatedAt: referenceDate))
    }
    func finishFirstRead() { release?.resume(); release = nil }
}

@Test func reviewedHealthRestoresObserversWithoutAnAnchorOrAnyReadings() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let source = ObservedScale()
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let engine = HealthDeltaSyncEngine(dataSource: source, containerStore: store, anchorStore: InMemoryAnchorStore())
    await source.setRequest(.unknown)
    #expect(await engine.resumeObserversIfConnected() == .unavailable)
    #expect(await source.onChange == nil)
    await source.setRequest(.unnecessary)
    #expect(await engine.resumeObserversIfConnected() == .reviewed)
    #expect(await source.onChange != nil)
    #expect(await source.reads == 0)
}

@Test func localRecoveryRestoresTodayWithoutSendingEventsOrChangingWorkoutSync() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let anchors = InMemoryAnchorStore()
    let transport = WebhookCapture()
    let dispatcher = WebhookDispatcher(
        configuration: WebhookConfiguration(endpointURL: URL(string: "https://example.test/health"), isEnabled: true, authMode: .none),
        keychain: InMemoryKeychainStore(), transport: transport, queueFileURL: dir.appendingPathComponent("queue.json")
    )
    let source = BodyHistorySource(samples: [reading(Date(), 70)])
    let engine = HealthDeltaSyncEngine(dataSource: source, containerStore: store, anchorStore: anchors, webhookDispatcher: dispatcher)
    try await engine.recoverDailyReadings()
    #expect(try store.loadDailySummaries(days: 1, exactDay: nil).first?.bodyComposition?.weightKg == 70)
    #expect(try anchors.loadAnchorData(forKey: HealthDeltaSyncEngine.workoutAnchorKey) == nil)
    #expect(try store.loadSyncStatus() == nil)
    #expect(await transport.payload == nil)
}

@Test func emptyRecoveryPreservesPopulatedDaysAndBodyHistory() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let now = Date()
    let day = BulkheadHealthCodec.dayString(from: now)
    try store.saveDailySummary(.init(day: day, bodyComposition: .init(weightKg: 70)))
    let archive = BodyTrendSnapshot.analyze(weights: [reading(now, 70)], generatedAt: now)
    try store.saveBodyTrends(archive)
    for readings in [[], [reading(now, 72)]] {
        let source = BodyHistorySource(samples: readings)
        let engine = HealthDeltaSyncEngine(dataSource: source, containerStore: store, anchorStore: InMemoryAnchorStore())
        try await engine.recoverDailyReadings()
        #expect(try store.loadDailySummaries(days: 1, exactDay: day).first?.bodyComposition?.weightKg == 70)
        #expect(try store.loadBodyTrends()?.weight?.latest?.rawValue == 70)
    }
}

@Test(.timeLimit(.minutes(1))) func coldRecoveryWaitsForTheOutstandingObserver() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let source = ObservedScale()
    await source.setRequest(.unnecessary)
    let engine = HealthDeltaSyncEngine(dataSource: source, containerStore: CoordinatedContainerFileStore(rootURL: dir),
                                       anchorStore: InMemoryAnchorStore())
    let feedback = AsyncStream.makeStream(of: SyncRunOutcome.self)
    await engine.resumeObserversIfConnected { result in feedback.continuation.yield(result) }
    let notify = try #require(await source.onChange)
    let observing = Task { await notify() }
    var started = source.started.stream.makeAsyncIterator()
    await started.next()
    let recovery = Task { try await engine.recoverDailyReadings() }
    try await Task.sleep(for: .milliseconds(25))
    #expect(await source.reads == 1)
    await source.finishFirstRead()
    try await recovery.value
    await observing.value
    #expect(await source.reads == 2)
    var results = feedback.stream.makeAsyncIterator()
    let result = await results.next()
    #expect(result?.status.lastSuccessAt != nil)
}

@Test(.timeLimit(.minutes(1))) func observedChangeDuringAnImportIsAcknowledgedOnlyAfterItsOwnRead() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let source = ObservedScale()
    let anchors = InMemoryAnchorStore()
    let engine = HealthDeltaSyncEngine(dataSource: source, containerStore: store, anchorStore: anchors)
    #expect(await engine.resumeObserversIfConnected() == .firstRequest)
    #expect(await source.onChange == nil)
    try anchors.saveAnchorData(Data([1]), forKey: HealthDeltaSyncEngine.workoutAnchorKey)
    #expect(await engine.resumeObserversIfConnected() == .reviewChanges)
    let callback = await source.onChange
    let notify = try #require(callback)
    let initial = Task { await engine.syncNow() }
    var started = source.started.stream.makeAsyncIterator()
    await started.next()
    let next = Task {
        await notify()
        return try store.loadBodyTrends()?.metrics.first { $0.id == "bodyFat" }?.latest?.rawValue
    }
    await Task.yield()
    await source.finishFirstRead()
    _ = await initial.value
    #expect(try await next.value == 19)
    #expect(await source.reads == 2)
}
#endif
