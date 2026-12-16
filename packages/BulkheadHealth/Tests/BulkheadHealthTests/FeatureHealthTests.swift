// FeatureHealthTests — Exercise Health sync with synthetic readers and a temporary cache.
// INVARIANT: A partial sync can refresh its own fields only. No disabled data may leave in a webhook.
// WHY: A Watch workout and a locked-phone daily read can arrive in the same anchored batch.

import Foundation
import HealthKit
import Synchronization
import Testing
@testable import BulkheadHealth

private actor FeatureReader: HealthKitDataSource {
    private nonisolated let selection: Mutex<BallastFeatures?>
    nonisolated var configuredFeatures: BallastFeatures? { selection.withLock { $0 } }
    let workouts: [WorkoutDeltaRecord]
    let days: [DailyHealthSummary]
    let locked: Bool
    let medications: MedicationsSnapshot?
    let medicationsLocked: Bool
    var calls = [String]()

    init(workouts: [WorkoutDeltaRecord] = [], days: [DailyHealthSummary] = [], locked: Bool = false,
         medications: MedicationsSnapshot? = nil, medicationsLocked: Bool = false,
         disableDuringRead: BallastFeatures? = nil) {
        selection = Mutex(disableDuringRead)
        self.workouts = workouts
        self.days = days
        self.locked = locked
        self.medications = medications
        self.medicationsLocked = medicationsLocked
    }

    nonisolated func isHealthDataAvailable() -> Bool { true }
    func requestReadAuthorization() async throws {}
    func enableBackgroundObservers(onChange: @escaping @Sendable () async -> Void) async throws -> Bool { true }
    func fetchWorkoutDeltas(anchorData: Data?) async throws -> WorkoutDeltaBatch {
        calls.append("workouts")
        return WorkoutDeltaBatch(workouts: workouts, nextAnchorData: Data([42]))
    }
    func fetchDailyHistory(days: Int, referenceDate: Date, bodyOutlierDiscovery: Bool) async throws -> DailyHealthBatch {
        calls.append("days")
        if locked { throw HealthSyncError.databaseInaccessible }
        selection.withLock { $0?.recovery = false }
        return DailyHealthBatch(summaries: self.days, bodyTrends: .analyze(weights: [], generatedAt: referenceDate))
    }
    func fetchMedications(doseLookbackDays: Int, referenceDate: Date) async throws -> MedicationsSnapshot? {
        calls.append("medications")
        if medicationsLocked { throw HealthSyncError.databaseInaccessible }
        return medications
    }
    func fetchTelemetryMetadata(referenceDate: Date) async -> HealthKitTelemetryMetadata {
        calls.append("telemetry")
        return .init()
    }
}

private actor FeatureReceiver: WebhookTransport {
    let store: CoordinatedContainerFileStore
    let anchors: InMemoryAnchorStore
    var received: [WebhookEventPayload] = []
    init(_ store: CoordinatedContainerFileStore, _ anchors: InMemoryAnchorStore) {
        self.store = store
        self.anchors = anchors
    }
    func send(_ request: URLRequest, body: Data, preferBackground: Bool) async throws -> Int {
        let payload = try BulkheadHealthCodec.makeDecoder().decode(WebhookEventPayload.self, from: body)
        if let finish = payload.finish {
            let saved = try store.loadWorkouts(since: nil, activityType: nil, limit: nil)
            #expect(saved.contains { $0.id == finish.id })
            #expect(try anchors.loadAnchorData(forKey: HealthDeltaSyncEngine.workoutAnchorKey) == nil)
        }
        received.append(payload)
        return 204
    }
}

