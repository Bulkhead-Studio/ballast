// WorkoutStorageAndMuscleTests — Verifies HealthKit deletion sync, device-local Health cache isolation,
// generic multi-sport workout supplements, and muscle-group fractional volume calculations.
// INVARIANT: Apple Health stays source of truth; Health samples never enter iCloud unless explicitly bridged.
// WHY: Proves deletion propagation, §5.1.3 storage boundaries, and derived strength math against real files.

import Foundation
import Synchronization
import Testing
@testable import BulkheadHealth

#if canImport(HealthKit)
import HealthKit
import WorkoutKit

private actor DeletionHealthSource: HealthKitDataSource {
    var batches: [WorkoutDeltaBatch]
    var dailySummaries: [DailyHealthSummary]

    init(batches: [WorkoutDeltaBatch], dailySummaries: [DailyHealthSummary] = []) {
        self.batches = batches
        self.dailySummaries = dailySummaries
    }

    nonisolated func isHealthDataAvailable() -> Bool { true }
    func requestReadAuthorization() async throws {}
    func enableBackgroundObservers(onChange: @escaping @Sendable () async -> Void) async throws -> Bool { true }

    func fetchWorkoutDeltas(anchorData: Data?) async throws -> WorkoutDeltaBatch {
        guard !batches.isEmpty else { return WorkoutDeltaBatch(workouts: [], nextAnchorData: anchorData) }
        return batches.removeFirst()
    }

    func fetchDailyHistory(days: Int, referenceDate: Date, bodyOutlierDiscovery: Bool) async throws -> DailyHealthBatch {
        DailyHealthBatch(summaries: dailySummaries)
    }
}

private actor NoopWatchScheduler: WatchWorkoutScheduling {
    nonisolated func isSupported() -> Bool { true }
    nonisolated var capacity: Int { 50 }
    func authorizationState() async -> WatchSchedulerAuthState { .authorized }
    func requestAuthorization() async -> WatchSchedulerAuthState { .authorized }
    func schedule(_ planned: PlannedWatchWorkout) async throws -> WorkoutPlan {
        try WorkoutPlanBuilder.buildWorkoutPlan(from: planned)
    }
    func scheduledPlans() async -> [ScheduledWatchPlanSummary] { [] }
    func remove(_ planned: PlannedWatchWorkout) async throws {}
}

