// HealthDeltaSyncEngine — HealthKit observers, workout imports and daily summaries for Ballast.
// INVARIANT: Each anchor follows its durable workout writes. Locked reads retry on unlock.
// INVARIANT: A disabled feature keeps its cache private and never overwrites it with an empty read.
// WHY: The same HealthKit wake can include a new Watch finish and an unavailable daily history.

import Foundation
import BulkheadCore
import BulkheadSignals
#if canImport(HealthKit)
import HealthKit
import WorkoutKit

public enum HealthSyncError: Error, Equatable, LocalizedError, Sendable {
    case healthKitUnavailable
    case databaseInaccessible
    case queryFailed(String)

    public var errorDescription: String? {
        switch self {
        case .healthKitUnavailable:
            return "HealthKit is not available on this device (iOS only)"
        case .databaseInaccessible:
            return "Apple Health database is encrypted while iPhone is locked; will retry on unlock"
        case .queryFailed(let message):
            return "HealthKit query failed: \(message)"
        }
    }
}

public struct WorkoutDeltaBatch: Equatable, Sendable {
    public let workouts: [WorkoutDeltaRecord]
    public let deletedExternalIDs: [UUID]
    public let nextAnchorData: Data?

    public init(
        workouts: [WorkoutDeltaRecord],
        deletedExternalIDs: [UUID] = [],
        nextAnchorData: Data? = nil
    ) {
        self.workouts = workouts
        self.deletedExternalIDs = deletedExternalIDs
        self.nextAnchorData = nextAnchorData
    }
}

public struct HealthKitTelemetryMetadata: Equatable, Sendable {
    public let earliestAuthorizedSampleDate: Date?
    public let limitedAccessTruncatedDays: Int?

    public init(
        earliestAuthorizedSampleDate: Date? = nil,
        limitedAccessTruncatedDays: Int? = nil
    ) {
        self.earliestAuthorizedSampleDate = earliestAuthorizedSampleDate
        self.limitedAccessTruncatedDays = limitedAccessTruncatedDays
    }
}

/// Keep the two streams separate. Only the latest measured daily values may reach webhooks.
public struct DailyHealthBatch: Sendable {
    public let summaries: [DailyHealthSummary]
    /// nil means skipped. A snapshot with no samples means an authorized read found no measurements.
    public let bodyTrends: BodyTrendSnapshot?

    public init(summaries: [DailyHealthSummary], bodyTrends: BodyTrendSnapshot? = nil) {
        self.summaries = summaries
        self.bodyTrends = bodyTrends
    }
}

/// One discrete Apple Health sample. Keep multiple sessions on the same day separate.
/// WHY: The one-minute drop is neither a daily average nor a score inferred from workout HR.
public struct HeartRateRecoveryReading: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let date: Date
    public let bpm: Double

    public init(id: UUID, date: Date, bpm: Double) {
        self.id = id
        self.date = date
        self.bpm = bpm
    }

    static func snapshot(_ samples: [HKQuantitySample]) -> [Self] {
        let metric = HealthMetricKind.heartRateRecovery
        let unit = metric.unit
        return samples.compactMap { sample in
            guard sample.quantityType == metric.quantityType,
                  sample.quantity.is(compatibleWith: unit) else { return nil }
            let bpm = sample.quantity.doubleValue(for: unit)
            guard bpm.isFinite, bpm > 0 else { return nil }
            return Self(id: sample.uuid, date: sample.startDate, bpm: bpm)
        }
    }
}

/// Tare trends join readings to a weight. The daily timeline keeps each metric's own latest
/// value, including measurements from a source that does not supply weight.
struct BodyArchiveRead {
    let trends: BodyTrendSnapshot
    private let latest: [Date: [HealthMetricKind: NormalizedBodySample]]

    init(weights: [NormalizedBodySample], fats: [NormalizedBodySample], bmis: [NormalizedBodySample],
         leans: [NormalizedBodySample], waists: [NormalizedBodySample], calendar: Calendar,
         dailyStart: Date, generatedAt: Date, enabled: Bool) {
        trends = BodyTrendSnapshot.analyze(weights: weights, fats: fats, bmis: bmis, leans: leans,
                                           waists: waists, calendar: calendar, generatedAt: generatedAt, enabled: enabled)
        var latest: [Date: [HealthMetricKind: NormalizedBodySample]] = [:]
        let streams: [(HealthMetricKind, [NormalizedBodySample])] = [
            (.weight, weights), (.bodyFatPercentage, fats), (.bmi, bmis), (.leanBodyMass, leans),
            (.waistCircumference, waists)
        ]
        for (metric, samples) in streams {
            for sample in samples where sample.startDate >= dailyStart {
                let day = calendar.startOfDay(for: sample.startDate)
                if let previous = latest[day]?[metric],
                   previous.startDate > sample.startDate ||
                   (previous.startDate == sample.startDate && previous.uuid < sample.uuid) { continue }
                latest[day, default: [:]][metric] = sample
            }
        }
        self.latest = latest
    }

    func measured(on dayStart: Date) -> BodyCompositionSummary? {
        guard let values = latest[dayStart] else { return nil }
        return BodyCompositionSummary(
            weightKg: values[.weight]?.value,
            bodyFatPercent: values[.bodyFatPercentage]?.value,
            bmi: values[.bmi]?.value,
            leanBodyMassKg: values[.leanBodyMass]?.value,
            waistCircumferenceCm: values[.waistCircumference]?.value,
            measuredAt: values[.weight]?.startDate,
            sourceName: values[.weight]?.sourceName
        )
    }
}

// HealthKit discloses whether a permission sheet is needed, never which reads were granted.
public enum HealthSetup: Equatable, Sendable {
    case firstRequest, reviewChanges, reviewed, locked, unavailable
}

public protocol HealthKitDataSource: Sendable {
    /// Local selection wins over an older copy of the config from another device.
    var configuredFeatures: BallastFeatures? { get }
    func readRequestStatus() async throws -> HKAuthorizationRequestStatus
    func isHealthDataAvailable() -> Bool
    func requestReadAuthorization() async throws
    func enableBackgroundObservers(onChange: @escaping @Sendable () async -> Void) async throws -> Bool
    func fetchWorkoutDeltas(anchorData: Data?) async throws -> WorkoutDeltaBatch
    func fetchDailyHistory(days: Int, referenceDate: Date, bodyOutlierDiscovery: Bool) async throws -> DailyHealthBatch
    func fetchMedications(doseLookbackDays: Int, referenceDate: Date) async throws -> MedicationsSnapshot?
    func fetchTelemetryMetadata(referenceDate: Date) async -> HealthKitTelemetryMetadata
    func requestMedicationPerObjectAuthorization() async throws
}

public extension HealthKitDataSource {
    var configuredFeatures: BallastFeatures? { nil }
    func readRequestStatus() async throws -> HKAuthorizationRequestStatus { .unknown }
    func fetchMedications(doseLookbackDays: Int, referenceDate: Date) async throws -> MedicationsSnapshot? { nil }
    func fetchTelemetryMetadata(referenceDate: Date) async -> HealthKitTelemetryMetadata { HealthKitTelemetryMetadata() }
    func requestMedicationPerObjectAuthorization() async throws {}
}

public struct SyncRunOutcome: Equatable, Sendable {
    public let status: SyncStatusRecord
    public let syncedWorkouts: [WorkoutDeltaRecord]
    public let deletedWorkoutIDs: [UUID]
    public let syncedDailySummaries: [DailyHealthSummary]
    public let deferredUntilUnlock: Bool

    public init(
        status: SyncStatusRecord,
        syncedWorkouts: [WorkoutDeltaRecord],
        deletedWorkoutIDs: [UUID] = [],
        syncedDailySummaries: [DailyHealthSummary],
        deferredUntilUnlock: Bool
    ) {
        self.status = status
        self.syncedWorkouts = syncedWorkouts
        self.deletedWorkoutIDs = deletedWorkoutIDs
        self.syncedDailySummaries = syncedDailySummaries
        self.deferredUntilUnlock = deferredUntilUnlock
    }
}

extension NutritionSummary {
    // A day belongs to one writer. Prefer a calorie log, then broader nutrient coverage.
    static func select(writers: [String: [HealthMetricKind: Double]], local: String,
                       mode: BallastFeatures.Nutrition) -> Self? {
        let selected: [HealthMetricKind: Double]?
        switch mode {
        case .off: return nil
        case .points: selected = writers[local]
        case .health:
            // Before the split, Ballast itself exported Gram totals. Retain those days
            // without adding them to another writer's values during handover.
            selected = writers.filter { $0.key != local }.min { lhs, rhs in
                (lhs.value[.dietaryEnergy] == nil ? 1 : 0, -lhs.value.count, lhs.key) <
                    (rhs.value[.dietaryEnergy] == nil ? 1 : 0, -rhs.value.count, rhs.key)
            }?.value ?? writers[local]
        }
        guard let values = selected else { return nil }
        let nutrition = Self(energyKcal: values[.dietaryEnergy], proteinGrams: values[.dietaryProtein],
                             carbohydratesGrams: values[.dietaryCarbohydrates], fatGrams: values[.dietaryFatTotal],
                             fiberGrams: values[.dietaryFiber], waterMilliliters: values[.dietaryWater])
        return nutrition.isEmpty ? nil : nutrition
    }
}

private extension DailyHealthSummary {
    var hasReadings: Bool {
        sleep != nil || recovery?.isEmpty == false || activity?.isEmpty == false ||
            bodyComposition?.isEmpty == false || nutrition?.isEmpty == false
    }

