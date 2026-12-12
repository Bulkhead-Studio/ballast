import Foundation
import Testing
import BulkheadCore
@testable import BulkheadHealth
#if canImport(HealthKit)
import HealthKit
#endif
#if canImport(WorkoutKit)
import WorkoutKit
#endif

// Only test fixtures write the pre-programme inbox. Production migrates and removes each file.
private extension CoordinatedContainerFileStore {
    func seedLegacyPlan(_ plan: PlannedWatchWorkout) throws {
        let file = rootURL.appendingPathComponent(BulkheadContainerLayout.plannedWorkoutsDirectory)
            .appendingPathComponent(plan.id.uuidString.lowercased() + ".json")
        try writeJSON(plan, to: file)
    }
}

// MARK: - Test Doubles

private final class MockWebhookTransport: WebhookTransport, @unchecked Sendable {
    struct RecordedRequest: Sendable {
        let url: URL?
        let headers: [String: String]
        let body: Data
        let preferBackground: Bool
    }

    private let lock = NSLock()
    private var nextStatusCodes: [Result<Int, Error>]
    private var recorded: [RecordedRequest] = []

    init(responses: [Result<Int, Error>]) {
        self.nextStatusCodes = responses
    }

    func send(_ request: URLRequest, body: Data, preferBackground: Bool) async throws -> Int {
        let outcome: Result<Int, Error> = lock.withLock {
            recorded.append(RecordedRequest(
                url: request.url,
                headers: request.allHTTPHeaderFields ?? [:],
                body: body,
                preferBackground: preferBackground
            ))
            if nextStatusCodes.isEmpty {
                return .success(200)
            }
            return nextStatusCodes.removeFirst()
        }
        return try outcome.get()
    }

    func recordedRequests() -> [RecordedRequest] {
        lock.withLock { recorded }
    }
}

#if canImport(HealthKit) && canImport(WorkoutKit)
private final class FakeHealthKitDataSource: HealthKitDataSource, @unchecked Sendable {
    private let lock = NSLock()
    var available: Bool = true
    var workoutBatchResults: [Result<WorkoutDeltaBatch, Error>] = []
    var dailySummaries: [DailyHealthSummary] = []
    var observedAnchors: [Data?] = []
    var observedDailyLookbackDays: [Int] = []

    func isHealthDataAvailable() -> Bool { available }
    func requestReadAuthorization() async throws {}
    func enableBackgroundObservers(onChange: @escaping @Sendable () async -> Void) async throws -> Bool { true }

    func fetchWorkoutDeltas(anchorData: Data?) async throws -> WorkoutDeltaBatch {
        let result: Result<WorkoutDeltaBatch, Error> = lock.withLock {
            observedAnchors.append(anchorData)
            if workoutBatchResults.isEmpty {
                return .success(WorkoutDeltaBatch(workouts: [], nextAnchorData: anchorData))
            }
            return workoutBatchResults.removeFirst()
        }
        return try result.get()
    }

    func fetchDailyHistory(days: Int, referenceDate: Date, bodyOutlierDiscovery: Bool) async throws -> DailyHealthBatch {
        lock.withLock {
            observedDailyLookbackDays.append(days)
            return DailyHealthBatch(summaries: dailySummaries, bodyTrends: .analyze(weights: [], generatedAt: referenceDate))
        }
    }
}

private final class FakeWatchScheduler: WatchWorkoutScheduling, @unchecked Sendable {
    private let lock = NSLock()
    private var scheduled: [UUID: PlannedWatchWorkout] = [:]
    private var removedIDs: [UUID] = []

    func isSupported() -> Bool { true }
    let access: WatchSchedulerAuthState
    init(access: WatchSchedulerAuthState = .authorized) { self.access = access }
    func authorizationState() async -> WatchSchedulerAuthState { access }
    func requestAuthorization() async -> WatchSchedulerAuthState { .authorized }

    func schedule(_ planned: PlannedWatchWorkout) async throws -> WorkoutPlan {
        let plan = try WorkoutPlanBuilder.buildWorkoutPlan(from: planned)
        lock.withLock { scheduled[planned.id] = planned }
        return plan
    }