private struct FeatureFixture {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: CoordinatedContainerFileStore { .init(rootURL: dir) }
    let anchors = InMemoryAnchorStore()
    let now = Date(timeIntervalSince1970: 1_790_000_000)
    func remove() { try? FileManager.default.removeItem(at: dir) }
    func configure(_ features: BallastFeatures) throws {
        var config = BallastConfig()
        config.features = features
        try store.saveConfig(config)
    }
    func engine(_ source: FeatureReader, receiver: FeatureReceiver? = nil, since: Date? = nil) -> HealthDeltaSyncEngine {
        let dispatcher = receiver.map {
            WebhookDispatcher(configuration: .init(endpointURL: URL(string: "https://example.test/hook"),
                isEnabled: true, authMode: .none, finishesSince: since), transport: $0)
        }
        return HealthDeltaSyncEngine(dataSource: source, containerStore: store, anchorStore: anchors, webhookDispatcher: dispatcher)
    }
    func workout(_ kind: String, age: TimeInterval = 0) -> WorkoutDeltaRecord {
        let end = now.addingTimeInterval(-age)
        return .init(externalUUID: UUID(), activityType: kind, start: end.addingTimeInterval(-600),
                     end: end, durationSeconds: 600, sourceName: "Watch")
    }
}

@Test func partialDailySyncPreservesOtherFeaturesButNeverExportsTheirFields() async throws {
    let f = FeatureFixture()
    defer { f.remove() }
    let day = BulkheadHealthCodec.dayString(from: f.now)
    try f.store.saveDailySummary(.init(day: day, recovery: .init(hrvSDNNMs: 58), bodyComposition: .init(weightKg: 72)))
    let archive = BodyTrendSnapshot.analyze(weights: [], generatedAt: f.now.addingTimeInterval(-3600))
    try f.store.saveBodyTrends(archive)
    let incoming = DailyHealthSummary(day: day, recovery: .init(hrvSDNNMs: 81), nutrition: .init(energyKcal: 1900))
    let food = FeatureReader(days: [incoming])
    let receiver = FeatureReceiver(f.store, f.anchors)
    try f.configure(.init(recovery: false, strength: false, running: false, nutrition: .health))
    let result = await f.engine(food, receiver: receiver).syncNow(now: f.now)
    #expect(result.status.lastError == nil)
    #expect(await food.calls == ["days"])
    let saved = try #require(try f.store.loadDailySummaries(exactDay: day).first)
    #expect(saved.recovery?.hrvSDNNMs == 58 && saved.bodyComposition?.weightKg == 72)
    #expect(saved.nutrition?.energyKcal == 1900)
    #expect(try f.store.loadBodyTrends()?.generatedAt == archive.generatedAt)
    let payload = try #require(await receiver.received.first?.dailySummary)
    #expect(payload.recovery == nil && payload.bodyComposition == nil)
    #expect(payload.nutrition?.energyKcal == 1900)
    #expect(result.syncedDailySummaries.first?.recovery == nil)

    try f.configure(.init(recovery: true, strength: false, running: false, nutrition: .off))
    let recovery = FeatureReader(days: [.init(day: day, recovery: .init(hrvSDNNMs: 74), nutrition: .init(energyKcal: 4))])
    let refresh = await f.engine(recovery, receiver: receiver).syncNow(now: f.now)
    #expect(refresh.syncedDailySummaries.first?.nutrition == nil)
    #expect(await receiver.received.last?.dailySummary?.nutrition == nil)
    let updated = try #require(try f.store.loadDailySummaries(exactDay: day).first)
    #expect(updated.recovery?.hrvSDNNMs == 74 && updated.nutrition?.energyKcal == 1900)
}