@Test func healthKitDeletionsPropagateAndPreserveLoggedStrengthSets() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ballast-del-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }

    let store = CoordinatedContainerFileStore(rootURL: dir)
    let anchors = InMemoryAnchorStore()
    let router = BallastCommandRouter(store: store)
    let coordinator = WorkoutInboxProcessor(store: store, scheduler: NoopWatchScheduler(), deviceID: UUID())
    let now = Date()

    // 1. Seed a planned run (completed ONLY via Health workoutID) and a completed strength lift with sets.
    let runSlot = TrainingSlot(day: "2026-12-10", time: "07:00", title: "Easy 5K", activity: "running")
    let bench = try #require(StrengthLibrary().variant("bench.bar")?.prescription())
    let liftSlot = TrainingSlot(day: "2026-12-10", title: "Upper", activity: "strength_training", exercises: [bench])
    try await coordinator.save([.put(runSlot), .put(liftSlot)], baseRevision: 0)

    let runHealthID = UUID()
    let liftExternalID = UUID()
    let liftHKUUID = UUID() // Distinct HKWorkout.uuid vs HKMetadataKeyExternalUUID

    let runRecord = WorkoutDeltaRecord(
        externalUUID: runHealthID, healthKitUUID: runHealthID, activityType: "running",
        start: now.addingTimeInterval(-3600), end: now.addingTimeInterval(-1800),
        durationSeconds: 1800, distanceMeters: 5000, trainingPlanID: runSlot.id
    )
    let liftRecord = WorkoutDeltaRecord(
        externalUUID: liftExternalID, healthKitUUID: liftHKUUID, activityType: "strength_training",
        syncIdentifier: StrengthWorkoutMetadataSeam(externalUUID: liftExternalID).syncIdentifier,
        start: now.addingTimeInterval(-7200), end: now.addingTimeInterval(-5400),
        durationSeconds: 1800
    )

    // Log a real strength set and finish the lift.
    let cal0 = try router.trainingCalendar()
    try await coordinator.performLift(.init(id: liftExternalID, sessionID: liftSlot.id, revision: cal0.revision, action: .startWithHealth), now: now)
    let cal1 = try router.trainingCalendar()
    let firstTarget = try #require(cal1.entries.first { $0.id == liftSlot.id }?.lift?.next)
    try await coordinator.performLift(.init(sessionID: liftSlot.id, revision: cal1.revision,
        action: .recordSet(firstTarget.id, .init(segments: [.init(load: 80, count: 8)], effort: .rir(2)))), now: now)
    let cal2 = try router.trainingCalendar()
    try await coordinator.performLift(.init(sessionID: liftSlot.id, revision: cal2.revision, action: .finishEarly(effort: 8)), now: now)

    // First sync imports both workouts; second sync deletes both using HealthKit's HKDeletedObject.uuid!
    let source = DeletionHealthSource(batches: [
        WorkoutDeltaBatch(workouts: [runRecord, liftRecord], nextAnchorData: Data([1])),
        WorkoutDeltaBatch(workouts: [], deletedExternalIDs: [runHealthID, liftHKUUID], nextAnchorData: Data([2]))
    ])
    let engine = HealthDeltaSyncEngine(
        dataSource: source, containerStore: store, anchorStore: anchors, inboxProcessor: coordinator
    )

    let first = await engine.syncNow(now: now)
    #expect(first.syncedWorkouts.count == 2)
    #expect(try store.loadWorkouts(since: nil, activityType: nil, limit: nil).count == 2)
    _ = try await coordinator.processInbox(now: now)
    let linkedCal = try router.trainingCalendar()
    #expect(linkedCal.entries.first { $0.id == runSlot.id }?.workoutID == runHealthID)
    #expect(linkedCal.entries.first { $0.id == runSlot.id }?.status == .completed)
    #expect(linkedCal.entries.first { $0.id == liftSlot.id }?.workoutID == liftExternalID)

    // Second sync propagates HealthKit deletions!
    let second = await engine.syncNow(now: now.addingTimeInterval(60))
    #expect(Set(second.deletedWorkoutIDs) == [runHealthID, liftExternalID])
    #expect(try store.loadWorkouts(since: nil, activityType: nil, limit: nil).isEmpty)
    #expect(try anchors.loadAnchorData(forKey: HealthDeltaSyncEngine.workoutAnchorKey) == Data([2]))

    // Verify reconciliation: run reverts to planned; lift unlinks Health but keeps ALL logged sets and stays completed!
    let reconciled = try router.trainingCalendar()
    let runEntry = try #require(reconciled.entries.first { $0.id == runSlot.id })
    #expect(runEntry.workoutID == nil)
    #expect(runEntry.status == .planned)

    let liftEntry = try #require(reconciled.entries.first { $0.id == liftSlot.id })
    #expect(liftEntry.workoutID == nil)
    #expect(liftEntry.status == .completed)
    let performedRows = liftEntry.lift?.rows.filter { $0.performance != nil } ?? []
    #expect(performedRows.count == 1)
    #expect(performedRows.first?.performance?.segments.first?.load == 80)
}

private actor SpyWebhookTransport: WebhookTransport {
    var payloads: [WebhookEventPayload] = []
    func send(_ request: URLRequest, body: Data, preferBackground: Bool) async throws -> Int {
        if let decoded = try? BulkheadHealthCodec.makeDecoder().decode(WebhookEventPayload.self, from: body) {
            payloads.append(decoded)
        }
        return 204
    }
}