    func remove(_ planned: PlannedWatchWorkout) async throws {
        lock.withLock {
            scheduled.removeValue(forKey: planned.id)
            removedIDs.append(planned.id)
        }
    }

    func scheduledPlans() async -> [ScheduledWatchPlanSummary] {
        lock.withLock {
            scheduled.values.map {
                ScheduledWatchPlanSummary(
                    id: $0.id,
                    displayName: $0.displayName,
                    activityType: $0.activityType,
                    scheduledDate: $0.scheduledFor,
                    isComplete: false
                )
            }
        }
    }

    let capacity = 50

    func removed() -> [UUID] {
        lock.withLock { removedIDs }
    }
}
#endif

// MARK: - Model & Schema Tests

@Test func workoutDeltaAndPlannedWatchWorkoutRoundTripJSON() throws {
    let id = UUID()
    let start = Date(timeIntervalSince1970: 1_796_800_000)
    let end = start.addingTimeInterval(1800)

    let workout = WorkoutDeltaRecord(
        externalUUID: id,
        activityType: "running",
        brandName: "Easy Z2 30m",
        isIndoor: true,
        start: start,
        end: end,
        durationSeconds: 1800,
        distanceMeters: 4800,
        activeEnergyKcal: 360,
        averageHeartRateBPM: 146,
        effortScore: 4,
        segments: [
            WorkoutSegmentRecord(
                activityType: "running",
                start: start,
                end: end,
                durationSeconds: 1800,
                distanceMeters: 4800,
                activeEnergyKcal: 360,
                averageHeartRateBPM: 146
            )
        ]
    )

    let encoder = BulkheadHealthCodec.makeEncoder()
    let decoder = BulkheadHealthCodec.makeDecoder()

    let decoded = try decoder.decode(WorkoutDeltaRecord.self, from: encoder.encode(workout))
    #expect(decoded == workout)
    #expect(decoded.paceSecondsPerKilometer == 375.0)

    let plan = PlannedWatchWorkout(
        id: id,
        activityType: "running",
        isIndoor: false,
        displayName: "8x200m Repeats",
        scheduledFor: start,
        warmup: PlannedWorkoutStep(displayName: "Warmup", goalKind: .timeSeconds, goalValue: 600),
        blocks: [
            PlannedIntervalBlock(
                iterations: 8,
                work: PlannedWorkoutStep(displayName: "Fast 200m", goalKind: .distanceMeters, goalValue: 200),
                recovery: PlannedWorkoutStep(displayName: "Walk", goalKind: .timeSeconds, goalValue: 90)
            )
        ],
        cooldown: PlannedWorkoutStep(displayName: "Cooldown", goalKind: .timeSeconds, goalValue: 300)
    )
    let decodedPlan = try decoder.decode(PlannedWatchWorkout.self, from: encoder.encode(plan))
    #expect(decodedPlan == plan)
}

@Test func phase2StrengthMetadataSeamProducesIdempotentHealthKitKeys() {
    let extID = UUID()
    let seam = StrengthWorkoutMetadataSeam(
        externalUUID: extID,
        syncVersion: 2,
        brandName: "Upper Strength A",
        isIndoor: true,
        isCoached: false,
        effortScore: 8
    )
    #if canImport(HealthKit)
    let dict = seam.healthKitMetadataDictionary()
    #expect(dict[HKMetadataKeyExternalUUID] as? String == extID.uuidString)
    #expect(dict[HKMetadataKeySyncIdentifier] as? String == "ballast.strength.\(extID.uuidString.lowercased())")
    #expect(dict[HKMetadataKeySyncVersion] as? Int == 2)
    #expect(dict[HKMetadataKeyWorkoutBrandName] as? String == "Upper Strength A")
    #expect(dict[HKMetadataKeyIndoorWorkout] as? Bool == true)

    let start = Date(timeIntervalSince1970: 1_796_800_000)
    let sample = seam.effortScoreSample(start: start, end: start.addingTimeInterval(2400))
    #expect(sample != nil)
    #expect(sample?.quantity.doubleValue(for: .appleEffortScore()) == 8.0)
    #endif
}

// MARK: - Container Store Tests