@Test func disabledDailyReadsLeaveAllCachesIntact() async throws {
    let f = FeatureFixture()
    defer { f.remove() }
    let day = BulkheadHealthCodec.dayString(from: f.now)
    try f.store.saveDailySummary(.init(day: day, recovery: .init(hrvSDNNMs: 73)))
    try f.store.saveBodyTrends(.analyze(weights: [], generatedAt: f.now))
    for features in [
        BallastFeatures(recovery: false, strength: false, running: false, scale: true),
        BallastFeatures(recovery: false, strength: false, running: false, nutrition: .points),
        BallastFeatures(recovery: false, strength: false, running: false, scale: true, nutrition: .points),
        BallastFeatures(recovery: false, strength: true, running: false)
    ] {
        try f.configure(features)
        let lift = f.workout("strength_training")
        let reader = FeatureReader(workouts: [f.workout("running"), lift])
        let engine = f.engine(reader)
        try await engine.recoverDailyReadings()
        let result = await engine.syncNow(now: f.now.addingTimeInterval(30))
        #expect(await reader.calls == (features.training ? ["workouts"] : []))
        #expect(result.syncedWorkouts == (features.strength ? [lift] : []))
        #expect(try f.store.loadBodyTrends()?.generatedAt == f.now)
        #expect(try f.store.loadDailySummaries(exactDay: day).first?.recovery?.hrvSDNNMs == 73)
    }
}

@Test func turningOffRecoveryDiscardsAnInFlightReadAndPreventsFurtherWork() async throws {
    let f = FeatureFixture()
    defer { f.remove() }
    let day = BulkheadHealthCodec.dayString(from: f.now)
    let reader = FeatureReader(days: [.init(day: day, recovery: .init(hrvSDNNMs: 64))],
                               disableDuringRead: .init(strength: false, running: false, scale: true))
    let receiver = FeatureReceiver(f.store, f.anchors)
    let engine = f.engine(reader, receiver: receiver)
    _ = await engine.syncNow(now: f.now)
    _ = await engine.syncNow(now: f.now)
    #expect(await reader.calls == ["workouts", "days"])
    #expect(try f.store.loadDailySummaries().isEmpty)
    #expect(try f.store.loadBodyTrends() == nil)
    #expect(await receiver.received.isEmpty)
}

@Test func durableWatchFinishesSurviveLockedDailyReadAndIgnoreHistoryOrDisabledSports() async throws {
    for strength in [false, true] {
        let f = FeatureFixture()
        defer { f.remove() }
        try f.configure(.init(strength: strength, running: true))
        let run = f.workout("running")
        let lift = f.workout("functional_strength")
        let receiver = FeatureReceiver(f.store, f.anchors)
        let source = FeatureReader(workouts: [f.workout("running", age: 86400), f.workout("walking"), run, lift], locked: true)
        let engine = f.engine(source, receiver: receiver, since: f.now.addingTimeInterval(-3600))
        let outcome = await engine.syncNow(now: f.now)
        #expect(outcome.deferredUntilUnlock)
        #expect(try f.anchors.loadAnchorData(forKey: HealthDeltaSyncEngine.workoutAnchorKey) == Data([42]))
        _ = await engine.syncNow(now: f.now)
        let signals = await receiver.received
        #expect(signals.compactMap { $0.finish?.id } == (strength ? [run.id, lift.id] : [run.id]))
        #expect(signals.allSatisfy { $0.event == .workoutFinished && $0.workout == nil })
    }
}

@Test func nutritionSelectsOneWriterForAllNutrients() {
    let writers: [String: [HealthMetricKind: Double]] = [
        "local": [.dietaryEnergy: 1400, .dietaryProtein: 88, .dietaryWater: 1300],
        "trackerB": [.dietaryEnergy: 1400, .dietaryProtein: 125],
        "trackerA": [.dietaryEnergy: 1320, .dietaryCarbohydrates: 193],
        "hydration": [.dietaryWater: 2000]
    ]
    #expect(NutritionSummary.select(writers: writers, local: "local", mode: .health) ==
            .init(energyKcal: 1320, carbohydratesGrams: 193))
    #expect(NutritionSummary.select(writers: writers, local: "local", mode: .points) ==
            .init(energyKcal: 1400, proteinGrams: 88, waterMilliliters: 1300))
    #expect(NutritionSummary.select(writers: writers, local: "local", mode: .off) == nil)
    #expect(NutritionSummary.select(writers: ["local": [.dietaryEnergy: 100]], local: "local", mode: .health) == .init(energyKcal: 100))
}