@Test func rebuildHealthCacheReimportsWithoutTouchingSemanticsOrReplayingHistoricalWebhooks() async throws {
    let icloud = FileManager.default.temporaryDirectory.appendingPathComponent("ballast-rebuild-ic-\(UUID().uuidString)")
    let local = FileManager.default.temporaryDirectory.appendingPathComponent("ballast-rebuild-lc-\(UUID().uuidString)")
    defer {
        try? FileManager.default.removeItem(at: icloud)
        try? FileManager.default.removeItem(at: local)
    }

    let store = CoordinatedContainerFileStore(rootURL: icloud, healthCacheURL: local, mirrorHealthToContainer: { false })
    let anchors = InMemoryAnchorStore()
    let router = BallastCommandRouter(store: store)
    let spy = SpyWebhookTransport()
    let hook = WebhookDispatcher(
        configuration: .init(endpointURL: URL(string: "https://example.test/deltas"), isEnabled: true, authMode: .none),
        transport: spy
    )
    let now = Date()

    let staleID = UUID()
    let freshID = UUID()
    try store.saveWorkout(WorkoutDeltaRecord(
        externalUUID: staleID, activityType: "cycling",
        start: now.addingTimeInterval(-7200), end: now.addingTimeInterval(-3600), durationSeconds: 3600
    ))
    try anchors.saveAnchorData(Data([9]), forKey: HealthDeltaSyncEngine.workoutAnchorKey)
    _ = try router.saveWorkoutSupplement(WorkoutSupplement(workoutID: freshID, title: "Zone 2 Ride", notes: "Smooth cadence", tags: ["z2"]))

    let freshWorkout = WorkoutDeltaRecord(
        externalUUID: freshID, activityType: "cycling",
        start: now.addingTimeInterval(-3600), end: now.addingTimeInterval(-600), durationSeconds: 3000,
        cyclingPowerAvgWatts: 215, cyclingCadenceRPM: 88, elevationAscendedMeters: 420
    )
    let source = DeletionHealthSource(batches: [
        WorkoutDeltaBatch(workouts: [freshWorkout], nextAnchorData: Data([10]))
    ])
    let engine = HealthDeltaSyncEngine(dataSource: source, containerStore: store, anchorStore: anchors, webhookDispatcher: hook)
    let outcome = await engine.rebuildHealthCache(now: now)

    #expect(outcome.syncedWorkouts.map(\.externalUUID) == [freshID])
    let loaded = try store.loadWorkouts(since: nil, activityType: nil, limit: nil)
    #expect(loaded.map(\.externalUUID) == [freshID])
    // Rebuild must NEVER spam historical .workoutSynced webhooks!
    #expect(await spy.payloads.isEmpty)
    // Semantic supplement survived untouched in iCloud container!
    let savedSup = try #require(try router.workoutSupplement(for: freshID))
    #expect(savedSup.title == "Zone 2 Ride")
    #expect(savedSup.tags == ["z2"])
}

@Test func legacyICloudHealthCacheMigratesToLocalAndPurgesICloudWhenBridgeIsOff() throws {
    let icloud = FileManager.default.temporaryDirectory.appendingPathComponent("ballast-mig-ic-\(UUID().uuidString)")
    let local = FileManager.default.temporaryDirectory.appendingPathComponent("ballast-mig-lc-\(UUID().uuidString)")
    defer {
        try? FileManager.default.removeItem(at: icloud)
        try? FileManager.default.removeItem(at: local)
    }

    // Seed legacy v0.7 iCloud container with workouts + daily summary.
    let legacyWriter = CoordinatedContainerFileStore(rootURL: icloud)
    let id = UUID()
    let now = Date()
    try legacyWriter.saveWorkout(WorkoutDeltaRecord(
        externalUUID: id, activityType: "running",
        start: now.addingTimeInterval(-1800), end: now, durationSeconds: 1800, distanceMeters: 5000
    ))
    try legacyWriter.saveDailySummary(DailyHealthSummary(day: "2026-12-10", recovery: .init(hrvSDNNMs: 62)))

    // Upgrade to v0.8 split store with Mac bridge OFF (default).
    let upgraded = CoordinatedContainerFileStore(rootURL: icloud, healthCacheURL: local, mirrorHealthToContainer: { false })
    try upgraded.migrateLegacyHealthCacheIfNeeded()

    // Local device cache now holds all migrated records; iCloud holds ZERO Health files!
    #expect(try upgraded.loadWorkouts(since: nil, activityType: nil, limit: nil).map(\.externalUUID) == [id])
    #expect(try upgraded.loadDailySummaries(days: nil, exactDay: nil).map(\.day) == ["2026-12-10"])
    #expect(try legacyWriter.loadWorkouts(since: nil, activityType: nil, limit: nil).isEmpty)
    #expect(try legacyWriter.loadDailySummaries(days: nil, exactDay: nil).isEmpty)
}
#endif