@Test func coordinatedContainerStorePersistsAndFiltersAllRecordTypes() throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("bulkhead-container-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let store = CoordinatedContainerFileStore(rootURL: tempDir)
    let baseDate = Date(timeIntervalSince1970: 1_796_800_000)

    let run = WorkoutDeltaRecord(
        externalUUID: UUID(),
        activityType: "running",
        start: baseDate,
        end: baseDate.addingTimeInterval(1800),
        durationSeconds: 1800,
        distanceMeters: 5000
    )
    let ride = WorkoutDeltaRecord(
        externalUUID: UUID(),
        activityType: "cycling",
        start: baseDate.addingTimeInterval(3600),
        end: baseDate.addingTimeInterval(7200),
        durationSeconds: 3600,
        distanceMeters: 25_000
    )
    try store.saveWorkout(run)
    try store.saveWorkout(ride)

    let all = try store.loadWorkouts()
    #expect(all.count == 2)
    #expect(all.first?.activityType == "cycling")

    let onlyRuns = try store.loadWorkouts(activityType: "running")
    #expect(onlyRuns == [run])

    let summary = DailyHealthSummary(
        day: "2026-12-09",
        updatedAt: baseDate,
        sleep: SleepSummary(totalHours: 7.5, deepHours: 1.4, remHours: 1.9, coreHours: 4.2, awakeHours: 0.3),
        recovery: RecoverySummary(hrvSDNNMs: 68, restingHeartRateBPM: 51, vo2Max: 52.4),
        bodyComposition: BodyCompositionSummary(weightKg: 76.2, bodyFatPercent: 14.8, sourceName: "Tare"),
        nutrition: NutritionSummary(energyKcal: 2350, proteinGrams: 175, carbohydratesGrams: 240, fatGrams: 72)
    )
    try store.saveDailySummary(summary)
    let loadedDay = try store.loadDailySummaries(exactDay: "2026-12-09")
    #expect(loadedDay == [summary])

    let plan = PlannedWatchWorkout(
        activityType: "running",
        displayName: "Threshold 4x5m",
        scheduledFor: baseDate.addingTimeInterval(86400),
        blocks: [
            PlannedIntervalBlock(
                iterations: 4,
                work: PlannedWorkoutStep(displayName: "Threshold", goalKind: .timeSeconds, goalValue: 300),
                recovery: PlannedWorkoutStep(displayName: "Float", goalKind: .timeSeconds, goalValue: 120)
            )
        ]
    )
    try store.seedLegacyPlan(plan)
    #expect(try store.loadPlannedWorkouts(status: .pending) == [plan])

    try store.deletePlannedWorkout(id: plan.id)
    #expect(try store.loadPlannedWorkouts().isEmpty)
}

// MARK: - Planned Gram Meal & Validator Tests

@Test func plannedGramMealRoundTripsJSONAndComputesCaloriesAndStatus() throws {
    let mealID = UUID()
    let created = Date(timeIntervalSince1970: 1_796_810_000)
    let updated = created.addingTimeInterval(300)

    let meal = PlannedGramMeal(
        id: mealID,
        dateString: "2026-12-09",
        proteinPoints: 1.5,
        carbPoints: 1.0,
        fatPoints: 0.5,
        alcoholPoints: 0,
        cheatPoints: 0,
        fiberGrams: 8,
        waterMilliliters: 500,
        label: "Chicken Rice Bowl",
        emoji: "🍗",
        note: "150g grilled chicken + 1 cup jasmine rice",
        status: .pending,
        createdAt: created,
        updatedAt: created
    )

    #expect(meal.estimatedCalories == 560.0)

    let encoder = BulkheadHealthCodec.makeEncoder()
    let decoder = BulkheadHealthCodec.makeDecoder()
    let decoded = try decoder.decode(PlannedGramMeal.self, from: encoder.encode(meal))
    #expect(decoded == meal)

    let ingested = meal.withStatus(.ingested, updatedAt: updated)
    #expect(ingested.status == .ingested)
    #expect(ingested.createdAt == created)
    #expect(ingested.updatedAt == updated)

    // Partial JSON defaults omitted macros to 0 and status to .pending.
    let partialJSON = """
    {"id":"\(mealID.uuidString)","dateString":"2026-12-09","proteinPoints":2,"label":"Whey Shake"}
    """
    let partial = try decoder.decode(PlannedGramMeal.self, from: Data(partialJSON.utf8))
    #expect(partial.proteinPoints == 2)
    #expect(partial.carbPoints == 0)
    #expect(partial.fatPoints == 0)
    #expect(partial.status == .pending)
}