@Test func disabledFeaturesRequestNoUnrelatedHealthTypes() {
    let nutrition = BallastHealthKitPermissions.readTypes(for: .init(recovery: false, strength: false, running: false, nutrition: .health))
    #expect(nutrition == Set(BallastHealthKitPermissions.dietaryMetrics.compactMap { $0.quantityType as HKObjectType? }))
    let strength = BallastHealthKitPermissions.readTypes(for: .init(recovery: false, running: false))
    #expect(strength.contains(HKObjectType.workoutType()))
    #expect(!strength.contains(HKQuantityType(.runningSpeed)) && !strength.contains(HKQuantityType(.bodyMass)))
    let recovery = BallastHealthKitPermissions.readTypes(for: .init(strength: false, running: false))
    #expect(!recovery.contains(HKQuantityType(.dietaryProtein)) && !recovery.contains(HKQuantityType(.runningSpeed)))
    #expect(recovery.contains(HKQuantityType(.bodyMass)))
    #expect(BallastHealthKitPermissions.readTypes(for: .init(recovery: false, strength: false, running: false, scale: true)).isEmpty)
}

@Test func heartRateRecoveryFollowsTrainingAndRecoveryReadAccess() {
    let type = HKQuantityType(.heartRateRecoveryOneMinute)
    for features in [
        BallastFeatures(recovery: false, strength: true, running: false),
        BallastFeatures(recovery: false, strength: false, running: true),
        BallastFeatures(recovery: true, strength: false, running: false)
    ] {
        #expect(BallastHealthKitPermissions.readTypes(for: features).contains(type))
    }
    for nutrition in BallastFeatures.Nutrition.allCases {
        let local = BallastFeatures(recovery: false, strength: false, running: false, scale: true, nutrition: nutrition)
        #expect(!BallastHealthKitPermissions.readTypes(for: local).contains(type))
    }
    #expect(!BallastHealthKitPermissions.phase2StrengthWriteTypes().contains(type))
    let observed = BallastHealthKitPermissions.observedSampleTypes().filter { $0.type == type }
    #expect(observed.count == 1 && observed.first?.frequency == .hourly)
}

@Test func heartRateRecoveryKeepsEachReadingAndReflectsHealthDeletions() throws {
    let type = HKQuantityType(.heartRateRecoveryOneMinute)
    let unit = HKUnit.count().unitDivided(by: .minute())
    try #require(type.is(compatibleWith: unit))
    let start = Date(timeIntervalSince1970: 1_790_000_000)
    func sample(_ type: HKQuantityType, _ bpm: Double, _ offset: TimeInterval) -> HKQuantitySample {
        let date = start.addingTimeInterval(offset)
        return HKQuantitySample(type: type, quantity: HKQuantity(unit: unit, doubleValue: bpm), start: date, end: date)
    }
    let first = sample(type, 25.5, 0)
    let second = sample(type, 32, 3600)
    let pulse = sample(HKQuantityType(.heartRate), 127, 1800)
    let readings = HeartRateRecoveryReading.snapshot([first, pulse, second])
    #expect(readings.map(\.id) == [first.uuid, second.uuid])
    #expect(readings.map(\.date) == [first.startDate, second.startDate])
    #expect(readings.map(\.bpm) == [25.5, 32])
    #expect(HeartRateRecoveryReading.snapshot([first]).map(\.id) == [first.uuid])
    #expect(HeartRateRecoveryReading.snapshot([]).isEmpty)
}

