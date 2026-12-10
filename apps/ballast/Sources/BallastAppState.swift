// BallastAppState — Scoped MainActor observable state coordinating BallastCommandRouter,
// BallastAIService, HealthDeltaSyncEngine, WorkoutKit, DietaryInboxProcessor, and Webhooks.
// INVARIANT: All heavy HealthKit, NSFileCoordinator, AI, and network work executes off-main;
// raw webhook secrets stay exclusively in KeychainStore and are never mirrored into UserDefaults.
// WHY: Keeps UI updates at 120Hz with zero secret leakage and deterministic background/unlock handoffs.

import Foundation
import Observation
import UIKit
import WorkoutKit
import BulkheadCore
import BulkheadHealth

@MainActor
@Observable
final class BallastAppState {
    private static let webhookConfigDefaultsKey = "ballast.webhook.config.v1"

    // Navigation & Scoped State
    var selectedTab: BallastTab = .cockpit
    var config: BallastConfig = BallastConfig()
    var showOnboarding = false

    // Cockpit, Trends, Journal & Bounded AI Telemetry
    var cockpit: BallastCockpitSnapshot?
    var recoveryExplanation: RecoveryExplanation?
    var trendsReport: BallastTrendsReport?
    var journalEntries: [JournalEntry] = []
    var journalImpacts: [JournalTagImpact] = []
    var morningBrief: BallastMorningBrief?
    var aiAvailability: BallastAIAvailabilityReport = BallastAIService.availabilityReport()

    var syncStatus: SyncStatusRecord = SyncStatusRecord()
    var recentWorkouts: [WorkoutDeltaRecord] = []
    var latestDailySummary: DailyHealthSummary?
    var isSyncing = false
    var syncFeedbackTick = 0
    var statusMessage: String?

    // Sibling vessel presence (read-only URL scheme detection)
    var isTareInstalled = false
    var isGramInstalled = false

    // Container & CloudKit diagnostics
    let containerURL: URL
    let isICloudContainer: Bool
    var cloudKitResult: CloudKitPushResult = CloudKitPushResult(state: .disabled, detail: "Checking iCloud...")
    var watchAuthState: WatchSchedulerAuthState = .notDetermined

    // Watch plans
    var inboxPlans: [PlannedWatchWorkout] = []
    var scheduledWatchPlans: [ScheduledWatchPlanSummary] = []

    // Webhook settings (non-secret fields only)
    var webhookEnabled = false
    var webhookURLText = ""
    var webhookAuthMode: WebhookAuthMode = .bearerAndHMAC
    var hasStoredWebhookSecret = false
    var pendingWebhookCount = 0
    var lastPingMessage: String?
    var lastPingSucceeded: Bool?
    var isPinging = false

    // Backing services
    private let containerStore: CoordinatedContainerFileStore
    private let commandRouter: BallastCommandRouter
    private let aiService = BallastAIService()
    private let anchorStore: FileAnchorStore
    private let keychain: SecurityKeychainStore
    private let webhookDispatcher: WebhookDispatcher
    private let watchScheduler: LiveWorkoutKitScheduler
    private let inboxProcessor: WorkoutInboxProcessor
    private let dietaryProcessor: DietaryInboxProcessor
    private let cloudKitCoordinator: LiveCloudKitPushCoordinator
    private let syncEngine: HealthDeltaSyncEngine

    private var didBootstrap = false
    private var trendsWindowDays: Int = 30