@Test func separateHealthCacheKeepsAppleHealthOutOfICloudUntilExplicitlyBridged() throws {
    let icloud = FileManager.default.temporaryDirectory.appendingPathComponent("ballast-ic-\(UUID().uuidString)")
    let local = FileManager.default.temporaryDirectory.appendingPathComponent("ballast-lc-\(UUID().uuidString)")
    defer {
        try? FileManager.default.removeItem(at: icloud)
        try? FileManager.default.removeItem(at: local)
    }

    let mirrorFlag = Mutex(false)
    let store = CoordinatedContainerFileStore(
        rootURL: icloud,
        healthCacheURL: local,
        mirrorHealthToContainer: { mirrorFlag.withLock { $0 } }
    )
    let now = Date()
    let workoutID = UUID()
    let workout = WorkoutDeltaRecord(
        externalUUID: workoutID, activityType: "cycling",
        start: now.addingTimeInterval(-3600), end: now, durationSeconds: 3600,
        cyclingPowerAvgWatts: 230, cyclingCadenceRPM: 90
    )
    try store.saveWorkout(workout)
    try store.saveDailySummary(DailyHealthSummary(day: "2026-12-10", recovery: .init(hrvSDNNMs: 68)))
    try store.saveBodyTrends(.analyze(weights: [], generatedAt: now))
    try store.saveMedicationsSnapshot(MedicationsSnapshot(updatedAt: now, medications: [], recentDoses: []))
    try store.saveWorkoutSupplement(WorkoutSupplement(workoutID: workoutID, title: "Hill Tempo", notes: "Felt strong", tags: ["Climb", "Aero"]))

    // Semantic iCloud container has ONLY the supplement — ZERO HealthKit mirrors!
    let icloudReader = CoordinatedContainerFileStore(rootURL: icloud)
    #expect(try icloudReader.loadWorkouts(since: nil, activityType: nil, limit: nil).isEmpty)
    #expect(try icloudReader.loadDailySummaries(days: nil, exactDay: nil).isEmpty)
    #expect(try icloudReader.loadBodyTrends() == nil)
    #expect(try icloudReader.loadMedicationsSnapshot() == nil)
    #expect(try icloudReader.loadWorkoutSupplement(workoutID: workoutID)?.title == "Hill Tempo")

    // Local device cache has all Health data immediately.
    #expect(try store.loadWorkouts(since: nil, activityType: nil, limit: nil).count == 1)
    #expect(try store.loadDailySummaries(days: nil, exactDay: nil).count == 1)

    // Opt-in Mac bridge mirrors cleanly to iCloud.
    mirrorFlag.withLock { $0 = true }
    try store.mirrorHealthCacheToContainer()
    #expect(try icloudReader.loadWorkouts(since: nil, activityType: nil, limit: nil).count == 1)
    #expect(try icloudReader.loadDailySummaries(days: nil, exactDay: nil).count == 1)

    // Deleting a workout removes it from BOTH local cache and iCloud mirror.
    let deleted = try store.deleteWorkouts(matchingIDs: [workoutID])
    #expect(deleted == [workoutID])
    #expect(try store.loadWorkouts(since: nil, activityType: nil, limit: nil).isEmpty)
    #expect(try icloudReader.loadWorkouts(since: nil, activityType: nil, limit: nil).isEmpty)

    // Disabling Mac bridge purges all remaining mirrored Health data from iCloud while keeping local intact!
    mirrorFlag.withLock { $0 = false }
    try store.purgeMirroredHealthCache()
    #expect(try icloudReader.loadDailySummaries(days: nil, exactDay: nil).isEmpty)
    #expect(try icloudReader.loadBodyTrends() == nil)
    #expect(try store.loadDailySummaries(days: nil, exactDay: nil).count == 1)
    #expect(try icloudReader.loadWorkoutSupplement(workoutID: workoutID)?.tags == ["climb", "aero"])
}