@Test func gramMealValidatorAcceptsValidMealsAndRejectsInvalidPayloads() throws {
    let validMacro = PlannedGramMeal(
        dateString: "2026-12-09",
        proteinPoints: 2.0,
        carbPoints: 1.0,
        fatPoints: 0.5,
        label: "Steak & Rice"
    )
    try GramMealValidator.validate(validMacro)

    let validWaterOnly = PlannedGramMeal(
        dateString: "2026-12-09",
        waterMilliliters: 750,
        label: "Electrolyte Bottle"
    )
    try GramMealValidator.validate(validWaterOnly)

    #expect(throws: GramMealValidationError.invalidDateString("2026-02-30")) {
        try GramMealValidator.validate(PlannedGramMeal(dateString: "2026-02-30", proteinPoints: 1, label: "Eggs"))
    }
    #expect(throws: GramMealValidationError.invalidDateString("2026-1-5")) {
        try GramMealValidator.validate(PlannedGramMeal(dateString: "2026-1-5", proteinPoints: 1, label: "Eggs"))
    }
    #expect(throws: GramMealValidationError.emptyLabel) {
        try GramMealValidator.validate(PlannedGramMeal(dateString: "2026-12-09", proteinPoints: 1, label: "   "))
    }
    #expect(throws: GramMealValidationError.negativeValue("fat_points")) {
        try GramMealValidator.validate(PlannedGramMeal(dateString: "2026-12-09", proteinPoints: 1, fatPoints: -0.5, label: "Bad"))
    }
    #expect(throws: GramMealValidationError.exceedsUpperBound("protein_points", GramMealValidator.maxMacroPoints)) {
        try GramMealValidator.validate(PlannedGramMeal(dateString: "2026-12-09", proteinPoints: 26, label: "Too Much"))
    }
    #expect(throws: GramMealValidationError.noPositiveValues) {
        try GramMealValidator.validate(PlannedGramMeal(dateString: "2026-12-09", label: "Zero Meal"))
    }
}

@Test func coordinatedContainerStorePersistsFiltersAndDeletesGramMeals() throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("bulkhead-gram-meals-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let store = CoordinatedContainerFileStore(rootURL: tempDir)
    let baseDate = Date(timeIntervalSince1970: 1_796_820_000)

    let pendingMeal = PlannedGramMeal(
        dateString: "2026-12-09",
        proteinPoints: 2.0,
        carbPoints: 1.5,
        fatPoints: 1.0,
        label: "Salmon Poke",
        emoji: "🍣",
        status: .pending,
        createdAt: baseDate,
        updatedAt: baseDate
    )
    let ingestedMeal = PlannedGramMeal(
        dateString: "2026-12-08",
        proteinPoints: 1.5,
        label: "Greek Yogurt",
        status: .ingested,
        createdAt: baseDate.addingTimeInterval(-3600),
        updatedAt: baseDate.addingTimeInterval(-3600)
    )

    try store.saveGramMeal(pendingMeal)
    try store.saveGramMeal(ingestedMeal)

    let allMeals = try store.loadGramMeals()
    #expect(allMeals == [ingestedMeal, pendingMeal])
    #expect(try store.loadGramMeals(status: .pending) == [pendingMeal])
    #expect(try store.loadGramMeals(status: .ingested) == [ingestedMeal])
    #expect(try store.loadGramMeal(id: pendingMeal.id) == pendingMeal)

    try store.deleteGramMeal(id: pendingMeal.id)
    #expect(try store.loadGramMeal(id: pendingMeal.id) == nil)
    #expect(try store.loadGramMeals(status: .pending).isEmpty)
}

// MARK: - WorkoutKit Builder & Inbox Processor Tests