    init() {
        let bundleID = Bundle.main.bundleIdentifier ?? "studio.bulkhead.dev.ballast"
        let ubiquityID = "iCloud.\(bundleID)"
        let resolved = CoordinatedContainerFileStore.resolveDefaultContainerURL(
            ubiquityContainerIdentifier: ubiquityID
        )
        self.containerURL = resolved.url
        self.isICloudContainer = resolved.isICloudBacked
        self.containerStore = CoordinatedContainerFileStore(rootURL: resolved.url)

        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let localDir = appSupport.appendingPathComponent("BallastLocalState", isDirectory: true)
        self.anchorStore = FileAnchorStore(directoryURL: localDir.appendingPathComponent("anchors", isDirectory: true))
        self.keychain = SecurityKeychainStore(service: bundleID)

        let savedConfig = Self.loadWebhookConfiguration()
        self.webhookEnabled = savedConfig.isEnabled
        self.webhookURLText = savedConfig.endpointURL?.absoluteString ?? ""
        self.webhookAuthMode = savedConfig.authMode
        self.hasStoredWebhookSecret = keychain.hasValue(forAccount: WebhookConfiguration.secretKeychainAccount)

        self.webhookDispatcher = WebhookDispatcher(
            configuration: savedConfig,
            keychain: keychain,
            transport: URLSessionWebhookTransport(backgroundIdentifier: "\(bundleID).webhook.bg"),
            queueFileURL: localDir.appendingPathComponent("webhook-queue.json")
        )
        self.watchScheduler = LiveWorkoutKitScheduler()
        self.inboxProcessor = WorkoutInboxProcessor(store: containerStore, scheduler: watchScheduler)
        self.dietaryProcessor = DietaryInboxProcessor(store: containerStore, writer: LiveDietaryHealthKitWriter())
        self.cloudKitCoordinator = LiveCloudKitPushCoordinator(containerIdentifier: ubiquityID)
        self.commandRouter = BallastCommandRouter(store: containerStore, cloudKitNudge: cloudKitCoordinator)
        self.syncEngine = HealthDeltaSyncEngine(
            dataSource: LiveHealthKitDataSource(),
            containerStore: containerStore,
            anchorStore: anchorStore,
            webhookDispatcher: webhookDispatcher,
            inboxProcessor: inboxProcessor,
            deviceName: UIDevice.current.name
        )
    }

    func bootstrap() async {
        guard !didBootstrap else { return }
        didBootstrap = true
        refreshSiblingDetection()
        aiAvailability = BallastAIService.availabilityReport()
        await refreshLocalSnapshot()
        watchAuthState = await watchScheduler.authorizationState()
        cloudKitResult = await cloudKitCoordinator.ensurePrivateSubscription()
        await syncEngine.setCloudKitSubscriptionActive(cloudKitResult.state == .active)
        scheduledWatchPlans = await watchScheduler.scheduledPlans()
        pendingWebhookCount = await webhookDispatcher.pendingDeliveries().count
    }

    func onBecomeActive() async {
        refreshSiblingDetection()
        aiAvailability = BallastAIService.availabilityReport()
        await refreshLocalSnapshot()
        if let outcome = await syncEngine.retryIfNeededOnUnlock() {
            syncStatus = outcome.status
        } else {
            _ = try? await inboxProcessor.processInbox()
        }
        _ = try? await dietaryProcessor.processInbox(gramInstalled: isGramInstalled)
        await refreshLocalSnapshot()
        scheduledWatchPlans = await watchScheduler.scheduledPlans()
        pendingWebhookCount = await webhookDispatcher.pendingDeliveries().count
    }

    func onProtectedDataAvailable() async {
        guard let outcome = await syncEngine.retryIfNeededOnUnlock() else { return }
        syncStatus = outcome.status
        await refreshLocalSnapshot()
    }

    func performBackgroundRefresh() async {
        _ = await syncEngine.syncNow(dailyLookbackDays: nil, preferBackgroundWebhook: true)
        await refreshLocalSnapshot()
    }

    func handleRemoteNotification(userInfo: [AnyHashable: Any]) async -> Bool {
        guard cloudKitCoordinator.isBallastPlanNotification(userInfo: userInfo) else {
            return false
        }
        _ = try? await inboxProcessor.processInbox()
        await refreshLocalSnapshot()
        scheduledWatchPlans = await watchScheduler.scheduledPlans()
        return true
    }

    func handleDeepLink(_ url: URL) async {
        let parsed = BallastTab.fromDeepLink(url)
        if let tab = parsed.tab {
            if tab == .journal && !config.scopes.journal {
                selectedTab = .cockpit
            } else {
                selectedTab = tab
            }
        }
        if parsed.triggerSync {
            await syncNow()
        }
    }

    // MARK: - User Actions