@Test func failedQueueWriteKeepsHealthAnchorAndAllowsImmediateReplay() async throws {
    let fixture = FeatureFixture()
    defer { fixture.remove() }
    try fixture.configure(.init())
    let blocked = fixture.dir.appendingPathComponent("unwritable")
    try Data([0]).write(to: blocked)
    let receiver = FeatureReceiver(fixture.store, fixture.anchors)
    let hook = WebhookDispatcher(configuration: .init(endpointURL: URL(string: "https://example.test/finish"),
        isEnabled: true, authMode: .none, finishesSince: fixture.now.addingTimeInterval(-30)),
        transport: receiver, queueFileURL: blocked.appendingPathComponent("queue"))
    let run = fixture.workout("running")
    let engine = HealthDeltaSyncEngine(dataSource: FeatureReader(workouts: [run]), containerStore: fixture.store,
                                       anchorStore: fixture.anchors, webhookDispatcher: hook)
    let failed = await engine.syncNow(now: fixture.now)
    #expect(failed.status.lastError != nil)
    #expect(try fixture.anchors.loadAnchorData(forKey: HealthDeltaSyncEngine.workoutAnchorKey) == nil)
    #expect(await receiver.received.isEmpty)

    try FileManager.default.removeItem(at: blocked)
    let recovered = await engine.syncNow(now: fixture.now)
    #expect(recovered.status.lastError == nil)
    #expect(try fixture.anchors.loadAnchorData(forKey: HealthDeltaSyncEngine.workoutAnchorKey) == Data([42]))
    #expect(await receiver.received.map(\.deliveryID) == [run.id])
}

@Test func revokingMedicationsPurgesCacheWhileLockedReadPreservesIt() async throws {
    let fixture = FeatureFixture()
    defer { fixture.remove() }
    try fixture.configure(.init(recovery: true, strength: false, running: false))
    let populated = MedicationsSnapshot(
        updatedAt: fixture.now,
        medications: [MedicationRecord(displayName: "Magnesium")],
        recentDoses: []
    )
    try fixture.store.saveMedicationsSnapshot(populated)
    #expect(try fixture.store.loadMedicationsSnapshot()?.medications.count == 1)

    // Locked database throws and must keep existing cached medications intact AND flag unlock retry.
    let lockedEngine = fixture.engine(FeatureReader(medications: nil, medicationsLocked: true))
    let lockedOutcome = await lockedEngine.syncNow(now: fixture.now.addingTimeInterval(60))
    #expect(lockedOutcome.deferredUntilUnlock)
    #expect(try fixture.store.loadMedicationsSnapshot()?.medications.count == 1)

    // Revoked / empty HealthKit medications snapshot must overwrite cache so stale medications disappear.
    let emptySnapshot = MedicationsSnapshot(updatedAt: fixture.now.addingTimeInterval(120), medications: [], recentDoses: [])
    let revokedEngine = fixture.engine(FeatureReader(medications: emptySnapshot))
    let outcome = await revokedEngine.syncNow(now: fixture.now.addingTimeInterval(120))
    #expect(outcome.status.lastError == nil)
    #expect(try fixture.store.loadMedicationsSnapshot()?.medications.isEmpty == true)
}

@Test func runningOnlyWorkoutsWithRestDaysComputeWorkoutDerivedEWMAACWR() throws {
    let engine = BallastPhysiologyEngine()
    let base = try #require(BulkheadHealthCodec.date(fromDayString: "2026-12-01"))
    // 4 runs spaced over 16 days (leaving rest days between runs) and ZERO daily recovery summaries.
    let offsets = [0, 4, 9, 15]
    let runs = offsets.map { offset -> WorkoutDeltaRecord in
        let start = base.addingTimeInterval(Double(offset) * 86_400 + 3600)
        return WorkoutDeltaRecord(
            externalUUID: UUID(),
            activityType: "running",
            start: start,
            end: start.addingTimeInterval(2400),
            durationSeconds: 2400,
            distanceMeters: 7500,
            activeEnergyKcal: 480,
            averageHeartRateBPM: 152
        )
    }
    let cockpit = engine.evaluateCockpit(
        targetDay: "2026-12-16",
        dailySummaries: [],
        workouts: runs
    )
    let acwr = try #require(cockpit.strain.acwr)
    #expect(acwr.calibratedDays == 16)
    #expect(acwr.status != .calibrating)
    #expect(acwr.acuteLoadEWMA > 0 && acwr.chronicLoadEWMA > 0)
}