#if canImport(HealthKit) && canImport(WorkoutKit)
@Test func workoutPlanBuilderTranslatesCustomSingleGoalAndPacerAndRejectsInvalid() throws {
    let start = Date(timeIntervalSince1970: 1_796_850_000)

    let customPlanned = PlannedWatchWorkout(
        kind: .custom,
        activityType: "running",
        isIndoor: false,
        displayName: "6x400m Track",
        scheduledFor: start,
        warmup: PlannedWorkoutStep(displayName: "Jog", goalKind: .timeSeconds, goalValue: 600, alertKind: .heartRateZone, alertMin: 2),
        blocks: [
            PlannedIntervalBlock(
                iterations: 6,
                work: PlannedWorkoutStep(
                    displayName: "400m Fast",
                    goalKind: .distanceMeters,
                    goalValue: 400,
                    alertKind: .paceRangeSecondsPerKm,
                    alertMin: 225,
                    alertMax: 240
                ),
                recovery: PlannedWorkoutStep(
                    displayName: "Recover",
                    goalKind: .timeSeconds,
                    goalValue: 90,
                    alertKind: .heartRateRange,
                    alertMin: 110,
                    alertMax: 135
                )
            )
        ],
        cooldown: PlannedWorkoutStep(displayName: "Easy", goalKind: .timeSeconds, goalValue: 300)
    )
    let customPlan = try WorkoutPlanBuilder.buildWorkoutPlan(from: customPlanned)
    #expect(customPlan.id == customPlanned.id)
    if case .custom(let built) = customPlan.workout {
        #expect(built.displayName == "6x400m Track")
        #expect(built.blocks.count == 1)
        #expect(built.blocks[0].iterations == 6)
    } else {
        Issue.record("Expected custom workout")
    }

    let singlePlanned = PlannedWatchWorkout(
        kind: .singleGoal,
        activityType: "running",
        displayName: "5K Run",
        scheduledFor: start,
        singleGoal: PlannedWorkoutStep(goalKind: .distanceMeters, goalValue: 5000)
    )
    let singlePlan = try WorkoutPlanBuilder.buildWorkoutPlan(from: singlePlanned)
    if case .goal(let single) = singlePlan.workout {
        #expect(single.activity == .running)
    } else {
        Issue.record("Expected single goal workout")
    }

    let pacerPlanned = PlannedWatchWorkout(
        kind: .pacer,
        activityType: "running",
        displayName: "Sub-20 5K",
        scheduledFor: start,
        pacerDistanceMeters: 5000,
        pacerDurationSeconds: 1200
    )
    let pacerPlan = try WorkoutPlanBuilder.buildWorkoutPlan(from: pacerPlanned)
    if case .pacer(let pacer) = pacerPlan.workout {
        #expect(pacer.distance.converted(to: .meters).value == 5000)
    } else {
        Issue.record("Expected pacer workout")
    }

    let badActivity = PlannedWatchWorkout(
        kind: .custom,
        activityType: "not_a_real_sport",
        displayName: "Invalid",
        scheduledFor: start,
        blocks: [PlannedIntervalBlock(iterations: 1, work: PlannedWorkoutStep(goalKind: .timeSeconds, goalValue: 60))]
    )
    #expect(throws: WorkoutPlanValidationError.unsupportedActivity("not_a_real_sport")) {
        try WorkoutPlanBuilder.buildWorkoutPlan(from: badActivity)
    }

    let emptyCustom = PlannedWatchWorkout(
        kind: .custom,
        activityType: "running",
        displayName: "Empty",
        scheduledFor: start
    )
    #expect(throws: WorkoutPlanValidationError.missingBlocksOrSteps) {
        try WorkoutPlanBuilder.buildWorkoutPlan(from: emptyCustom)
    }
}