    // The cache preserves disabled fields. A returned summary or webhook never includes them.
    func scoped(to features: BallastFeatures, preserving previous: Self? = nil) -> Self {
        Self(day: day, updatedAt: updatedAt,
             sleep: features.recovery ? sleep : previous?.sleep,
             recovery: features.recovery ? recovery : previous?.recovery,
             activity: features.recovery ? activity : previous?.activity,
             bodyComposition: features.recovery ? bodyComposition : previous?.bodyComposition,
             nutrition: features.nutrition != .off ? nutrition : previous?.nutrition)
    }
}

private extension BallastFeatures {
    var readsDailyHistory: Bool { recovery || (usesHealthSummary && nutrition != .off) }

    // Recovery uses workouts from every activity for strain. Training alone reads its sports only.
    var workoutActivities: [HKWorkoutActivityType]? {
        if recovery { return nil }
        var types: [HKWorkoutActivityType] = running ? [.running, .cycling, .walking, .swimming] : []
        if strength { types += [.traditionalStrengthTraining, .functionalStrengthTraining] }
        return types
    }

    var workoutPredicate: NSPredicate? {
        guard let workoutActivities else { return nil }
        return NSCompoundPredicate(orPredicateWithSubpredicates: workoutActivities.map {
            HKQuery.predicateForWorkouts(with: $0)
        })
    }

    var workoutAnchor: String {
        // HealthKit anchors belong to a specific query. Newly enabled sports need their own initial read.
        let key = HealthDeltaSyncEngine.workoutAnchorKey
        guard let workoutActivities else { return key }
        return key + "." + workoutActivities.map { String($0.rawValue) }.joined(separator: "-")
    }
}