@Test func icloudPlaceholderFilesAreEnumeratedDeletedAndNeverOverwriteImmutableFiles() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let localCache = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: localCache) }
    let store = CoordinatedContainerFileStore(rootURL: dir, healthCacheURL: localCache)

    let workoutsDir = dir.appendingPathComponent("workouts", isDirectory: true)
    try FileManager.default.createDirectory(at: workoutsDir, withIntermediateDirectories: true)
    let workoutID = UUID()
    let logical = workoutsDir.appendingPathComponent("2026-12-13_running_\(workoutID.uuidString).json")
    let stub = CoordinatedContainerFileStore.placeholderURL(for: logical)
    try Data("stub".utf8).write(to: stub)

    // listJSONFiles discovers evicted .json.icloud placeholders.
    let listed = try store.listJSONFiles(in: workoutsDir)
    #expect(listed.map(\.lastPathComponent) == [logical.lastPathComponent])

    // immutable write refuses to clobber an evicted placeholder.
    #expect(throws: Error.self) {
        try store.writeData(Data("{}".utf8), to: logical, immutable: true)
    }

    // purgeMirroredHealthCache deletes evicted mirrored Health placeholders too.
    try store.purgeMirroredHealthCache()
    #expect(!FileManager.default.fileExists(atPath: stub.path))

    // Evicted calendar.json preserves TrainingStore's explicit download-pending conflict.
    let trainingDir = dir.appendingPathComponent("training", isDirectory: true)
    try FileManager.default.createDirectory(at: trainingDir, withIntermediateDirectories: true)
    let calendarStub = trainingDir.appendingPathComponent(".calendar.json.icloud")
    try Data("stub".utf8).write(to: calendarStub)
    let router = BallastCommandRouter(store: store)
    #expect(throws: TrainingError.self) {
        _ = try router.trainingCalendar()
    }

    // Evicted ballast-config.json refuses to silently overwrite with a blank default BallastConfig.
    let configDir = dir.appendingPathComponent("config", isDirectory: true)
    try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
    let configStub = configDir.appendingPathComponent(".ballast-config.json.icloud")
    try Data("stub".utf8).write(to: configStub)
    #expect(throws: TrainingError.self) {
        _ = try router.updateConfig(.init(sleepGoalHours: 8.0))
    }
    #expect(!FileManager.default.fileExists(atPath: configDir.appendingPathComponent("ballast-config.json").path))
}

@Test func nonRunningCardioWorkoutsSyncWhenRunningIsEnabledWithoutRecovery() async throws {
    let f = FeatureFixture()
    defer { f.remove() }
    try f.configure(.init(recovery: false, strength: false, running: true))
    let ride = f.workout("cycling")
    let swim = f.workout("swimming")
    let climb = f.workout("climbing")
    let lift = f.workout("strength_training")
    let receiver = FeatureReceiver(f.store, f.anchors)
    let source = FeatureReader(workouts: [ride, swim, climb, lift])
    let result = await f.engine(source, receiver: receiver, since: f.now.addingTimeInterval(-3600)).syncNow(now: f.now)
    #expect(result.status.lastError == nil)
    #expect(Set(result.syncedWorkouts.map(\.id)) == Set([ride.id, swim.id]))
    #expect(await receiver.received.isEmpty)
}

@Test func bridgeReadsEveryRecordedSportWithoutEnablingStrengthPlanning() throws {
    let f = FeatureFixture()
    let bridge = try JSONDecoder().decode(BallastFeatures.self, from: JSONEncoder().encode(BallastFeatures.bridge))
    let old = BallastFeatures(strength: false, nutrition: .health)
    let strength = f.workout("functional_strength")
    #expect(!old.includes(strength))
    #expect(bridge.includes(strength))
    #expect(bridge.includes(f.workout("tennis")))
    #expect(!bridge.allows(.init(day: "2027-03-08", title: "Lift", activity: "strength_training")))
}