@Test(arguments: [WatchSchedulerAuthState.denied, .notDetermined, .restricted, .unsupported])
func workoutInboxKeepsPendingPlansUntilWatchAccessIsGranted(_ access: WatchSchedulerAuthState) async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let scheduler = FakeWatchScheduler(access: access)
    let plan = PlannedWatchWorkout(
        kind: .singleGoal, activityType: "running", displayName: "Run", scheduledFor: Date().addingTimeInterval(3600),
        singleGoal: PlannedWorkoutStep(goalKind: .timeSeconds, goalValue: 1800)
    )
    try store.seedLegacyPlan(plan)
    let report = try await WorkoutInboxProcessor(store: store, scheduler: scheduler).processInbox()
    #expect(report.scheduledIDs.isEmpty)
    #expect(await scheduler.scheduledPlans().isEmpty)
    let migrated = try BallastCommandRouter(store: store).trainingCalendar()
    #expect(migrated.entries.first?.status == .planned)
    #expect(migrated.entries.first?.delivery == .unavailable)
    #expect(try store.loadPlannedWorkouts().isEmpty)
}

@Test func workoutInboxProcessorSchedulesPendingAndRemovesCancelled() async throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("bulkhead-inbox-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let store = CoordinatedContainerFileStore(rootURL: tempDir)
    let scheduler = FakeWatchScheduler()
    let processor = WorkoutInboxProcessor(store: store, scheduler: scheduler)

    let pendingPlan = PlannedWatchWorkout(
        kind: .singleGoal,
        activityType: "running",
        displayName: "Morning 30m",
        scheduledFor: Date().addingTimeInterval(3600),
        singleGoal: PlannedWorkoutStep(goalKind: .timeSeconds, goalValue: 1800),
        status: .pending
    )
    let cancelledPlan = PlannedWatchWorkout(
        kind: .singleGoal,
        activityType: "running",
        displayName: "Old Plan",
        scheduledFor: Date().addingTimeInterval(7200),
        singleGoal: PlannedWorkoutStep(goalKind: .timeSeconds, goalValue: 900),
        status: .cancelled
    )
    try store.seedLegacyPlan(pendingPlan)
    try store.seedLegacyPlan(cancelledPlan)
    _ = try await scheduler.schedule(cancelledPlan)

    let report = try await processor.processInbox()
    #expect(report.scheduledIDs == [pendingPlan.id])
    #expect(report.cancelledIDs == [cancelledPlan.id])
    #expect(report.failedIDs.isEmpty)

    let migrated = try BallastCommandRouter(store: store).trainingCalendar()
    #expect(migrated.entries.first { $0.id == pendingPlan.id }?.delivery == .scheduled)
    #expect(migrated.entries.first { $0.id == cancelledPlan.id }?.status == .cancelled)
    #expect(try store.loadPlannedWorkouts().isEmpty)
    #expect(scheduler.removed() == [cancelledPlan.id])
}
#endif

// MARK: - Webhook Dispatcher Tests

@Test func webhookDispatcherSignsWithKeychainSecretAndBuffersOfflineRetries() async throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("bulkhead-webhook-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let keychain = InMemoryKeychainStore()
    let transport = MockWebhookTransport(responses: [
        .failure(WebhookError.transportFailure("offline")),
        .success(200)
    ])
    let endpoint = URL(string: "https://hooks.example.test/api/hooks/ballast")!
    let dispatcher = WebhookDispatcher(
        configuration: WebhookConfiguration(
            endpointURL: endpoint,
            isEnabled: true,
            authMode: .bearerAndHMAC
        ),
        keychain: keychain,
        transport: transport,
        queueFileURL: tempDir.appendingPathComponent("queue.json")
    )
    let testSecret = "ballast-test-key"
    try await dispatcher.setSecret(testSecret)

    let now = Date(timeIntervalSince1970: 1_796_800_000)
    let payload = WebhookEventPayload(event: .ping, timestamp: now)

    // First attempt fails -> queued cleanly on disk.
    let firstReceipt = await dispatcher.dispatch(payload, now: now)
    #expect(firstReceipt == nil)
    #expect(await dispatcher.pendingDeliveries().count == 1)

    // Flush after retry backoff -> succeeds and empties queue.
    let flushed = await dispatcher.flushQueue(now: now.addingTimeInterval(60))
    #expect(flushed == 1)
    #expect(await dispatcher.pendingDeliveries().isEmpty)

    let requests = transport.recordedRequests()
    #expect(requests.count == 2)
    let req = try #require(requests.last)
    #expect(req.headers["Authorization"] == "Bearer \(testSecret)")
    let timestamp = try #require(req.headers["X-Ballast-Timestamp"])
    let expectedSig = "sha256=" + WebhookDispatcher.hmacSHA256Hex(
        body: req.body,
        timestamp: timestamp,
        secret: testSecret
    )
    #expect(req.headers["X-Ballast-Signature"] == expectedSig)

    // Plaintext HTTP on non-localhost is rejected.
    #expect(throws: WebhookError.insecureScheme("http")) {
        try WebhookDispatcher.validateEndpointURL(URL(string: "http://remote.example.test/hook")!)
    }
    try WebhookDispatcher.validateEndpointURL(URL(string: "http://127.0.0.1:8787/hook")!)
}