    func authorizeHealthKit() async {
        do {
            let enabled = try await syncEngine.requestAuthorizationAndStartObservers()
            statusMessage = enabled ? "HealthKit background delivery active" : "HealthKit authorized"
            await syncNow()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func authorizeMedicationsContext() async {
        do {
            try await syncEngine.requestMedicationPerObjectAuthorization()
            statusMessage = "Medications context updated"
            await syncNow()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func syncNow() async {
        guard !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }

        let outcome = await syncEngine.syncNow(dailyLookbackDays: nil, preferBackgroundWebhook: false)
        _ = try? await dietaryProcessor.processInbox(gramInstalled: isGramInstalled)
        syncStatus = outcome.status
        syncFeedbackTick += 1
        if outcome.deferredUntilUnlock {
            statusMessage = "iPhone locked — queued retry on unlock"
        } else if let err = outcome.status.lastError {
            statusMessage = err
        } else {
            statusMessage = "Synced \(outcome.syncedWorkouts.count) new workouts · \(outcome.syncedDailySummaries.count) days"
        }
        await refreshLocalSnapshot()
        scheduledWatchPlans = await watchScheduler.scheduledPlans()
        pendingWebhookCount = await webhookDispatcher.pendingDeliveries().count
    }

    func updateConfig(_ patch: BallastConfigPatch) async {
        do {
            let updated = try commandRouter.updateConfig(patch)
            config = updated
            if !updated.scopes.journal && selectedTab == .journal {
                selectedTab = .cockpit
            }
            await refreshLocalSnapshot()
            statusMessage = "Ballast configuration saved"
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func reloadTrends(days: Int) async {
        trendsWindowDays = max(7, days)
        let router = commandRouter
        let report = await Task.detached(priority: .userInitiated) {
            try? router.trends(days: days)
        }.value
        trendsReport = report
    }

    func logJournalQuickInput(_ text: String) async {
        let parsed = await aiService.parseJournalTags(from: text, mode: config.aiMode)
        guard !parsed.tags.isEmpty else {
            statusMessage = "No habit tags recognized"
            return
        }
        do {
            let day = cockpit?.day ?? BulkheadHealthCodec.dayString(from: Date())
            _ = try commandRouter.logJournalEntry(day: day, tags: parsed.tags, note: parsed.note, mergeExisting: true)
            await refreshLocalSnapshot()
            statusMessage = "Logged \(parsed.tags.map(\.tag).joined(separator: ", "))"
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func toggleJournalTag(_ tag: String) async {
        let canonical = JournalTagEntry.canonicalTag(tag)
        let day = cockpit?.day ?? BulkheadHealthCodec.dayString(from: Date())
        let existing = (try? containerStore.loadJournalEntries(days: nil, exactDay: day).first)
        var currentTags = existing?.tags ?? []
        if currentTags.contains(where: { $0.tag == canonical }) {
            currentTags.removeAll { $0.tag == canonical }
        } else {
            currentTags.append(JournalTagEntry(tag: canonical, source: "manual"))
        }
        do {
            let updated = JournalEntry(
                day: day,
                tags: currentTags.sorted { $0.tag < $1.tag },
                note: existing?.note,
                updatedAt: Date()
            )
            try containerStore.saveJournalEntry(updated)
            await refreshLocalSnapshot()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func askBoundedQuestion(_ question: String) async -> BallastEphemeralAnswer {
        await aiService.askBoundedQuestion(question, router: commandRouter, mode: config.aiMode)
    }

    func openSiblingVessel(_ scheme: String) {
        guard let url = URL(string: "\(scheme)://") else { return }
        UIApplication.shared.open(url)
    }

    /// Populates a realistic 35-day local sample dataset (sleep, nocturnal RMSSD/SDNN, workouts with laps,
    /// Tare weight, Gram nutrition, and paired Journal impacts) for Simulator inspection & onboarding trials.
    func seedDemoHistory() async {
        let store = containerStore
        let now = Date()
        await Task.detached(priority: .userInitiated) {
            let calendar = Calendar.current
            let todayStart = calendar.startOfDay(for: now)
            let alcoholOffsets: Set<Int> = [4, 10, 16, 22, 28]
            let saunaOffsets: Set<Int> = [2, 6, 12, 18, 25]

            for offset in stride(from: 34, through: 0, by: -1) {
                guard let dayStart = calendar.date(byAdding: .day, value: -offset, to: todayStart) else { continue }
                let dayStr = BulkheadHealthCodec.dayString(from: dayStart)
                let afterAlcohol = alcoholOffsets.contains(offset + 1)
                let afterSauna = saunaOffsets.contains(offset + 1)

                let bed = dayStart.addingTimeInterval(-35 * 60 + Double((offset % 3) * 12 * 60))
                let totalSleep = afterAlcohol ? 6.3 : (afterSauna ? 8.1 : 7.5 + Double((offset % 4) - 1) * 0.2)
                let deep = (totalSleep * (afterAlcohol ? 0.14 : 0.22) * 100).rounded() / 100
                let rem = (totalSleep * (afterAlcohol ? 0.17 : 0.24) * 100).rounded() / 100
                let core = max(0, ((totalSleep - deep - rem) * 100).rounded() / 100)
                let wake = bed.addingTimeInterval((totalSleep + 0.25) * 3600)

                let rmssd = afterAlcohol ? 38.0 : (afterSauna ? 68.0 : (offset == 0 ? 71.0 : 58.0 + Double((offset % 5) - 2) * 3.0))
                let sdnn = rmssd + 7.0
                let rhr = afterAlcohol ? 58.0 : (offset == 0 ? 48.0 : 52.0 + Double(offset % 3))
                let resp = afterAlcohol ? 15.1 : 13.8 + Double(offset % 2) * 0.2
                let temp = 36.40 + Double((offset % 3) - 1) * 0.05

                let summary = DailyHealthSummary(
                    day: dayStr,
                    updatedAt: wake,
                    sleep: SleepSummary(
                        totalHours: (totalSleep * 100).rounded() / 100,
                        deepHours: deep,
                        remHours: rem,
                        coreHours: core,
                        awakeHours: 0.25,
                        inBedHours: ((totalSleep + 0.25) * 100).rounded() / 100,
                        bedtime: bed,
                        wakeTime: wake,
                        efficiencyPercent: 96.4,
                        sourceCount: 1,
                        asleepEpochIntervals: [SleepEpochInterval(start: bed, end: wake)]
                    ),
                    recovery: RecoverySummary(
                        hrvSDNNMs: sdnn,
                        hrvRMSSDMs: rmssd,
                        hrvSampleContext: "native_sleep_rmssd",
                        restingHeartRateBPM: rhr,
                        vo2Max: 50.2 + Double(34 - offset) * 0.03,
                        respiratoryRateBPM: resp,
                        oxygenSaturationPercent: 98.2,
                        wristTemperatureCelsius: temp,
                        daytimeAverageHeartRateBPM: offset == 0 ? 69.0 : 72.0
                    ),
                    activity: DailyActivitySummary(
                        steps: offset == 0 ? 11_420 : 9_200 + Double(offset % 4) * 900,
                        activeEnergyKcal: offset == 0 ? 780 : 580 + Double(offset % 3) * 110,
                        exerciseMinutes: offset == 0 ? 52 : 40 + Double(offset % 3) * 15
                    ),
                    bodyComposition: BodyCompositionSummary(
                        weightKg: 75.8 - Double(34 - offset) * 0.02,
                        bodyFatPercent: 14.9 - Double(34 - offset) * 0.01,
                        measuredAt: wake.addingTimeInterval(900),
                        sourceName: "Tare"
                    ),
                    nutrition: NutritionSummary(
                        energyKcal: 2_320,
                        proteinGrams: 176,
                        carbohydratesGrams: 235,
                        fatGrams: 72
                    )
                )
                try? store.saveDailySummary(summary)

                if alcoholOffsets.contains(offset) {
                    try? store.saveGramSiblingContext(GramSiblingDailyContext(day: dayStr, alcoholPoints: 2.0, mealCount: 3))
                }
                if saunaOffsets.contains(offset) {
                    try? store.saveJournalEntry(JournalEntry(
                        day: dayStr,
                        tags: [JournalTagEntry(tag: "sauna", source: "manual"), JournalTagEntry(tag: "magnesium", source: "manual")],
                        note: "20m sauna + electrolytes",
                        updatedAt: wake.addingTimeInterval(11 * 3600)
                    ))
                }

                // Seed realistic recurring cardio + strength sessions across the 35-day window
                // using deterministic UUIDs so repeated taps remain strictly idempotent.
                if offset > 0 && offset != 5 && offset % 3 == 0 {
                    let isRide = offset % 6 == 0
                    let start = dayStart.addingTimeInterval(7.25 * 3600)
                    let duration: TimeInterval = isRide ? 3_300 : 2_100
                    let stableID = UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", 1000 + offset)) ?? UUID()
                    let workout = WorkoutDeltaRecord(
                        externalUUID: stableID,
                        activityType: isRide ? "cycling" : "running",
                        brandName: isRide ? "Zone 2 Ride" : "Aerobic 6K",
                        isIndoor: false,
                        start: start,
                        end: start.addingTimeInterval(duration),
                        durationSeconds: duration,
                        distanceMeters: isRide ? 24_500 : 6_200,
                        activeEnergyKcal: isRide ? 640 : 495,
                        averageHeartRateBPM: isRide ? 142 : 152,
                        effortScore: isRide ? 6 : 7,
                        effortSource: "user_rated",
                        heartRateZones: isRide
                            ? [
                                WorkoutHeartRateZoneDuration(zoneIndex: 1, lowerBoundBPM: 100, upperBoundBPM: 125, durationSeconds: 420),
                                WorkoutHeartRateZoneDuration(zoneIndex: 2, lowerBoundBPM: 125, upperBoundBPM: 145, durationSeconds: 2_340),
                                WorkoutHeartRateZoneDuration(zoneIndex: 3, lowerBoundBPM: 145, upperBoundBPM: 162, durationSeconds: 540)
                            ]
                            : [
                                WorkoutHeartRateZoneDuration(zoneIndex: 2, lowerBoundBPM: 125, upperBoundBPM: 145, durationSeconds: 660),
                                WorkoutHeartRateZoneDuration(zoneIndex: 3, lowerBoundBPM: 145, upperBoundBPM: 162, durationSeconds: 1_080),
                                WorkoutHeartRateZoneDuration(zoneIndex: 4, lowerBoundBPM: 162, upperBoundBPM: 176, durationSeconds: 360)
                            ],
                        runningPowerAvgWatts: isRide ? nil : 286,
                        sourceName: "Apple Watch"
                    )
                    try? store.saveWorkout(workout)
                }
            }

            // Add today's threshold workout with laps + a recent 10K run for Cardio PRs (deterministic IDs).
            let runStart = todayStart.addingTimeInterval(7.5 * 3600)
            let todayRun = WorkoutDeltaRecord(
                externalUUID: UUID(uuidString: "00000000-0000-4000-8000-000000000001") ?? UUID(),
                activityType: "running",
                brandName: "Tempo 4×1K",
                isIndoor: false,
                start: runStart,
                end: runStart.addingTimeInterval(2_640),
                durationSeconds: 2_640,
                distanceMeters: 8_200,
                activeEnergyKcal: 612,
                averageHeartRateBPM: 164,
                effortScore: 7,
                effortSource: "user_rated",
                heartRateZones: [
                    WorkoutHeartRateZoneDuration(zoneIndex: 1, lowerBoundBPM: 100, upperBoundBPM: 125, durationSeconds: 240),
                    WorkoutHeartRateZoneDuration(zoneIndex: 2, lowerBoundBPM: 125, upperBoundBPM: 145, durationSeconds: 540),
                    WorkoutHeartRateZoneDuration(zoneIndex: 3, lowerBoundBPM: 145, upperBoundBPM: 162, durationSeconds: 720),
                    WorkoutHeartRateZoneDuration(zoneIndex: 4, lowerBoundBPM: 162, upperBoundBPM: 176, durationSeconds: 900),
                    WorkoutHeartRateZoneDuration(zoneIndex: 5, lowerBoundBPM: 176, upperBoundBPM: 190, durationSeconds: 240)
                ],
                runningPowerAvgWatts: 318,
                sourceName: "Apple Watch",
                segments: [
                    WorkoutSegmentRecord(activityType: "running", start: runStart, end: runStart.addingTimeInterval(252), durationSeconds: 252, distanceMeters: 1000, averageHeartRateBPM: 162),
                    WorkoutSegmentRecord(activityType: "running", start: runStart.addingTimeInterval(360), end: runStart.addingTimeInterval(608), durationSeconds: 248, distanceMeters: 1000, averageHeartRateBPM: 166),
                    WorkoutSegmentRecord(activityType: "running", start: runStart.addingTimeInterval(720), end: runStart.addingTimeInterval(964), durationSeconds: 244, distanceMeters: 1000, averageHeartRateBPM: 170)
                ]
            )
            try? store.saveWorkout(todayRun)

            if let tenKDay = calendar.date(byAdding: .day, value: -5, to: todayStart) {
                let tenKStart = tenKDay.addingTimeInterval(8 * 3600)
                let tenK = WorkoutDeltaRecord(
                    externalUUID: UUID(uuidString: "00000000-0000-4000-8000-000000000002") ?? UUID(),
                    activityType: "running",
                    brandName: "Sunday 10K",
                    start: tenKStart,
                    end: tenKStart.addingTimeInterval(2_790),
                    durationSeconds: 2_790,
                    distanceMeters: 10_040,
                    activeEnergyKcal: 740,
                    averageHeartRateBPM: 158,
                    effortScore: 7,
                    runningPowerAvgWatts: 304,
                    sourceName: "Apple Watch"
                )
                try? store.saveWorkout(tenK)
            }

            try? store.saveSyncStatus(SyncStatusRecord(
                lastSyncStartedAt: now,
                lastSyncCompletedAt: now,
                lastSuccessAt: now,
                workoutsSyncedCount: 2,
                dailyDaysSyncedCount: 35,
                backgroundDeliveryEnabled: true,
                deviceName: "Sample Dataset"
            ))
        }.value

        syncFeedbackTick += 1
        statusMessage = "Loaded 35-day sample telemetry dataset"
        await refreshLocalSnapshot()
    }

    // MARK: - Watch Plans

    func authorizeWorkoutKit() async {
        watchAuthState = await watchScheduler.requestAuthorization()
        scheduledWatchPlans = await watchScheduler.scheduledPlans()
    }

    func schedulePlan(_ plan: PlannedWatchWorkout) async {
        do {
            if watchAuthState != .authorized {
                watchAuthState = await watchScheduler.requestAuthorization()
            }
            _ = try await watchScheduler.schedule(plan)
            try containerStore.savePlannedWorkout(plan.withStatus(.scheduled))
            syncFeedbackTick += 1
            statusMessage = "Scheduled '\(plan.displayName)' on Watch"
            await refreshLocalSnapshot()
            scheduledWatchPlans = await watchScheduler.scheduledPlans()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func cancelPlan(_ plan: PlannedWatchWorkout) async {
        do {
            try await watchScheduler.remove(plan)
            try containerStore.deletePlannedWorkout(id: plan.id)
            syncFeedbackTick += 1
            statusMessage = "Removed '\(plan.displayName)'"
            await refreshLocalSnapshot()
            scheduledWatchPlans = await watchScheduler.scheduledPlans()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func addSampleIntervalPlan() async {
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date().addingTimeInterval(86400)
        let sample = PlannedWatchWorkout(
            kind: .custom,
            activityType: "running",
            isIndoor: false,
            displayName: "6x400m Track Repeats",
            scheduledFor: tomorrow,
            warmup: PlannedWorkoutStep(displayName: "Easy Warmup", goalKind: .timeSeconds, goalValue: 600, alertKind: .heartRateZone, alertMin: 2),
            blocks: [
                PlannedIntervalBlock(
                    iterations: 6,
                    work: PlannedWorkoutStep(
                        displayName: "400m Fast",
                        goalKind: .distanceMeters,
                        goalValue: 400,
                        alertKind: .paceRangeSecondsPerKm,
                        alertMin: 225,
                        alertMax: 245
                    ),
                    recovery: PlannedWorkoutStep(
                        displayName: "Jog Recovery",
                        goalKind: .timeSeconds,
                        goalValue: 90
                    )
                )
            ],
            cooldown: PlannedWorkoutStep(displayName: "Cooldown", goalKind: .timeSeconds, goalValue: 300),
            notes: "Created from Ballast quick template",
            status: .pending,
            createdAt: Date(),
            updatedAt: Date()
        )
        do {
            try containerStore.savePlannedWorkout(sample)
            await refreshLocalSnapshot()
            statusMessage = "Added sample plan to inbox"
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func buildWorkoutPlan(for planned: PlannedWatchWorkout) -> WorkoutPlan? {
        try? WorkoutPlanBuilder.buildWorkoutPlan(from: planned)
    }

    // MARK: - Webhook Settings

    func saveWebhookSettings() async {
        let trimmed = webhookURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedURL = trimmed.isEmpty ? nil : URL(string: trimmed)
        let webhookConfig = WebhookConfiguration(
            endpointURL: parsedURL,
            isEnabled: webhookEnabled,
            authMode: webhookAuthMode
        )
        Self.persistWebhookConfiguration(webhookConfig)
        await webhookDispatcher.updateConfiguration(webhookConfig)
        statusMessage = "Webhook settings saved"
    }

    func saveWebhookSecret(_ rawSecret: String) async {
        do {
            try await webhookDispatcher.setSecret(rawSecret)
            hasStoredWebhookSecret = await webhookDispatcher.hasSecret()
            statusMessage = hasStoredWebhookSecret ? "Secret stored in Keychain" : "Secret cleared"
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func clearWebhookSecret() async {
        do {
            try await webhookDispatcher.clearSecret()
            hasStoredWebhookSecret = false
            statusMessage = "Keychain secret removed"
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func sendWebhookPing() async {
        isPinging = true
        defer { isPinging = false }
        await saveWebhookSettings()
        do {
            let receipt = try await webhookDispatcher.sendPing()
            lastPingSucceeded = receipt.accepted
            lastPingMessage = "HTTP \(receipt.statusCode) · \(receipt.latencyMs) ms"
            syncFeedbackTick += 1
        } catch {
            lastPingSucceeded = false
            lastPingMessage = error.localizedDescription
        }
    }

    func flushWebhookQueue() async {
        let sent = await webhookDispatcher.flushQueue()
        pendingWebhookCount = await webhookDispatcher.pendingDeliveries().count
        statusMessage = sent > 0 ? "Flushed \(sent) queued deliveries" : "No due deliveries sent"
    }

    // MARK: - Private Helpers

    private func refreshSiblingDetection() {
        if let tareURL = URL(string: "tare://") {
            isTareInstalled = UIApplication.shared.canOpenURL(tareURL)
        }
        if let gramURL = URL(string: "gram://") {
            isGramInstalled = UIApplication.shared.canOpenURL(gramURL)
        }
    }

    private func refreshLocalSnapshot() async {
        let store = containerStore
        let router = commandRouter
        let days = trendsWindowDays
        let snapshot = await Task.detached(priority: .userInitiated) {
            let status = (try? store.loadSyncStatus()) ?? SyncStatusRecord()
            let loadedConfig = (try? router.getConfig()) ?? BallastConfig()
            let workouts = (try? store.loadWorkouts(since: nil, activityType: nil, limit: 25)) ?? []
            let dailies = (try? store.loadDailySummaries(days: 1, exactDay: nil)) ?? []
            let plans = (try? store.loadPlannedWorkouts(status: nil)) ?? []
            let computedCockpit = try? router.cockpitSnapshot()
            let computedExplain = try? router.explainRecovery()
            let computedTrends = try? router.trends(days: days)
            let loadedJournal = (try? router.journalEntries(days: 60)) ?? []
            let computedImpacts = (try? router.journalImpacts(days: 90)) ?? []
            return (status, loadedConfig, workouts, dailies.first, plans, computedCockpit, computedExplain, computedTrends, loadedJournal, computedImpacts)
        }.value

        syncStatus = snapshot.0
        config = snapshot.1
        recentWorkouts = snapshot.2
        latestDailySummary = snapshot.3
        inboxPlans = snapshot.4
        cockpit = snapshot.5
        recoveryExplanation = snapshot.6
        trendsReport = snapshot.7
        journalEntries = snapshot.8
        journalImpacts = snapshot.9

        if let computedCockpit = snapshot.5 {
            morningBrief = await aiService.generateMorningBrief(cockpit: computedCockpit, mode: snapshot.1.aiMode)
        } else {
            morningBrief = nil
        }
    }

    private static func loadWebhookConfiguration() -> WebhookConfiguration {
        guard let data = UserDefaults.standard.data(forKey: webhookConfigDefaultsKey),
              let decoded = try? BulkheadHealthCodec.makeDecoder().decode(WebhookConfiguration.self, from: data) else {
            return WebhookConfiguration()
        }
        return decoded
    }

    private static func persistWebhookConfiguration(_ config: WebhookConfiguration) {
        if let data = try? BulkheadHealthCodec.makeEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: webhookConfigDefaultsKey)
        }
    }
}