public actor HealthDeltaSyncEngine {
    public static let workoutAnchorKey = "hk.anchor.workouts.v1"
    public static let defaultInitialBackfillDays = 60
    public static let backfillThresholdDays = 30
    public static let defaultIncrementalForegroundDays = 7
    public static let defaultIncrementalBackgroundDays = 3

    private let dataSource: any HealthKitDataSource
    private let containerStore: any HealthContainerStore
    private let anchorStore: any AnchorStore
    private let webhookDispatcher: WebhookDispatcher?
    private let inboxProcessor: WorkoutInboxProcessor?
    private let deviceName: String?

    private var pendingUnlockRetry = false
    private var backgroundDeliveryEnabled = false
    private var cloudKitSubscriptionActive = false
    private var isSyncing = false
    private var pendingObservers: [CheckedContinuation<Void, Never>] = []
    private var observerDidSync: (@Sendable (SyncRunOutcome) async -> Void)?
    private var waitingConnections: [CheckedContinuation<Void, Never>] = []

    public init(
        dataSource: any HealthKitDataSource,
        containerStore: any HealthContainerStore,
        anchorStore: any AnchorStore,
        webhookDispatcher: WebhookDispatcher? = nil,
        inboxProcessor: WorkoutInboxProcessor? = nil,
        deviceName: String? = nil
    ) {
        self.dataSource = dataSource
        self.containerStore = containerStore
        self.anchorStore = anchorStore
        self.webhookDispatcher = webhookDispatcher
        self.inboxProcessor = inboxProcessor
        self.deviceName = deviceName
    }

    public func setCloudKitSubscriptionActive(_ active: Bool) {
        cloudKitSubscriptionActive = active
    }

    public func isPendingUnlockRetry() -> Bool {
        pendingUnlockRetry
    }

    private func selection(_ config: BallastConfig?) -> BallastFeatures {
        dataSource.configuredFeatures ?? config?.features ?? BallastFeatures(nutrition: .health)
    }

    private func checkSelection(_ features: BallastFeatures) throws {
        try Task.checkCancellation()
        if let current = dataSource.configuredFeatures, current != features { throw CancellationError() }
    }

    public func connect() async throws -> SyncRunOutcome {
        let features = try selection(containerStore.loadConfig())
        guard features.usesHealthSummary, dataSource.isHealthDataAvailable() else {
            throw HealthSyncError.healthKitUnavailable
        }
        try await dataSource.requestReadAuthorization()
        // Chain iOS 26+ per-object medications authorization into the single Apple Health connect flow.
        // If declined or unavailable, continue syncing cleanly and hide medications automatically.
        if features.recovery {
            try? await dataSource.requestMedicationPerObjectAuthorization()
        }

        // An observer can fire during registration. Reserve the first full import before
        // installing the observers so their short refresh cannot displace it.
        try await reserveRead()
        defer { finishSync() }
        try await installObservers()
        return await performSync(dailyLookbackDays: Self.defaultInitialBackfillDays,
                                 preferBackgroundWebhook: false, now: Date())
    }

    /// Restore this phone's setup independently of the availability of iCloud snapshots.
    /// An anchor records an earlier sync, not permission to read any particular sample.
    @discardableResult
    public func resumeObserversIfConnected(onSync: (@Sendable (SyncRunOutcome) async -> Void)? = nil) async -> HealthSetup {
        observerDidSync = onSync
        guard dataSource.isHealthDataAvailable() else { return .unavailable }
        let setup: HealthSetup
        do {
            let features = try selection(containerStore.loadConfig())
            guard features.usesHealthSummary else { return .unavailable }
            let request = try await dataSource.readRequestStatus()
            try checkSelection(features)
            switch request {
            case .unnecessary: setup = .reviewed
            case .shouldRequest:
                let prior = try anchorStore.loadAnchorData(forKey: features.workoutAnchor) != nil
                setup = prior ? .reviewChanges : .firstRequest
            default: setup = .unavailable
            }
        } catch {
            return Self.isDatabaseInaccessibleError(error) || error as? HealthSyncError == .databaseInaccessible ? .locked : .unavailable
        }
        if setup == .reviewed || setup == .reviewChanges {
            try? await installObservers()
        }
        return setup
    }

    private func installObservers() async throws {
        backgroundDeliveryEnabled = try await dataSource.enableBackgroundObservers { [weak self] in
            await self?.observedChange()
        }
    }

    // One follow-up read covers every arrival during the previous pass. The caller
    // acknowledges only the batch whose read has finished, even on a locked phone.
    private func observedChange() async {
        await withCheckedContinuation { completion in
            pendingObservers.append(completion)
            if !isSyncing { startObserverBatch() }
        }
    }

    private func startObserverBatch() {
        isSyncing = true
        Task {
            let batch = pendingObservers
            pendingObservers.removeAll()
            let outcome = await performSync(dailyLookbackDays: Self.defaultIncrementalBackgroundDays,
                                            preferBackgroundWebhook: true, now: Date())
            // Deliver observer notification BEFORE resuming HKObserverQuery completion handlers so iOS
            // keeps the background wake alive until post-sync enrichment/UI work completes, even if coalesced.
            if let observerDidSync {
                await observerDidSync(outcome)
            }
            for observer in batch { observer.resume() }
            finishSync()
        }
    }

    private func reserveRead() async throws {
        while isSyncing {
            await withCheckedContinuation { waitingConnections.append($0) }
        }
        try Task.checkCancellation()
        isSyncing = true
    }

    private func finishSync() {
        if !pendingObservers.isEmpty {
            startObserverBatch()
            return
        }
        isSyncing = false
        let waiting = waitingConnections
        waitingConnections.removeAll()
        for connection in waiting { connection.resume() }
    }

    public func requestMedicationPerObjectAuthorization() async throws {
        guard try selection(containerStore.loadConfig()).recovery else { return }
        guard dataSource.isHealthDataAvailable() else {
            throw HealthSyncError.healthKitUnavailable
        }
        try await dataSource.requestMedicationPerObjectAuthorization()
    }

    public func retryIfNeededOnUnlock(dailyLookbackDays: Int? = nil) async -> SyncRunOutcome? {
        guard pendingUnlockRetry else { return nil }
        return await syncNow(dailyLookbackDays: dailyLookbackDays, preferBackgroundWebhook: false)
    }

    public func syncNow(
        dailyLookbackDays: Int? = nil,
        preferBackgroundWebhook: Bool = false,
        now: Date = Date()
    ) async -> SyncRunOutcome {
        guard !isSyncing else {
            return SyncRunOutcome(
                status: (try? containerStore.loadSyncStatus()) ?? SyncStatusRecord(),
                syncedWorkouts: [],
                syncedDailySummaries: [],
                deferredUntilUnlock: pendingUnlockRetry
            )
        }
        isSyncing = true
        defer { finishSync() }
        return await performSync(dailyLookbackDays: dailyLookbackDays,
                                 preferBackgroundWebhook: preferBackgroundWebhook, now: now)
    }

    /// Wipes the rebuildable Health cache and anchors, then performs a clean backfill from Apple Health
    /// without replaying historical `.workoutSynced` / `.dailyUpdated` webhooks.
    public func rebuildHealthCache(now: Date = Date()) async -> SyncRunOutcome {
        do {
            try await reserveRead()
        } catch {
            return SyncRunOutcome(
                status: (try? containerStore.loadSyncStatus()) ?? SyncStatusRecord(),
                syncedWorkouts: [],
                syncedDailySummaries: [],
                deferredUntilUnlock: pendingUnlockRetry
            )
        }
        defer { finishSync() }
        let features = selection(try? containerStore.loadConfig())
        guard features.usesHealthSummary, dataSource.isHealthDataAvailable() else {
            return SyncRunOutcome(
                status: (try? containerStore.loadSyncStatus()) ?? SyncStatusRecord(),
                syncedWorkouts: [],
                syncedDailySummaries: [],
                deferredUntilUnlock: false
            )
        }
        try? anchorStore.clearAnchor(forKey: Self.workoutAnchorKey)
        try? anchorStore.clearAnchor(forKey: features.workoutAnchor)
        try? containerStore.clearLocalHealthCache()
        return await performSync(dailyLookbackDays: Self.defaultInitialBackfillDays,
                                 preferBackgroundWebhook: false,
                                 suppressHistoricalSyncWebhooks: true,
                                 now: now)
    }

    // Only fill gaps on a cold launch. A partial read must never replace populated days
    // or erase the body archive. Full sync owns deletions, workout anchors and webhooks.
    public func recoverDailyReadings() async throws {
        try await reserveRead()
        defer { finishSync() }
        let config = try containerStore.loadConfig()
        let features = selection(config)
        guard features.readsDailyHistory else { return }
        let history = try await dataSource.fetchDailyHistory(
            days: Self.defaultIncrementalForegroundDays, referenceDate: Date(),
            bodyOutlierDiscovery: features.recovery && config?.bodyOutlierDiscovery == true
        )
        try checkSelection(features)
        for day in history.summaries where day.scoped(to: features).hasReadings {
            let previous = try containerStore.loadDailySummaries(days: 1, exactDay: day.day).first
            if previous?.scoped(to: features).hasReadings != true {
                try containerStore.saveDailySummary(day.scoped(to: features, preserving: previous))
            }
        }
    }

    private func importWorkouts(features: BallastFeatures, now: Date) async throws -> (added: [WorkoutDeltaRecord], deleted: [UUID]) {
        guard features.training || features.recovery else { return ([], []) }
        let key = features.workoutAnchor
        let batch = try await dataSource.fetchWorkoutDeltas(anchorData: anchorStore.loadAnchorData(forKey: key))
        try checkSelection(features)
        let deletedIDs = Set(batch.deletedExternalIDs)
        let workouts = batch.workouts.filter { workout in
            !workout.matchesDeletionIDs(deletedIDs) &&
            (features.recovery || features.includes(workout))
        }
        for workout in workouts {
            try checkSelection(features)
            try containerStore.saveWorkout(workout)
        }
        for workout in workouts {
            try checkSelection(features)
            // The dispatcher applies the opt-in date and deduplicates replays by execution UUID.
            // A later failure reading daily data must never strand a finish behind the anchor.
            if let webhookDispatcher,
               let finish = WorkoutFinish(workout),
               features.allows(finish) {
                guard await webhookDispatcher.receive(finish, now: now) else {
                    throw WebhookError.transportFailure("Could not save workout automations. Retry sync after checking storage.")
                }
            }
        }
        let removedExternalIDs: [UUID]
        if !deletedIDs.isEmpty {
            try checkSelection(features)
            // INVARIANT: Propagate Apple Health deletions to cache AND calendar links before advancing the anchor.
            removedExternalIDs = try containerStore.deleteWorkouts(matchingIDs: deletedIDs)
            let reconcileIDs = deletedIDs.union(removedExternalIDs)
            if let inboxProcessor, !reconcileIDs.isEmpty {
                try await inboxProcessor.handleDeletedWorkouts(reconcileIDs, now: now)
            }
        } else {
            removedExternalIDs = []
        }
        try checkSelection(features)
        if let next = batch.nextAnchorData {
            // INVARIANT: Commit the anchor only after every workout delta and deletion is atomically applied.
            try anchorStore.saveAnchorData(next, forKey: key)
        }
        if features.training && workouts.contains(where: { $0.trainingPlanID != nil }) {
            // A secondary phone still owns its local Health anchor.
            _ = try? await inboxProcessor?.processInbox(now: now)
        }
        return (workouts, removedExternalIDs)
    }

    private func importDaily(features: BallastFeatures, config: BallastConfig?, days: Int?,
                             background: Bool, now: Date) async throws -> [DailyHealthSummary] {
        guard features.readsDailyHistory else { return [] }
        let lookback: Int
        if let days {
            lookback = max(1, days)
        } else if background {
            lookback = Self.defaultIncrementalBackgroundDays
        } else {
            // Decode up to the backfill threshold directly so orphaned marker-less legacy sample dailies
            // can never silently skip the initial 60-day Apple Health backfill.
            let count = (try? containerStore.loadDailySummaries(days: Self.backfillThresholdDays, exactDay: nil).count) ?? 0
            lookback = count < Self.backfillThresholdDays ? Self.defaultInitialBackfillDays : Self.defaultIncrementalForegroundDays
        }

        let history = try await dataSource.fetchDailyHistory(
            days: lookback, referenceDate: now, bodyOutlierDiscovery: features.recovery && config?.bodyOutlierDiscovery == true
        )
        try checkSelection(features)
        var fresh = [DailyHealthSummary]()
        for day in history.summaries {
            try checkSelection(features)
            let current = day.scoped(to: features)
            let prior = features.recovery && features.nutrition != .off ? nil
                : try containerStore.loadDailySummaries(days: 1, exactDay: day.day).first
            guard features.recovery || current.hasReadings || prior?.nutrition != nil else { continue }
            try containerStore.saveDailySummary(day.scoped(to: features, preserving: prior))
            fresh.append(current)
        }
        // An authorized, empty body read replaces a deleted archive. A skipped read leaves it alone.
        if features.recovery, let body = history.bodyTrends { try containerStore.saveBodyTrends(body) }
        return fresh
    }

    private func performSync(
        dailyLookbackDays: Int?,
        preferBackgroundWebhook: Bool,
        suppressHistoricalSyncWebhooks: Bool = false,
        now: Date
    ) async -> SyncRunOutcome {
        let existingStatus = (try? containerStore.loadSyncStatus()) ?? SyncStatusRecord()
        do {
            let config = try containerStore.loadConfig()
            let features = selection(config)
            guard features.usesHealthSummary else {
                pendingUnlockRetry = false
                return SyncRunOutcome(status: existingStatus, syncedWorkouts: [], syncedDailySummaries: [], deferredUntilUnlock: false)
            }
            // Watch plans can still be reconciled while HealthKit is locked.
            if features.training { _ = try? await inboxProcessor?.processInbox(now: now) }
            try checkSelection(features)
            guard dataSource.isHealthDataAvailable() else { throw HealthSyncError.healthKitUnavailable }
            let workoutDelta = try await importWorkouts(features: features, now: now)
            let workouts = workoutDelta.added
            let deletedWorkouts = workoutDelta.deleted
            try checkSelection(features)
            let dailySummaries = try await importDaily(features: features, config: config, days: dailyLookbackDays,
                                                       background: preferBackgroundWebhook, now: now)
            var telemetryMetadata: HealthKitTelemetryMetadata?
            if features.recovery {
                do {
                    if let meds = try await dataSource.fetchMedications(doseLookbackDays: 30, referenceDate: now) {
                        try checkSelection(features)
                        try containerStore.saveMedicationsSnapshot(meds)
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch let syncErr as HealthSyncError where syncErr == .databaseInaccessible {
                    throw syncErr
                } catch {
                    if Self.isDatabaseInaccessibleError(error) { throw HealthSyncError.databaseInaccessible }
                    throw error
                }
                telemetryMetadata = await dataSource.fetchTelemetryMetadata(referenceDate: now)
            }
            try checkSelection(features)
            pendingUnlockRetry = false

            if let webhookDispatcher, !suppressHistoricalSyncWebhooks {
                _ = await webhookDispatcher.flushQueue(now: now, preferBackground: preferBackgroundWebhook)
                for workout in workouts {
                    try checkSelection(features)
                    let event = WebhookEventPayload(event: .workoutSynced, timestamp: now, workout: workout)
                    _ = await webhookDispatcher.dispatch(event, preferBackground: preferBackgroundWebhook, now: now)
                }
                try checkSelection(features)
                if let latestDay = dailySummaries.first {
                    let event = WebhookEventPayload(event: .dailyUpdated, timestamp: now, dailySummary: latestDay)
                    _ = await webhookDispatcher.dispatch(event, preferBackground: preferBackgroundWebhook, now: now)
                }
            }

            let status = buildStatus(
                previous: existingStatus,
                startedAt: now,
                completedAt: Date(),
                successAt: Date(),
                error: nil,
                wasDatabaseInaccessible: false,
                telemetryMetadata: telemetryMetadata
            )
            try? containerStore.saveSyncStatus(status)
            return SyncRunOutcome(
                status: status,
                syncedWorkouts: workouts,
                deletedWorkoutIDs: deletedWorkouts,
                syncedDailySummaries: dailySummaries,
                deferredUntilUnlock: false
            )
        } catch is CancellationError {
            return SyncRunOutcome(status: existingStatus, syncedWorkouts: [], syncedDailySummaries: [], deferredUntilUnlock: false)
        } catch let syncErr as HealthSyncError where syncErr == .databaseInaccessible {
            pendingUnlockRetry = true
            let status = buildStatus(
                previous: existingStatus,
                startedAt: now,
                completedAt: Date(),
                successAt: existingStatus.lastSuccessAt,
                error: syncErr.localizedDescription,
                wasDatabaseInaccessible: true
            )
            try? containerStore.saveSyncStatus(status)
            return SyncRunOutcome(status: status, syncedWorkouts: [], syncedDailySummaries: [], deferredUntilUnlock: true)
        } catch {
            let isLocked = Self.isDatabaseInaccessibleError(error)
            if isLocked {
                pendingUnlockRetry = true
            }
            let status = buildStatus(
                previous: existingStatus,
                startedAt: now,
                completedAt: Date(),
                successAt: existingStatus.lastSuccessAt,
                error: isLocked ? HealthSyncError.databaseInaccessible.localizedDescription : error.localizedDescription,
                wasDatabaseInaccessible: isLocked
            )
            try? containerStore.saveSyncStatus(status)
            return SyncRunOutcome(status: status, syncedWorkouts: [], syncedDailySummaries: [], deferredUntilUnlock: isLocked)
        }
    }

    public static func isDatabaseInaccessibleError(_ error: Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == HKErrorDomain && nsError.code == HKError.Code.errorDatabaseInaccessible.rawValue
    }

    private func buildStatus(
        previous: SyncStatusRecord,
        startedAt: Date,
        completedAt: Date,
        successAt: Date?,
        error: String?,
        wasDatabaseInaccessible: Bool,
        telemetryMetadata: HealthKitTelemetryMetadata? = nil
    ) -> SyncStatusRecord {
        let workoutsCount = (try? containerStore.countWorkouts())
            ?? previous.workoutsSyncedCount
        let dailyCount = (try? containerStore.countDailySummaries())
            ?? previous.dailyDaysSyncedCount
        let router = BallastCommandRouter(store: containerStore)
        let scheduledCount = (try? router.trainingCalendar().entries.filter { $0.delivery == .scheduled }.count) ?? previous.scheduledPlansCount
        let pendingCount = (try? router.trainingRequests().count) ?? previous.pendingInboxPlansCount

        return SyncStatusRecord(
            lastSyncStartedAt: startedAt,
            lastSyncCompletedAt: completedAt,
            lastSuccessAt: successAt,
            lastError: error,
            wasDatabaseInaccessible: wasDatabaseInaccessible,
            workoutsSyncedCount: workoutsCount,
            dailyDaysSyncedCount: dailyCount,
            scheduledPlansCount: scheduledCount,
            pendingInboxPlansCount: pendingCount,
            backgroundDeliveryEnabled: backgroundDeliveryEnabled,
            cloudKitSubscriptionActive: cloudKitSubscriptionActive,
            deviceName: deviceName,
            earliestAuthorizedSampleDate: telemetryMetadata?.earliestAuthorizedSampleDate ?? previous.earliestAuthorizedSampleDate,
            limitedAccessTruncatedDays: telemetryMetadata?.limitedAccessTruncatedDays ?? previous.limitedAccessTruncatedDays
        )
    }
}

// MARK: - Live Apple HealthKit Data Source (iOS)

public final class LiveHealthKitDataSource: HealthKitDataSource, @unchecked Sendable {
    private let store: HKHealthStore
    private let lock = NSLock()
    private var observerQueries: [HKObserverQuery] = []
    private var observerGeneration = UUID()
    private var selection = BallastFeatures(recovery: false, strength: false, running: false)
    private var features: BallastFeatures { lock.withLock { selection } }
    public var configuredFeatures: BallastFeatures? { features }

    private func stopObservers(selecting next: BallastFeatures? = nil) -> (UUID, BallastFeatures) {
        let (generation, selected, previous) = lock.withLock {
            if let next { selection = next }
            observerGeneration = UUID()
            defer { observerQueries.removeAll() }
            return (observerGeneration, selection, observerQueries)
        }
        for query in previous { store.stop(query) }
        return (generation, selected)
    }

    private func isCurrent(_ generation: UUID) -> Bool {
        lock.withLock { observerGeneration == generation }
    }

    public func configure(features next: BallastFeatures) async {
        let (generation, _) = stopObservers(selecting: next)
        #if os(iOS)
        // HealthKit background subscriptions survive termination, even with no live observer.
        guard isHealthDataAvailable() else { return }
        let allowed = BallastHealthKitPermissions.readTypes(for: next)
        for (type, _) in BallastHealthKitPermissions.observedSampleTypes() where !allowed.contains(type) {
            guard isCurrent(generation) else { return }
            try? await store.disableBackgroundDelivery(for: type)
        }
        #endif
    }

    public init(store: HKHealthStore = HKHealthStore()) {
        self.store = store
    }

    public func isHealthDataAvailable() -> Bool {
        HKHealthStore.isHealthDataAvailable()
    }

    public func readRequestStatus() async throws -> HKAuthorizationRequestStatus {
        let read = BallastHealthKitPermissions.readTypes(for: features)
        guard !read.isEmpty else { return .unknown }
        return try await store.statusForAuthorizationRequest(toShare: [], read: read)
    }

    public func requestReadAuthorization() async throws {
        guard HKHealthStore.isHealthDataAvailable() else {
            throw HealthSyncError.healthKitUnavailable
        }
        let read = BallastHealthKitPermissions.readTypes(for: features)
        guard !read.isEmpty else { return }
        try await store.requestAuthorization(toShare: [], read: read)
    }

    /// Replace the visible history on each read, including an empty result after deletion.
    /// INVARIANT: No prompt, daily cache, iCloud mirror or webhook for these readings.
    public func fetchHeartRateRecovery(since start: Date, through end: Date = Date()) async throws -> [HeartRateRecoveryReading] {
        let selected = features
        guard selected.training || selected.recovery, start < end else { return [] }
        guard isHealthDataAvailable(), let type = HealthMetricKind.heartRateRecovery.quantityType else {
            throw HealthSyncError.healthKitUnavailable
        }
        try Task.checkCancellation()
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: type, predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.startDate, order: .forward)]
        )
        let samples = try await descriptor.result(for: store)
        try Task.checkCancellation()
        guard features == selected else { throw CancellationError() }
        return HeartRateRecoveryReading.snapshot(samples)
    }

    /// One device-local snapshot for Today and Train. HealthKit combines overlapping sources.
    /// INVARIANT: Never prompt, persist or export these dashboard reads.
    public func fetchStepHistory(through now: Date = .now, timeZone: TimeZone = .current) async throws -> StepHistory {
        let selected = features
        guard selected.training || selected.recovery else { return StepHistory(now: now, timeZone: timeZone) }
        guard isHealthDataAvailable(), let type = HealthMetricKind.steps.quantityType else {
            throw HealthSyncError.healthKitUnavailable
        }
        try Task.checkCancellation()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let today = calendar.startOfDay(for: now)
        guard let start = calendar.date(byAdding: .day, value: 1 - StepHistory.capacity, to: today) else {
            throw HealthSyncError.queryFailed("Couldn’t determine the step history range.")
        }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: now)
        let query = HKStatisticsCollectionQueryDescriptor(
            predicate: .quantitySample(type: type, predicate: predicate),
            options: .cumulativeSum,
            anchorDate: today,
            intervalComponents: DateComponents(day: 1)
        )
        let collection = try await query.result(for: store)
        try Task.checkCancellation()
        guard features == selected else { throw CancellationError() }
        var totals = [Date: Int]()
        for bucket in collection.statistics() {
            guard let value = bucket.sumQuantity()?.doubleValue(for: .count()), value >= 0,
                  let steps = Int(exactly: value.rounded()) else { continue }
            totals[bucket.startDate] = steps
        }
        return StepHistory(now: now, dailyTotals: totals, timeZone: timeZone)
    }

    public func requestMedicationPerObjectAuthorization() async throws {
        guard features.recovery else { return }
        guard HKHealthStore.isHealthDataAvailable() else {
            throw HealthSyncError.healthKitUnavailable
        }
        guard #available(iOS 26.0, macOS 26.0, watchOS 26.0, *) else { return }
        #if !os(watchOS)
        try await store.requestPerObjectReadAuthorization(
            for: BallastHealthKitPermissions.perObjectMedicationType(),
            predicate: nil
        )
        #endif
    }

    public func enableBackgroundObservers(onChange: @escaping @Sendable () async -> Void) async throws -> Bool {
        guard HKHealthStore.isHealthDataAvailable() else {
            throw HealthSyncError.healthKitUnavailable
        }

        let (generation, selected) = stopObservers()
        var enabledAny = false
        let allowed = BallastHealthKitPermissions.readTypes(for: selected)
        for (sampleType, frequency) in BallastHealthKitPermissions.observedSampleTypes() where allowed.contains(sampleType) {
            let predicate = sampleType == HKObjectType.workoutType() ? selected.workoutPredicate : nil
            let query = HKObserverQuery(sampleType: sampleType, predicate: predicate) { [weak self] _, completionHandler, error in
                guard let self, error == nil else { completionHandler(); return }
                // HealthKit supplies an escaping, unannotated block. Only this task owns it.
                nonisolated(unsafe) let finish = completionHandler
                Task {
                    if isCurrent(generation) { await onChange() }
                    finish()
                }
            }
            let started = lock.withLock {
                guard observerGeneration == generation else { return false }
                observerQueries.append(query)
                store.execute(query)
                return true
            }
            guard started else { return false }

            #if os(iOS)
            do {
                try await store.enableBackgroundDelivery(for: sampleType, frequency: frequency)
                guard isCurrent(generation) else {
                    if !BallastHealthKitPermissions.readTypes(for: features).contains(sampleType) {
                        try? await store.disableBackgroundDelivery(for: sampleType)
                    }
                    return false
                }
                enabledAny = true
            } catch {
                // Keep observer active in foreground even if one type declines background delivery.
            }
            #endif
        }
        return enabledAny
    }

    public func fetchWorkoutDeltas(anchorData: Data?) async throws -> WorkoutDeltaBatch {
        guard HKHealthStore.isHealthDataAvailable() else {
            throw HealthSyncError.healthKitUnavailable
        }

        let selected = features
        guard selected.training || selected.recovery else { return WorkoutDeltaBatch(workouts: [], nextAnchorData: anchorData) }
        let startingAnchor: HKQueryAnchor?
        if let anchorData {
            startingAnchor = try NSKeyedUnarchiver.unarchivedObject(ofClass: HKQueryAnchor.self, from: anchorData)
        } else {
            startingAnchor = nil
        }

        let (workouts, deleted, nextAnchor) = try await executeAnchoredWorkoutQuery(anchor: startingAnchor, predicate: selected.workoutPredicate)
        guard features == selected else { throw CancellationError() }
        let effortOverrides = await queryMostRelevantWorkoutEfforts(for: workouts)
        var records: [WorkoutDeltaRecord] = []
        for workout in workouts {
            try Task.checkCancellation()
            guard features == selected else { throw CancellationError() }
            let planID = (try? await workout.workoutPlan?.id) ?? WatchRunPlan.planID(in: workout)
            records.append(mapWorkout(workout, features: selected, effortOverride: effortOverrides[workout.uuid], trainingPlanID: planID))
        }
        let archivedAnchor = try NSKeyedArchiver.archivedData(withRootObject: nextAnchor, requiringSecureCoding: true)
        var deletedIDs = Set<UUID>()
        for item in deleted {
            deletedIDs.insert(item.uuid)
            if let rawExt = item.metadata?[HKMetadataKeyExternalUUID] as? String,
               let parsedExt = UUID(uuidString: rawExt) {
                deletedIDs.insert(parsedExt)
            }
        }
        return WorkoutDeltaBatch(
            workouts: records,
            deletedExternalIDs: deletedIDs.sorted { $0.uuidString < $1.uuidString },
            nextAnchorData: archivedAnchor
        )
    }

    private static func isMedicationAuthRevokedOrUndetermined(_ error: Error) -> Bool {
        let nsError = error as NSError
        guard nsError.domain == HKErrorDomain else { return false }
        return nsError.code == HKError.errorAuthorizationDenied.rawValue ||
            nsError.code == HKError.errorAuthorizationNotDetermined.rawValue
    }

    public func fetchMedications(doseLookbackDays: Int, referenceDate: Date) async throws -> MedicationsSnapshot? {
        guard HKHealthStore.isHealthDataAvailable() else { return nil }
        guard #available(iOS 26.0, macOS 26.0, watchOS 26.0, *) else { return nil }

        guard features.recovery else { return nil }
        let annotated: [HKUserAnnotatedMedication]
        do {
            let annotatedDescriptor = HKUserAnnotatedMedicationQueryDescriptor()
            annotated = try await annotatedDescriptor.result(for: store)
        } catch {
            if Self.isMedicationAuthRevokedOrUndetermined(error) {
                return MedicationsSnapshot(updatedAt: referenceDate, medications: [], recentDoses: [])
            }
            if HealthDeltaSyncEngine.isDatabaseInaccessibleError(error) {
                throw HealthSyncError.databaseInaccessible
            }
            throw error
        }
        var nameByConcept: [HKHealthConceptIdentifier: String] = [:]
        let medRecords: [MedicationRecord] = annotated.map { item in
            let display = item.medication.displayText
            let label = (item.nickname?.isEmpty == false) ? item.nickname! : display
            nameByConcept[item.medication.identifier] = label
            let codes = item.medication.relatedCodings.map { "\($0.system):\($0.code)" }.sorted()
            return MedicationRecord(
                displayName: display,
                nickname: item.nickname,
                generalForm: item.medication.generalForm.rawValue,
                isArchived: item.isArchived,
                hasSchedule: item.hasSchedule,
                clinicalCodes: codes
            )
        }
        if medRecords.isEmpty {
            return MedicationsSnapshot(updatedAt: referenceDate, medications: [], recentDoses: [])
        }

        let startWindow = Calendar.current.date(byAdding: .day, value: -max(1, doseLookbackDays), to: referenceDate)
            ?? referenceDate.addingTimeInterval(-30 * 86400)
        let predicate = HKQuery.predicateForSamples(withStart: startWindow, end: referenceDate, options: .strictStartDate)
        let doseDescriptor = HKSampleQueryDescriptor(
            predicates: [.sample(type: HKObjectType.medicationDoseEventType(), predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)],
            limit: 250
        )
        let rawDoses: [HKMedicationDoseEvent]
        do {
            rawDoses = (try await doseDescriptor.result(for: store)).compactMap { $0 as? HKMedicationDoseEvent }
        } catch {
            if Self.isMedicationAuthRevokedOrUndetermined(error) {
                rawDoses = []
            } else if HealthDeltaSyncEngine.isDatabaseInaccessibleError(error) {
                throw HealthSyncError.databaseInaccessible
            } else {
                throw error
            }
        }
        let doseRecords: [MedicationDoseRecord] = rawDoses.compactMap { dose in
            guard let medName = nameByConcept[dose.medicationConceptIdentifier] else { return nil }
            return MedicationDoseRecord(
                medicationName: medName,
                loggedAt: dose.startDate,
                scheduledAt: dose.scheduledDate,
                scheduleType: dose.scheduleType == .schedule ? "scheduled" : "as_needed",
                status: Self.medicationDoseStatusName(dose.logStatus),
                doseQuantity: dose.doseQuantity,
                scheduledDoseQuantity: dose.scheduledDoseQuantity,
                unit: dose.unit.unitString
            )
        }

        return MedicationsSnapshot(
            updatedAt: referenceDate,
            medications: medRecords,
            recentDoses: doseRecords
        )
    }

    public func fetchTelemetryMetadata(referenceDate: Date) async -> HealthKitTelemetryMetadata {
        guard HKHealthStore.isHealthDataAvailable() else { return HealthKitTelemetryMetadata() }

        guard features.recovery else { return HealthKitTelemetryMetadata() }
        var earliestCap: Date?
        var truncatedDays: Int?

        if #available(iOS 27.0, macOS 27.0, watchOS 27.0, *) {
            var coreTypes: Set<HKObjectType> = [HKObjectType.workoutType()]
            if let sleep = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) { coreTypes.insert(sleep) }
            if let rhr = HealthMetricKind.restingHeartRate.quantityType { coreTypes.insert(rhr) }
            if let sdnn = HealthMetricKind.hrv.quantityType { coreTypes.insert(sdnn) }
            if let rmssd = HKQuantityType.quantityType(forIdentifier: .heartRateVariabilityRMSSD) { coreTypes.insert(rmssd) }

            if let earliestMap = try? await store.earliestAuthorizedSampleDate(for: coreTypes) {
                let fiveYearsAgo = referenceDate.addingTimeInterval(-5 * 365 * 86400)
                let restrictiveDates = earliestMap.values.filter { $0 > fiveYearsAgo && $0 <= referenceDate }
                if let latestBound = restrictiveDates.max() {
                    let availableDays = max(0, Int(referenceDate.timeIntervalSince(latestBound) / 86400.0))
                    if availableDays < HealthDeltaSyncEngine.defaultInitialBackfillDays {
                        earliestCap = latestBound
                        truncatedDays = availableDays
                    }
                }
            }
        }

        return HealthKitTelemetryMetadata(
            earliestAuthorizedSampleDate: earliestCap,
            limitedAccessTruncatedDays: truncatedDays
        )
    }

    @available(iOS 26.0, macOS 26.0, watchOS 26.0, *)
    private static func medicationDoseStatusName(_ status: HKMedicationDoseEvent.LogStatus) -> String {
        switch status {
        case .taken: return "taken"
        case .skipped: return "skipped"
        case .snoozed: return "snoozed"
        case .notInteracted: return "not_interacted"
        case .notificationNotSent: return "notification_not_sent"
        case .notLogged: return "not_logged"
        @unknown default: return "unknown"
        }
    }

    public func fetchDailyHistory(days: Int, referenceDate: Date, bodyOutlierDiscovery: Bool) async throws -> DailyHealthBatch {
        guard HKHealthStore.isHealthDataAvailable() else {
            throw HealthSyncError.healthKitUnavailable
        }

        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: referenceDate)
        let startWindow = calendar.date(byAdding: .day, value: -(max(1, days) - 1), to: todayStart) ?? todayStart
        let endWindow = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? referenceDate

        let selected = features
        guard selected.recovery else {
            var summaries: [DailyHealthSummary] = []
            if selected.readsDailyHistory {
                for offset in 0..<max(1, days) {
                    try Task.checkCancellation()
                    guard features == selected else { throw CancellationError() }
                    guard let start = calendar.date(byAdding: .day, value: -offset, to: todayStart),
                          let end = calendar.date(byAdding: .day, value: 1, to: start) else { continue }
                    let food = try await queryNutrition(mode: selected.nutrition, start: start, end: end)
                    summaries.append(DailyHealthSummary(day: BulkheadHealthCodec.dayString(from: start),
                                                        updatedAt: referenceDate, nutrition: food))
                }
            }
            return DailyHealthBatch(summaries: summaries)
        }

        // The body filter needs the entire authorized archive, even on a three-day observer wake.
        async let weights = queryBodySamples(.weight)
        async let fats = queryBodySamples(.bodyFatPercentage)
        async let bmis = queryBodySamples(.bmi)
        async let leans = queryBodySamples(.leanBodyMass)
        async let waists = queryBodySamples(.waistCircumference)
        let body = try await BodyArchiveRead(
            weights: weights, fats: fats, bmis: bmis, leans: leans, waists: waists, calendar: calendar,
            dailyStart: startWindow, generatedAt: referenceDate, enabled: bodyOutlierDiscovery
        )

        guard features == selected else { throw CancellationError() }
        let sleepByNight = (try? await querySleepByNight(from: startWindow.addingTimeInterval(-12 * 3600), to: endWindow)) ?? [:]
        let menstrualDays = (try? await queryMenstrualFlowDays(from: startWindow.addingTimeInterval(-21 * 86400), to: endWindow)) ?? []

        var summaries: [DailyHealthSummary] = []
        for offset in 0..<max(1, days) {
            try Task.checkCancellation()
            guard features == selected else { throw CancellationError() }
            guard let dayStart = calendar.date(byAdding: .day, value: -offset, to: todayStart),
                  let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) else {
                continue
            }
            let dayKey = BulkheadHealthCodec.dayString(from: dayStart)
            let nightSleep = sleepByNight[dayKey]
            let sleepWindow: (bedtime: Date, wakeTime: Date)? = {
                guard let bed = nightSleep?.bedtime, let wake = nightSleep?.wakeTime, wake > bed else { return nil }
                return (bed, wake)
            }()

            // Only query beat-to-beat heartbeat series for recent 14 days to keep 60-day backfill fast.
            let shouldComputeRMSSD = offset < 14
            async let nocturnalHRV = queryNocturnalHRV(
                dayStart: dayStart,
                dayEnd: dayEnd,
                sleepWindow: sleepWindow,
                includeHeartbeatSeriesRMSSD: shouldComputeRMSSD
            )
            async let rhr = queryDiscreteAverage(.restingHeartRate, start: dayStart, end: dayEnd)
            async let vo2 = queryLatestSample(.vo2max, start: dayStart, end: dayEnd)
            async let resp = queryDiscreteAverage(.respiratoryRate, start: dayStart, end: dayEnd)
            async let spo2 = queryDiscreteAverage(.spo2, start: dayStart, end: dayEnd)
            async let temp = queryLatestSample(.wristTemperature, start: dayStart, end: dayEnd)
            async let daytimeHR = queryDaytimeNonSleepHeartRate(dayStart: dayStart, dayEnd: dayEnd, sleepWindow: sleepWindow)
            async let breathingDisturbance = querySleepingBreathingDisturbances(start: dayStart, end: dayEnd)
            async let hypertensionEvent = queryHypertensionEvent(start: dayStart, end: dayEnd)

            async let steps = queryCumulativeSum(.steps, start: dayStart, end: dayEnd)
            async let activeKcal = queryCumulativeSum(.activeEnergy, start: dayStart, end: dayEnd)
            async let basalKcal = queryCumulativeSum(.basalEnergy, start: dayStart, end: dayEnd)
            async let exerciseMin = queryCumulativeSum(.exerciseTime, start: dayStart, end: dayEnd)
            async let distanceM = queryCumulativeSum(.distance, start: dayStart, end: dayEnd)

            async let nutrition = queryNutrition(mode: selected.nutrition, start: dayStart, end: dayEnd)

            let hrvSelection = await nocturnalHRV
            let cycleHint = Self.inferCyclePhaseHint(forDayStart: dayStart, menstrualDayStarts: menstrualDays, calendar: calendar)
            let breathing = await breathingDisturbance
            let enrichedSleep = nightSleep?.withBreathingDisturbances(
                value: breathing?.value,
                elevated: breathing?.elevated
            )

            let recovery = RecoverySummary(
                hrvSDNNMs: hrvSelection.sdnnMs,
                hrvRMSSDMs: hrvSelection.rmssdMs,
                hrvSampleContext: hrvSelection.context,
                restingHeartRateBPM: await rhr,
                vo2Max: await vo2,
                respiratoryRateBPM: await resp,
                oxygenSaturationPercent: (await spo2).map { $0 * 100.0 },
                wristTemperatureCelsius: await temp,
                daytimeAverageHeartRateBPM: await daytimeHR,
                cyclePhaseHint: cycleHint,
                hypertensionEventDetected: await hypertensionEvent ? true : nil
            )

            let activity = DailyActivitySummary(
                steps: await steps,
                activeEnergyKcal: await activeKcal,
                basalEnergyKcal: await basalKcal,
                exerciseMinutes: await exerciseMin,
                distanceMeters: await distanceM,
                standHours: nil
            )

            let summary = DailyHealthSummary(
                day: dayKey,
                updatedAt: referenceDate,
                sleep: enrichedSleep,
                recovery: recovery.isEmpty ? nil : recovery,
                activity: activity.isEmpty ? nil : activity,
                bodyComposition: body.measured(on: dayStart),
                nutrition: try await nutrition
            )
            summaries.append(summary)
        }

        return DailyHealthBatch(summaries: summaries, bodyTrends: body.trends)
    }

    // MARK: - Anchored Workout Extraction (HKWorkout.workoutActivities + Events + Running Dynamics)

    private func executeAnchoredWorkoutQuery(
        anchor: HKQueryAnchor?, predicate: NSPredicate?
    ) async throws -> ([HKWorkout], [HKDeletedObject], HKQueryAnchor) {
        try await withCheckedThrowingContinuation { continuation in
            let query = HKAnchoredObjectQuery(
                type: HKObjectType.workoutType(),
                predicate: predicate,
                anchor: anchor,
                limit: HKObjectQueryNoLimit
            ) { _, samples, deletedObjects, newAnchor, error in
                if let error {
                    if HealthDeltaSyncEngine.isDatabaseInaccessibleError(error) {
                        continuation.resume(throwing: HealthSyncError.databaseInaccessible)
                    } else {
                        continuation.resume(throwing: HealthSyncError.queryFailed(error.localizedDescription))
                    }
                    return
                }
                let workouts = (samples as? [HKWorkout]) ?? []
                let deleted = deletedObjects ?? []
                continuation.resume(returning: (workouts, deleted, newAnchor ?? HKQueryAnchor(fromValue: 0)))
            }
            store.execute(query)
        }
    }

    private func queryMostRelevantWorkoutEfforts(
        for workouts: [HKWorkout]
    ) async -> [UUID: (score: Double, source: String)] {
        guard !workouts.isEmpty else { return [:] }
        let workoutIDs = Set(workouts.map(\.uuid))
        let predicate = HKQuery.predicateForObjects(with: workoutIDs)
        let descriptor = HKWorkoutEffortRelationshipQueryDescriptor(
            predicate: predicate,
            anchor: nil,
            option: .mostRelevant
        )
        guard let result = try? await descriptor.result(for: store) else { return [:] }

        let userEffortType = HealthMetricKind.workoutEffortScore.quantityType
        let estEffortType = HealthMetricKind.estimatedWorkoutEffortScore.quantityType
        var map: [UUID: (score: Double, source: String)] = [:]

        for rel in result.relationships where rel.activity == nil {
            let quantitySamples = (rel.samples ?? []).compactMap { $0 as? HKQuantitySample }
            if let userEffortType,
               let userSample = quantitySamples.first(where: { $0.quantityType == userEffortType }) {
                map[rel.workout.uuid] = (userSample.quantity.doubleValue(for: .appleEffortScore()), "user_rated")
            } else if let estEffortType,
                      let estSample = quantitySamples.first(where: { $0.quantityType == estEffortType }) {
                map[rel.workout.uuid] = (estSample.quantity.doubleValue(for: .appleEffortScore()), "estimated")
            }
        }
        return map
    }

    private func mapWorkout(
        _ workout: HKWorkout,
        features: BallastFeatures,
        effortOverride: (score: Double, source: String)? = nil,
        trainingPlanID: UUID? = nil
    ) -> WorkoutDeltaRecord {
        let metadata = workout.metadata ?? [:]
        let externalUUID: UUID
        if let rawExt = metadata[HKMetadataKeyExternalUUID] as? String, let parsed = UUID(uuidString: rawExt) {
            externalUUID = parsed
        } else {
            externalUUID = workout.uuid
        }

        let brandName = metadata[HKMetadataKeyWorkoutBrandName] as? String
        let isIndoor = (metadata[HKMetadataKeyIndoorWorkout] as? NSNumber)?.boolValue
        let isCoached = (metadata[HKMetadataKeyCoachedWorkout] as? NSNumber)?.boolValue
        let syncIdentifier = metadata[HKMetadataKeySyncIdentifier] as? String
        let syncVersion = (metadata[HKMetadataKeySyncVersion] as? NSNumber)?.intValue

        let hrType = HealthMetricKind.heartRate.quantityType
        let energyType = HealthMetricKind.activeEnergy.quantityType
        let readsDistance = features.recovery || features.running
        let distanceType = readsDistance ? HealthActivityTypeMapper.distanceQuantityType(for: workout.workoutActivityType) : nil
        let speedType = features.running ? HealthMetricKind.runningSpeed.quantityType : nil
        let powerType = features.running ? HealthMetricKind.runningPower.quantityType : nil
        let strideType = features.running ? HealthMetricKind.runningStrideLength.quantityType : nil
        let gctType = features.running ? HealthMetricKind.runningGroundContact.quantityType : nil
        let voType = features.running ? HealthMetricKind.runningVerticalOscillation.quantityType : nil
        let effortType = HealthMetricKind.workoutEffortScore.quantityType
        let estEffortType = HealthMetricKind.estimatedWorkoutEffortScore.quantityType

        let avgHR = hrType.flatMap { workout.statistics(for: $0)?.averageQuantity()?.doubleValue(for: HealthMetricKind.heartRate.unit) }
        let activeEnergy = energyType.flatMap { workout.statistics(for: $0)?.sumQuantity()?.doubleValue(for: .kilocalorie()) }
        let distanceMeters = distanceType.flatMap { workout.statistics(for: $0)?.sumQuantity()?.doubleValue(for: .meter()) }
        let runningPower = powerType.flatMap { workout.statistics(for: $0)?.averageQuantity()?.doubleValue(for: .watt()) }
        let runningSpeed = speedType.flatMap { workout.statistics(for: $0)?.averageQuantity()?.doubleValue(for: HealthMetricKind.runningSpeed.unit) }
        let strideLength = strideType.flatMap { workout.statistics(for: $0)?.averageQuantity()?.doubleValue(for: .meter()) }
        let groundContact = gctType.flatMap { workout.statistics(for: $0)?.averageQuantity()?.doubleValue(for: HealthMetricKind.runningGroundContact.unit) }
        let vertOsc = voType.flatMap { workout.statistics(for: $0)?.averageQuantity()?.doubleValue(for: HealthMetricKind.runningVerticalOscillation.unit) }
        let effort: Double?
        let effortSource: String?
        if let effortOverride {
            effort = effortOverride.score
            effortSource = effortOverride.source
        } else if let statUser = effortType.flatMap({ workout.statistics(for: $0)?.averageQuantity()?.doubleValue(for: .appleEffortScore()) }) {
            effort = statUser
            effortSource = "statistics"
        } else if let statEst = estEffortType.flatMap({ workout.statistics(for: $0)?.averageQuantity()?.doubleValue(for: .appleEffortScore()) }) {
            effort = statEst
            effortSource = "estimated"
        } else {
            effort = nil
            effortSource = nil
        }

        // iOS 27 native Workout HR Zones (zero extra HR sample queries).
        var heartRateZones: [WorkoutHeartRateZoneDuration] = []
        if #available(iOS 27.0, macOS 27.0, watchOS 27.0, *),
           let hrType,
           let group = workout.zoneGroup(for: hrType),
           !group.zoneDurations.isEmpty {
            let hrUnit = HealthMetricKind.heartRate.unit
            let minIndex = group.zoneDurations.map(\.zone.index).min() ?? 0
            let indexOffset = minIndex == 0 ? 1 : 0
            heartRateZones = group.zoneDurations
                .sorted { $0.zone.index < $1.zone.index }
                .map { zd in
                    WorkoutHeartRateZoneDuration(
                        zoneIndex: zd.zone.index + indexOffset,
                        lowerBoundBPM: zd.zone.minimum?.doubleValue(for: hrUnit),
                        upperBoundBPM: zd.zone.maximum?.doubleValue(for: hrUnit),
                        durationSeconds: zd.duration
                    )
                }
        }

        // Extract true per-lap / per-interval workoutActivities splits.
        let segments: [WorkoutSegmentRecord] = workout.workoutActivities.map { activity in
            let segType = activity.workoutConfiguration.activityType
            let segDistType = readsDistance ? HealthActivityTypeMapper.distanceQuantityType(for: segType) : nil
            let segDistance = segDistType.flatMap { activity.statistics(for: $0)?.sumQuantity()?.doubleValue(for: .meter()) }
            let segEnergy = energyType.flatMap { activity.statistics(for: $0)?.sumQuantity()?.doubleValue(for: .kilocalorie()) }
            let segHR = hrType.flatMap { activity.statistics(for: $0)?.averageQuantity()?.doubleValue(for: HealthMetricKind.heartRate.unit) }
            let segSpeed = speedType.flatMap { activity.statistics(for: $0)?.averageQuantity()?.doubleValue(for: HealthMetricKind.runningSpeed.unit) }
            let segPower = powerType.flatMap { activity.statistics(for: $0)?.averageQuantity()?.doubleValue(for: .watt()) }

            return WorkoutSegmentRecord(
                activityType: HealthActivityTypeMapper.canonicalName(for: segType),
                start: activity.startDate,
                end: activity.endDate ?? activity.startDate.addingTimeInterval(activity.duration),
                durationSeconds: activity.duration,
                distanceMeters: segDistance,
                activeEnergyKcal: segEnergy,
                averageHeartRateBPM: segHR,
                runningSpeedMetersPerSecond: segSpeed,
                runningPowerWatts: segPower
            )
        }

        let events: [WorkoutEventRecord] = (workout.workoutEvents ?? []).map { event in
            WorkoutEventRecord(
                kind: HealthActivityTypeMapper.workoutEventName(for: event.type),
                start: event.dateInterval.start,
                end: event.dateInterval.end,
                metadataSummary: event.metadata?.keys.sorted().joined(separator: ",")
            )
        }

        let cyclingPower = HKQuantityType.quantityType(forIdentifier: .cyclingPower)
            .flatMap { workout.statistics(for: $0)?.averageQuantity()?.doubleValue(for: .watt()) }
        let cyclingSpeed = HKQuantityType.quantityType(forIdentifier: .cyclingSpeed)
            .flatMap { workout.statistics(for: $0)?.averageQuantity()?.doubleValue(for: HKUnit.meter().unitDivided(by: .second())) }
        let cyclingCadence = HKQuantityType.quantityType(forIdentifier: .cyclingCadence)
            .flatMap { workout.statistics(for: $0)?.averageQuantity()?.doubleValue(for: HKUnit.count().unitDivided(by: .minute())) }
        let swimmingStrokes = HKQuantityType.quantityType(forIdentifier: .swimmingStrokeCount)
            .flatMap { workout.statistics(for: $0)?.sumQuantity()?.doubleValue(for: .count()) }
        let elevationAscended = (metadata[HKMetadataKeyElevationAscended] as? HKQuantity)?.doubleValue(for: .meter())

        return WorkoutDeltaRecord(
            externalUUID: externalUUID,
            healthKitUUID: workout.uuid,
            activityType: HealthActivityTypeMapper.canonicalName(for: workout.workoutActivityType),
            brandName: brandName,
            isIndoor: isIndoor,
            isCoached: isCoached,
            syncIdentifier: syncIdentifier,
            syncVersion: syncVersion,
            start: workout.startDate,
            end: workout.endDate,
            durationSeconds: workout.duration,
            distanceMeters: distanceMeters,
            activeEnergyKcal: activeEnergy,
            averageHeartRateBPM: avgHR,
            effortScore: effort,
            effortSource: effortSource,
            heartRateZones: heartRateZones,
            runningPowerAvgWatts: runningPower,
            runningSpeedAvgMetersPerSecond: runningSpeed,
            runningStrideLengthMeters: strideLength,
            runningGroundContactTimeMs: groundContact,
            runningVerticalOscillationCm: vertOsc,
            cyclingPowerAvgWatts: cyclingPower,
            cyclingSpeedAvgMetersPerSecond: cyclingSpeed,
            cyclingCadenceRPM: cyclingCadence,
            swimmingStrokeCount: swimmingStrokes,
            elevationAscendedMeters: elevationAscended,
            sourceName: workout.sourceRevision.source.name,
            segments: segments,
            events: events,
            trainingPlanID: trainingPlanID
        )
    }

    // MARK: - Daily Metric Query Helpers

    private func queryNutrition(mode: BallastFeatures.Nutrition, start: Date, end: Date) async throws -> NutritionSummary? {
        guard mode != .off else { return nil }
        return try await withThrowingTaskGroup(of: (HealthMetricKind, [String: Double]).self) { group in
            for metric in BallastHealthKitPermissions.dietaryMetrics {
                group.addTask { [self] in
                    guard features.nutrition == mode else { throw CancellationError() }
                    guard let type = metric.quantityType else { return (metric, [:]) }
                    let window = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
                    let predicate = mode == .points ? NSCompoundPredicate(andPredicateWithSubpredicates: [
                        window, HKQuery.predicateForObjects(from: HKSource.default())
                    ]) : window
                    let query = HKStatisticsQueryDescriptor(predicate: .quantitySample(type: type, predicate: predicate),
                                                            options: [.cumulativeSum, .separateBySource])
                    var totals = [String: Double]()
                    do {
                        if let stats = try await query.result(for: store) {
                            for source in stats.sources ?? [] {
                                totals[source.bundleIdentifier] = stats.sumQuantity(for: source)?.doubleValue(for: metric.unit)
                            }
                        }
                    } catch let error as HKError where error.code == .errorNoData { }
                    return (metric, totals)
                }
            }
            var writers = [String: [HealthMetricKind: Double]]()
            for try await (metric, totals) in group {
                for (id, value) in totals { writers[id, default: [:]][metric] = value }
            }
            return NutritionSummary.select(writers: writers, local: HKSource.default().bundleIdentifier, mode: mode)
        }
    }

    private func queryCumulativeSum(_ metric: HealthMetricKind, start: Date, end: Date) async -> Double? {
        guard let qt = metric.quantityType else { return nil }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        let descriptor = HKStatisticsQueryDescriptor(
            predicate: .quantitySample(type: qt, predicate: predicate),
            options: .cumulativeSum
        )
        guard let stats = try? await descriptor.result(for: store) else { return nil }
        return stats.sumQuantity()?.doubleValue(for: metric.unit)
    }

    private func queryDiscreteAverage(_ metric: HealthMetricKind, start: Date, end: Date) async -> Double? {
        guard let qt = metric.quantityType else { return nil }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        let descriptor = HKStatisticsQueryDescriptor(
            predicate: .quantitySample(type: qt, predicate: predicate),
            options: .discreteAverage
        )
        guard let stats = try? await descriptor.result(for: store) else { return nil }
        return stats.averageQuantity()?.doubleValue(for: metric.unit)
    }

    private func queryBodySamples(_ metric: HealthMetricKind) async throws -> [NormalizedBodySample] {
        guard let type = metric.quantityType else { throw HealthSyncError.healthKitUnavailable }
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: type, predicate: nil)], sortDescriptors: [], limit: nil
        )
        let samples = try await descriptor.result(for: store)
        let unit = metric.unit
        let scale = metric == .bodyFatPercentage ? 100.0 : 1.0
        return try samples.map { sample in
            try Task.checkCancellation()
            let source = sample.sourceRevision.source
            return NormalizedBodySample(
                uuid: sample.uuid, startDate: sample.startDate,
                value: sample.quantity.doubleValue(for: unit) * scale,
                sourceName: source.name, sourceBundleID: source.bundleIdentifier,
                externalUUID: sample.metadata?[HKMetadataKeyExternalUUID] as? String
            )
        }
    }

    private func queryLatestSample(_ metric: HealthMetricKind, start: Date, end: Date) async -> Double? {
        guard let qt = metric.quantityType else { return nil }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: qt, predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)],
            limit: 1
        )
        guard let sample = try? await descriptor.result(for: store).first else { return nil }
        return sample.quantity.doubleValue(for: metric.unit)
    }

    private func queryNocturnalHRV(
        dayStart: Date,
        dayEnd: Date,
        sleepWindow: (bedtime: Date, wakeTime: Date)?,
        includeHeartbeatSeriesRMSSD: Bool
    ) async -> NocturnalHRVSelection {
        let queryStart = min(dayStart, sleepWindow?.bedtime ?? dayStart)

        // 1. Primary (iOS 27 / watchOS 27+): Native HKQuantityTypeIdentifierHeartRateVariabilityRMSSD.
        var nativeRMSSDReadings: [TimedHRVReading] = []
        if #available(iOS 27.0, macOS 27.0, watchOS 27.0, *),
           let rmssdType = HKQuantityType.quantityType(forIdentifier: .heartRateVariabilityRMSSD) {
            let predicate = HKQuery.predicateForSamples(withStart: queryStart, end: dayEnd, options: .strictStartDate)
            let descriptor = HKSampleQueryDescriptor(
                predicates: [.quantitySample(type: rmssdType, predicate: predicate)],
                sortDescriptors: [SortDescriptor(\.startDate, order: .forward)],
                limit: 200
            )
            if let samples = try? await descriptor.result(for: store) {
                nativeRMSSDReadings = samples.map {
                    TimedHRVReading(date: $0.startDate, valueMs: $0.quantity.doubleValue(for: .secondUnit(with: .milli)))
                }
            }
        }

        // 2. Always query SDNN as fallback baseline series.
        var sdnnReadings: [TimedHRVReading] = []
        if let hrvType = HealthMetricKind.hrv.quantityType {
            let predicate = HKQuery.predicateForSamples(withStart: queryStart, end: dayEnd, options: .strictStartDate)
            let descriptor = HKSampleQueryDescriptor(
                predicates: [.quantitySample(type: hrvType, predicate: predicate)],
                sortDescriptors: [SortDescriptor(\.startDate, order: .forward)],
                limit: 200
            )
            if let samples = try? await descriptor.result(for: store) {
                sdnnReadings = samples.map {
                    TimedHRVReading(date: $0.startDate, valueMs: $0.quantity.doubleValue(for: HealthMetricKind.hrv.unit))
                }
            }
        }

        // 3. Fallback A (pre-watchOS 27): Walk HKHeartbeatSeries only when native RMSSD has no samples.
        var rmssds: [Double] = []
        if includeHeartbeatSeriesRMSSD && nativeRMSSDReadings.isEmpty {
            let windowStart = sleepWindow?.bedtime ?? dayStart
            let windowEnd = sleepWindow?.wakeTime ?? dayStart.addingTimeInterval(8 * 3600)
            let predicate = HKQuery.predicateForSamples(withStart: windowStart, end: windowEnd, options: .strictStartDate)
            let seriesDescriptor = HKSampleQueryDescriptor(
                predicates: [.heartbeatSeries(predicate)],
                sortDescriptors: [SortDescriptor(\.startDate, order: .forward)],
                limit: 16
            )
            if let seriesSamples = try? await seriesDescriptor.result(for: store) {
                for sample in seriesSamples {
                    let hbDescriptor = HKHeartbeatSeriesQueryDescriptor(sample)
                    var marks: [HeartbeatMark] = []
                    do {
                        for try await beat in hbDescriptor.results(for: store) {
                            marks.append(HeartbeatMark(
                                timeIntervalSinceStart: beat.timeIntervalSinceStart,
                                precededByGap: beat.precededByGap
                            ))
                        }
                    } catch {
                        continue
                    }
                    if let rmssd = NocturnalHRVCalculator.computeRMSSD(beats: marks) {
                        rmssds.append(rmssd)
                    }
                }
            }
        }

        return NocturnalHRVCalculator.selectNocturnalHRV(
            dayStart: dayStart,
            sleepWindow: sleepWindow,
            nativeRMSSDSamples: nativeRMSSDReadings,
            sleepSeriesRMSSDs: rmssds,
            sdnnSamples: sdnnReadings
        )
    }

    private func querySleepingBreathingDisturbances(
        start: Date,
        end: Date
    ) async -> (value: Double, elevated: Bool)? {
        guard let qt = HealthMetricKind.sleepingBreathingDisturbances.quantityType else { return nil }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: qt, predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)],
            limit: 1
        )
        guard let sample = try? await descriptor.result(for: store).first else { return nil }
        let val = sample.quantity.doubleValue(for: HealthMetricKind.sleepingBreathingDisturbances.unit)
        let classification = HKAppleSleepingBreathingDisturbancesClassification(classifying: sample.quantity)
        return (val, classification == .elevated)
    }

    private func queryHypertensionEvent(start: Date, end: Date) async -> Bool {
        guard #available(iOS 26.2, macOS 26.2, watchOS 26.2, *),
              let htnType = HKCategoryType.categoryType(forIdentifier: .hypertensionEvent) else {
            return false
        }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.categorySample(type: htnType, predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)],
            limit: 1
        )
        return ((try? await descriptor.result(for: store).isEmpty) == false)
    }

    private func queryDaytimeNonSleepHeartRate(
        dayStart: Date,
        dayEnd: Date,
        sleepWindow: (bedtime: Date, wakeTime: Date)?
    ) async -> Double? {
        let start = max(dayStart, sleepWindow?.wakeTime ?? dayStart.addingTimeInterval(7 * 3600))
        guard start < dayEnd else { return nil }
        return await queryDiscreteAverage(.heartRate, start: start, end: dayEnd)
    }

    private func queryMenstrualFlowDays(from start: Date, to end: Date) async throws -> [Date] {
        guard let menstrualType = HKCategoryType.categoryType(forIdentifier: .menstrualFlow) else {
            return []
        }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.categorySample(type: menstrualType, predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.startDate, order: .forward)],
            limit: 200
        )
        let samples = try await descriptor.result(for: store)
        let calendar = Calendar.current
        return Array(Set(samples.map { calendar.startOfDay(for: $0.startDate) })).sorted()
    }

    public static func inferCyclePhaseHint(
        forDayStart dayStart: Date,
        menstrualDayStarts: [Date],
        calendar: Calendar = .current
    ) -> String? {
        guard !menstrualDayStarts.isEmpty else { return nil }
        let sorted = Array(Set(menstrualDayStarts.map { calendar.startOfDay(for: $0) })).sorted()
        let target = calendar.startOfDay(for: dayStart)
        if sorted.contains(target) {
            return "menstrual"
        }
        // Group consecutive flow days (<= 2 day gap) into episodes and measure from the episode's Day 1 onset.
        let prior = sorted.filter { $0 <= target }
        guard !prior.isEmpty else { return nil }
        var episodeOnset = prior[0]
        for idx in 1..<prior.count {
            let gap = calendar.dateComponents([.day], from: prior[idx - 1], to: prior[idx]).day ?? 99
            if gap > 2 {
                episodeOnset = prior[idx]
            }
        }
        guard let daysSinceOnset = calendar.dateComponents([.day], from: episodeOnset, to: target).day else {
            return nil
        }
        if daysSinceOnset >= 14 && daysSinceOnset <= 28 {
            return "luteal"
        }
        if daysSinceOnset > 0 && daysSinceOnset < 14 {
            return "follicular"
        }
        return nil
    }

    private func querySleepByNight(from start: Date, to end: Date) async throws -> [String: SleepSummary] {
        guard let sleepType = HKCategoryType.categoryType(forIdentifier: .sleepAnalysis) else {
            return [:]
        }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.categorySample(type: sleepType, predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.startDate, order: .forward)],
            limit: 12000
        )
        let samples = try await descriptor.result(for: store)

        let rawIntervals: [RawSleepInterval] = samples.compactMap { sample in
            guard let stage = SleepStageKind(rawValue: HealthActivityTypeMapper.sleepStageName(for: sample.value)) else {
                return nil
            }
            return RawSleepInterval(
                start: sample.startDate,
                end: sample.endDate,
                stage: stage,
                sourceName: sample.sourceRevision.source.name,
                sourceBundleID: sample.sourceRevision.source.bundleIdentifier
            )
        }

        return SleepIntervalDeduplicator.aggregateByWakeDay(rawIntervals)
    }
}
#endif