// MARK: - HealthDeltaSyncEngine Locked-Phone & Anchored Delta Tests

#if canImport(HealthKit) && canImport(WorkoutKit)
@Test func syncEngineHandlesDatabaseInaccessibleThenRetriesCleanlyOnUnlock() async throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("bulkhead-sync-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let containerStore = CoordinatedContainerFileStore(rootURL: tempDir)
    let anchorStore = InMemoryAnchorStore()
    let dataSource = FakeHealthKitDataSource()
    let start = Date(timeIntervalSince1970: 1_796_800_000)
    let workout = WorkoutDeltaRecord(
        externalUUID: UUID(),
        activityType: "running",
        start: start,
        end: start.addingTimeInterval(1500),
        durationSeconds: 1500,
        distanceMeters: 4200,
        segments: [
            WorkoutSegmentRecord(
                activityType: "running",
                start: start,
                end: start.addingTimeInterval(750),
                durationSeconds: 750,
                distanceMeters: 2100,
                averageHeartRateBPM: 152
            )
        ],
        trainingPlanID: UUID()
    )
    let anchorBytes = Data("anchor-v1".utf8)
    dataSource.workoutBatchResults = [
        .failure(HealthSyncError.databaseInaccessible),
        .success(WorkoutDeltaBatch(workouts: [workout], nextAnchorData: anchorBytes))
    ]
    dataSource.dailySummaries = [
        DailyHealthSummary(
            day: "2026-12-09",
            updatedAt: start,
            recovery: RecoverySummary(hrvSDNNMs: 71, restingHeartRateBPM: 49)
        )
    ]

    // A secondary device still syncs Health even if it cannot write the training calendar.
    let owner = WorkoutInboxProcessor(store: containerStore, scheduler: FakeWatchScheduler(), deviceID: UUID())
    try await owner.claimCalendar()
    let secondary = WorkoutInboxProcessor(store: containerStore, scheduler: FakeWatchScheduler(), deviceID: UUID())
    let engine = HealthDeltaSyncEngine(
        dataSource: dataSource,
        containerStore: containerStore,
        anchorStore: anchorStore,
        inboxProcessor: secondary,
        deviceName: "Test iPhone"
    )

    // 1. Locked-phone background wake fails with errorDatabaseInaccessible:
    //    no anchor saved, pendingUnlockRetry set, status records lock state.
    let lockedOutcome = await engine.syncNow(now: start)
    #expect(lockedOutcome.deferredUntilUnlock == true)
    #expect(lockedOutcome.status.wasDatabaseInaccessible == true)
    #expect(await engine.isPendingUnlockRetry() == true)
    #expect(try anchorStore.loadAnchorData(forKey: HealthDeltaSyncEngine.workoutAnchorKey) == nil)

    // 2. Device unlocks -> retryIfNeededOnUnlock succeeds, persists workout + daily + anchor.
    let unlockedOutcome = try #require(await engine.retryIfNeededOnUnlock())
    #expect(unlockedOutcome.deferredUntilUnlock == false)
    #expect(unlockedOutcome.syncedWorkouts == [workout])
    #expect(unlockedOutcome.status.wasDatabaseInaccessible == false)
    #expect(unlockedOutcome.status.workoutsSyncedCount == 1)
    #expect(unlockedOutcome.status.dailyDaysSyncedCount == 1)
    #expect(await engine.isPendingUnlockRetry() == false)
    #expect(try anchorStore.loadAnchorData(forKey: HealthDeltaSyncEngine.workoutAnchorKey) == anchorBytes)
}
#endif