@Test func multiSportVisibilityAndActivityCatalogWorkOutOfTheBox() {
    let now = Date()
    func record(_ type: String) -> WorkoutDeltaRecord {
        WorkoutDeltaRecord(externalUUID: UUID(), activityType: type, start: now.addingTimeInterval(-1800), end: now, durationSeconds: 1800)
    }
    let full = BallastFeatures(recovery: true, strength: true, running: true)
    #expect(full.includes(record("cycling")))
    #expect(full.includes(record("swimming")))
    #expect(full.includes(record("climbing")))
    #expect(full.includes(record("strength_training")))
    #expect(full.includes(record("running")))

    let runOnly = BallastFeatures(recovery: false, strength: false, running: true)
    #expect(runOnly.includes(record("running")))
    #expect(runOnly.includes(record("cycling")))
    #expect(runOnly.includes(record("swimming")))
    #expect(!runOnly.includes(record("climbing")))
    #expect(!runOnly.includes(record("strength_training")))

    let recoveryOnly = BallastFeatures(recovery: true, strength: false, running: false)
    #expect(recoveryOnly.includes(record("cycling")))
    #expect(recoveryOnly.includes(record("swimming")))
    #expect(recoveryOnly.includes(record("climbing")))
    #expect(!recoveryOnly.includes(record("strength_training")))
    #expect(!recoveryOnly.includes(record("running")))

    let nutritionOnly = BallastFeatures(recovery: false, strength: false, running: false, nutrition: .points)
    #expect(!nutritionOnly.includes(record("cycling")))
    #expect(!nutritionOnly.includes(record("running")))
    #expect(!nutritionOnly.includes(record("strength_training")))

    #expect(WorkoutActivityCatalog.descriptor(for: "cycling").symbolName == "figure.outdoor.cycle")
    #expect(WorkoutActivityCatalog.descriptor(for: "pickleball").displayName == "Pickleball")
    #expect(WorkoutActivityCatalog.descriptor(for: "future_sport_2030").displayName == "Future Sport 2030")
}

@Test func muscleGroupsFractionalVolumeAndEstimatedOneRM() throws {
    // Every standard movement has primary muscles and no primary/secondary overlap.
    for variant in StrengthLibrary.standard {
        #expect(!variant.primaryMuscles.isEmpty, "Missing primary muscles for \(variant.id)")
        #expect(Set(variant.primaryMuscles).isDisjoint(with: Set(variant.secondaryMuscles)),
                "Overlap in \(variant.id)")
    }

    let library = StrengthLibrary()
    // Muscle-group search finds matching exercises.
    let chestMatches = library.search("chest")
    #expect(chestMatches.contains { $0.id == "bench.bar" })
    #expect(chestMatches.contains { $0.id == "pushup" })
    let shoulderMatches = library.search("shoulders")
    #expect(shoulderMatches.contains { $0.id == "press.bar" })
    #expect(shoulderMatches.contains { $0.id == "raise.db" })

    // Backward-compatible legacy JSON without primaryMuscles/secondaryMuscles decodes cleanly.
    let legacyJSON = #"{"id":"00000000-0000-4000-8000-000000000099","name":"Cable Fly","family":"Push","kind":"stack","measure":"reps","aliases":[]}"#
    let decodedLegacy = try JSONDecoder().decode(LiftVariant.self, from: Data(legacyJSON.utf8))
    #expect(decodedLegacy.primaryMuscles.isEmpty && decodedLegacy.secondaryMuscles.isEmpty)

    // Estimated 1RM checks.
    #expect(MuscleVolumeEngine.estimatedOneRM(load: 100, reps: 1) == 100)
    #expect(MuscleVolumeEngine.estimatedOneRM(load: 100, reps: 5) == 116.7)
    #expect(MuscleVolumeEngine.estimatedOneRM(load: 0, reps: 5) == nil)
    #expect(MuscleVolumeEngine.estimatedOneRM(load: 100, reps: 31) == nil)

    // Build a strength week with bench press (3 planned sets, 2 performed working + 1 warmup + 1 skipped).
    var bench = try #require(library.variant("bench.bar")?.prescription())
    bench.sets = 3
    bench.warmups = [.init(count: 10, load: 40)]
    let slot = TrainingSlot(day: "2026-12-10", title: "Push", activity: "strength_training", exercises: [bench])
    var calendar = TrainingCalendar()
    calendar.entries = [.init(slot: slot)]
    let now = Date()
    try calendar.performLift(.init(sessionID: slot.id, revision: 0, action: .start), now: now)
    // Record warmup (must NOT count toward volume!)
    let warmupTarget = try #require(calendar.entries[0].lift?.next)
    #expect(warmupTarget.isWarmup)
    try calendar.performLift(.init(sessionID: slot.id, revision: calendar.revision,
        action: .recordSet(warmupTarget.id, .init(segments: [.init(load: 40, count: 10)], warmup: true))), now: now)
    // Record 2 working sets (1 hard RIR 2, 1 easy RIR 5) and skip the 3rd working set!
    let set1 = try #require(calendar.entries[0].lift?.next)
    try calendar.performLift(.init(sessionID: slot.id, revision: calendar.revision,
        action: .recordSet(set1.id, .init(segments: [.init(load: 100, count: 8)], effort: .rir(2)))), now: now)
    let set2 = try #require(calendar.entries[0].lift?.next)
    try calendar.performLift(.init(sessionID: slot.id, revision: calendar.revision,
        action: .recordSet(set2.id, .init(segments: [.init(load: 100, count: 8)], effort: .rir(5)))), now: now)
    let set3 = try #require(calendar.entries[0].lift?.next)
    try calendar.performLift(.init(sessionID: slot.id, revision: calendar.revision, action: .skipSet(set3.id)), now: now)

    let report = MuscleVolumeEngine.weeklyVolume(calendar: calendar, fromDay: "2026-12-07", throughDay: "2026-12-13")
    #expect(report.totalPlannedSets == 3)
    #expect(report.totalPerformedSets == 2)
    let chest = try #require(report.performed.first { $0.muscle == .chest })
    #expect(chest.directSets == 2)
    #expect(chest.indirectSets == 0)
    #expect(chest.effectiveSets == 2.0)
    #expect(chest.hardSets == 1.0)
    #expect(chest.tonnageKg == 1600.0)

    let triceps = try #require(report.performed.first { $0.muscle == .triceps })
    #expect(triceps.directSets == 0)
    #expect(triceps.indirectSets == 2)
    #expect(triceps.effectiveSets == 1.0)
    #expect(triceps.hardSets == 0.5)

    // UnifiedWorkout joins Health + Lift + Supplement + derived MuscleVolume cleanly.
    let health = WorkoutDeltaRecord(externalUUID: UUID(), activityType: "strength_training",
                                    start: now.addingTimeInterval(-1800), end: now, durationSeconds: 1800)
    let sup = WorkoutSupplement(workoutID: health.externalUUID, title: "Heavy Push", notes: "Elbow felt solid", tags: ["pr"])
    let unified = UnifiedWorkout(health: health, entry: calendar.entries[0], supplement: sup, library: library)
    #expect(unified.displayName == "Heavy Push")
    #expect(unified.muscleVolume.first { $0.muscle == .chest }?.effectiveSets == 2.0)
    #expect(unified.supplement?.tags == ["pr"])
}
