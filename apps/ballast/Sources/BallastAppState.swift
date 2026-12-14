// BallastAppState — Scoped MainActor observable state coordinating BallastCommandRouter,
// HealthDeltaSyncEngine, Hevy API v1 sync, Apple WorkoutKit, Ballast MCP, and workout webhooks.
// INVARIANT: All heavy HealthKit, NSFileCoordinator, Hevy HTTP, and network work executes off-main;
// raw API keys and webhook secrets stay exclusively in KeychainStore and are never mirrored into UserDefaults or iCloud.
// WHY: Keeps UI updates at 120Hz with zero secret leakage and deterministic OS-native background handoffs.

import Foundation
import Observation
import Synchronization
import UIKit
import WorkoutKit
import BulkheadCore
import BulkheadHealth

@MainActor
@Observable
final class BallastAppState {
    private static let webhookConfigDefaultsKey = "ballast.webhook.config.v1"
    private static let hevyAPIKeyAccount = "ballast.hevy.apiKey.v1"

    // Navigation & Scoped State
    var selectedTab: BallastTab = .today
    var sheet: BallastSheet?
    private var configMutationTask: Task<Void, Never>?
    private var hasLoadedTraining = false
    var config = BallastConfig() {
        didSet {
            if !tabs.contains(selectedTab) { selectedTab = tabs.first ?? .today }
            if config.aiMode != oldValue.aiMode || config.features != oldValue.features {
                chatGPT.cancel()
                assistantTask?.cancel()
                reviewTask?.cancel()
                lastReview = nil
                if sheet == .brief { sheet = nil }
            }
        }
    }
    private(set) var ready = false
    private(set) var features = BallastFeatures()
    var tabs: [BallastTab] { features.tabs() }
    var externalAgentsEnabled: Bool { config.scopes.ballastMCP }
    // In-app AI (Sign in with ChatGPT / embedded assistant) is intentionally hidden while external MCP is the primary path.
    var inAppAgentEnabled: Bool { false }
    var assistantTask: Task<BallastEphemeralAnswer, Never>?
    var reviewTask: Task<Void, Never>?
    var lastReview: BallastEphemeralAnswer?
    var reviewSince: Date? = UserDefaults.standard.object(forKey: "ballast.review.since") as? Date
    var finishesOnly = true
    var lastFinish: Date?
    private let healthSource = LiveHealthKitDataSource()

    func openSettings() { sheet = .settings }

    var hasDailyData: Bool {
        guard let cockpit else { return false }
        return cockpit.recovery != nil || cockpit.sleep != nil || cockpit.strain.score > 0 ||
            cockpit.bodyComposition != nil || cockpit.nutrition != nil || !cockpit.healthMonitor.checks.isEmpty ||
            cockpit.stress != nil || cockpit.strain.workoutCount > 0
    }

    // Cockpit, Trends, Conditions & Bounded Telemetry
    var cockpit: BallastCockpitSnapshot?
    var recoveryExplanation: RecoveryExplanation?
    var trendsReport: BallastTrendsReport?
    var detailTrendPoints: [DailyTrendPoint] = []
    var trainACWR: EWMAACWRAssessment?
    var trainPersonalRecords: [CardioPersonalRecord] = []
    var conditionsSnapshot: HealthConditionsSnapshot = .empty
    var morningBrief: BallastMorningBrief?
    var syncStatus: SyncStatusRecord = SyncStatusRecord()
    var recentWorkouts: [WorkoutDeltaRecord] = []
    var workoutSupplements: [UUID: WorkoutSupplement] = [:]
    var healthNutrition: NutritionSummary?
    var hrvHistory: [Double?] = []
    var restingHistory: [Double?] = []
    private(set) var reportRevision = 0
    private(set) var trendsUnavailable = false
    private var trendsRevision: Int?
    private var loadingFeatures = false
    private(set) var healthSetup: HealthSetup?
    private(set) var healthError: String?
    private(set) var snapshotError: String?
    private(set) var waitingForUnlock = false
    var isSyncing = false
    var syncFeedbackTick = 0
    var statusMessage: String?

    var showsBody: Bool {
        features.scale || (features.recovery && (cockpit?.bodyComposition != nil || cockpit?.bodyTrends?.trendWeightKg != nil))
    }
    var showsNutrition: Bool { features.nutrition != .off }

    // Container & CloudKit diagnostics
    let containerURL: URL
    let isICloudContainer: Bool
    var cloudKitResult: CloudKitPushResult = CloudKitPushResult(state: .disabled, detail: "Checking iCloud...")

    // Apple Watch WorkoutKit plans (native cardio/running/circuits)
    private(set) var watchAuthState: WatchSchedulerAuthState = .notDetermined
    private(set) var scheduledWatchPlans: [ScheduledWatchPlanSummary] = []

    // Hevy Integration (strength routines push + post-workout set-by-set delta pull)
    private(set) var isHevyConnected = false
    private(set) var hevyState = HevySyncState()
    private(set) var hevyWorkouts: [HevyWorkoutRecord] = []
    var isHevySyncing = false
    var hevyStatusMessage: String?
    var hevyError: String?
    private var hevySyncInFlight: Task<Void, Never>?

    var training = TrainingCalendar()
    var trainingFocus: TrainingSlot?
    var trainingRequests: [TrainingRequest] = []
    var trainingUnreadable = 0
    var trainingReviewCount: Int { trainingRequests.count }
    private var calendarRead = 0
    let trainingDeviceID: UUID
    var trainingError: String?
    var trainingSchedule: [TrainingSession] {
        TrainingSession.upcomingSchedule(entries: training.entries, watch: scheduledWatchPlans, features: features)
    }

    // Webhook settings (non-secret fields only)
    var webhookEnabled = false
    var webhookURLText = ""
    var webhookAuthMode: WebhookAuthMode = .bearerAndHMAC
    var hasStoredWebhookSecret = false
    var pendingWebhookCount = 0
    var lastPingMessage: String?
    var lastPingSucceeded: Bool?
    var isPinging = false

    private final class MirrorGate: Sendable {
        private let state = Mutex(false)
        var isEnabled: Bool {
            get { state.withLock { $0 } }
            set { state.withLock { $0 = newValue } }
        }
    }

    // Backing services
    private let mirrorHealthGate = MirrorGate()
    private var bridgeTask: Task<Void, Never>?
    private let containerStore: CoordinatedContainerFileStore
    let commandRouter: BallastCommandRouter
    let chatGPT = ChatGPTClient()
    private let anchorStore: FileAnchorStore
    private let keychain: SecurityKeychainStore
    let webhookDispatcher: WebhookDispatcher
    private let watchScheduler: LiveWorkoutKitScheduler
    private let hevyClient: HevyClient
    private let inboxProcessor: WorkoutInboxProcessor
    private let cloudKitCoordinator: LiveCloudKitPushCoordinator
    private let syncEngine: HealthDeltaSyncEngine

    private var didBootstrap = false
    private var trendsWindowDays: Int = 30
    private var detailTrendsRevision: Int?
    private var snapshotRead = 0

    nonisolated static func resolveStorage() -> (url: URL, isICloudBacked: Bool) {
        let bundleID = Bundle.main.bundleIdentifier ?? "studio.bulkhead.dev.ballast"
        return CoordinatedContainerFileStore.resolveDefaultContainerURL(ubiquityContainerIdentifier: "iCloud.\(bundleID)")
    }

    init(
        resolved: (url: URL, isICloudBacked: Bool) = BallastAppState.resolveStorage(),
        healthCacheURL: URL? = nil
    ) {
        let bundleID = Bundle.main.bundleIdentifier ?? "studio.bulkhead.dev.ballast"
        let ubiquityID = "iCloud.\(bundleID)"
        self.containerURL = resolved.url
        self.isICloudContainer = resolved.isICloudBacked

        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let localDir = appSupport.appendingPathComponent("BallastLocalState", isDirectory: true)
        let resolvedHealthCache: URL? = healthCacheURL ?? (
            resolved.isICloudBacked ? appSupport.appendingPathComponent("BallastHealthCache", isDirectory: true) : nil
        )
        let gate = self.mirrorHealthGate
        self.containerStore = CoordinatedContainerFileStore(
            rootURL: resolved.url,
            healthCacheURL: resolvedHealthCache,
            mirrorHealthToContainer: { gate.isEnabled }
        )
        self.anchorStore = FileAnchorStore(directoryURL: localDir.appendingPathComponent("anchors", isDirectory: true))
        self.keychain = SecurityKeychainStore(service: bundleID)

        let savedConfig = Self.loadWebhookConfiguration(keychain)
        self.finishesOnly = savedConfig.finishesSince != nil || !savedConfig.isEnabled
        self.webhookEnabled = savedConfig.isEnabled
        self.webhookURLText = savedConfig.endpointURL?.absoluteString ?? ""
        self.webhookAuthMode = savedConfig.authMode
        self.hasStoredWebhookSecret = keychain.hasValue(forAccount: WebhookConfiguration.secretKeychainAccount)

        self.webhookDispatcher = WebhookDispatcher(
            configuration: savedConfig,
            keychain: keychain,
            transport: URLSessionWebhookTransport(),
            queueFileURL: localDir.appendingPathComponent("webhook-queue.json"),
            permissions: containerStore
        )
        self.watchScheduler = LiveWorkoutKitScheduler()
        self.hevyClient = HevyClient()
        self.isHevyConnected = keychain.hasValue(forAccount: Self.hevyAPIKeyAccount)
        let key = "ballast.training.device"
        let device = UserDefaults.standard.string(forKey: key).flatMap(UUID.init(uuidString:)) ?? UUID()
        UserDefaults.standard.set(device.uuidString, forKey: key)
        self.trainingDeviceID = device
        self.inboxProcessor = WorkoutInboxProcessor(store: containerStore, scheduler: watchScheduler, deviceID: device)
        self.cloudKitCoordinator = LiveCloudKitPushCoordinator(containerIdentifier: ubiquityID)
        self.commandRouter = BallastCommandRouter(store: containerStore, cloudKitNudge: cloudKitCoordinator)
        self.syncEngine = HealthDeltaSyncEngine(
            dataSource: healthSource,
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
        let router = commandRouter
        let store = containerStore
        if let stored = await Task.detached(priority: .userInitiated, operation: { try? router.getConfig() }).value {
            config = stored
        }
        syncHealthBridgeGate(config)
        await Task.detached(priority: .utility) {
            try? store.migrateLegacyHealthCacheIfNeeded()
        }.value
        if let data = UserDefaults.standard.data(forKey: "ballast.features"),
           let local = try? JSONDecoder().decode(BallastFeatures.self, from: data), local.active {
            features = local
        }
        selectedTab = tabs.first ?? .today
        if UserDefaults.standard.bool(forKey: "ballast.hasSeenWelcome") {
            await activateFeatures(deferCloudKit: true)
            ready = true
            if config.aiEnabled && isICloudContainer {
                Task { @MainActor [weak self] in
                    guard let self, self.config.aiEnabled, self.isICloudContainer else { return }
                    self.cloudKitResult = await self.cloudKitCoordinator.ensurePrivateSubscription()
                    await self.syncEngine.setCloudKitSubscriptionActive(self.cloudKitResult.state == .active)
                }
            }
        } else {
            ready = true
        }
    }

    enum FeatureError: LocalizedError {
        case activeLift
        var errorDescription: String? { "Finish the active lift before disabling strength." }
    }

    private func serializedConfigMutation(_ work: @escaping @MainActor () async -> Void) async {
        let prior = configMutationTask
        let next = Task { @MainActor in
            await prior?.value
            await work()
        }
        configMutationTask = next
        await next.value
    }

    func selectFeatures(_ value: BallastFeatures) async throws {
        guard value.active else { throw CocoaError(.featureUnsupported) }
        var thrown: Error?
        await serializedConfigMutation { [self] in
            do {
                if !value.strength && self.training.entries.contains(where: { $0.lift?.active == true }) {
                    throw FeatureError.activeLift
                }
                let clearingRuns = self.features.running && !value.running
                let router = self.commandRouter
                let updated = try await Task.detached(priority: .userInitiated) {
                    try router.updateConfig(.init(features: value))
                }.value
                UserDefaults.standard.set(try JSONEncoder().encode(value), forKey: "ballast.features")
                self.features = value
                self.config = updated
                self.snapshotRead += 1
                if !self.features.recovery {
                    self.morningBrief = nil
                    self.recoveryExplanation = nil
                    self.trendsReport = nil
                    self.trendsRevision = nil
                    self.detailTrendPoints = []
                    self.detailTrendsRevision = nil
                    self.cockpit = nil
                }
                if clearingRuns && !self.features.training && !self.config.aiEnabled {
                    do { _ = try await self.inboxProcessor.processInbox() }
                    catch { self.trainingError = error.localizedDescription }
                }
                self.selectedTab = self.tabs.first ?? .today
                await self.activateFeatures()
            } catch {
                thrown = error
            }
        }
        if let thrown { throw thrown }
    }

    private func activateFeatures(deferCloudKit: Bool = false) async {
        loadingFeatures = true
        defer { loadingFeatures = false }
        await healthSource.configure(features: features)
        if !features.usesHealthSummary { BallastAppDelegate.cancelBackgroundRefresh() }
        NutritionRuntime.setEnabled(features.nutrition == .points, agentsEnabled: config.aiEnabled)
        ScaleRuntime.setEnabled(features.scale)
        isHevyConnected = keychain.hasValue(forAccount: Self.hevyAPIKeyAccount)
        await syncEngine.setStrengthEnricher { [weak self] newStrengthWorkouts in
            await self?.enrichStrengthWorkoutsFromHevy(newStrengthWorkouts) ?? [:]
        }
        await refreshWatchStatus()
        if !inAppAgentEnabled || !features.training { await setReviewEnabled(false) }
        await webhookDispatcher.selectFeatures(features)
        await webhookDispatcher.setReviewSince(reviewSince)
        if !config.scopes.privateWebhooks || !features.training {
            await webhookDispatcher.updateConfiguration(.init())
        } else { await webhookDispatcher.updateConfiguration(Self.loadWebhookConfiguration(keychain)) }
        async let health: Void = restoreSelectedHealth()
        if features.training || config.aiEnabled {
            await refreshTraining()
        }
        await loadCachedHevyData()
        await health
        if !deferCloudKit && config.aiEnabled && isICloudContainer {
            cloudKitResult = await cloudKitCoordinator.ensurePrivateSubscription()
            await syncEngine.setCloudKitSubscriptionActive(cloudKitResult.state == .active)
        }
        pendingWebhookCount = await webhookDispatcher.pendingDeliveries().count
        drainReviews()
    }

    private func restoreSelectedHealth() async {
        if features.usesHealthSummary { await restoreHealth() }
    }

    private func restoreHealth() async {
        healthSetup = nil
        waitingForUnlock = false
        healthError = nil
        async let firstDisplay: Void = refreshLocalSnapshot()
        let setup = await syncEngine.resumeObserversIfConnected { [weak self] result in
            await self?.refreshAfterObserver(result)
        }
        if setup == .firstRequest { healthSetup = setup }
        await firstDisplay
        guard healthSetup == nil else { return }
        healthSetup = setup
        // One bounded recovery on launch. No consent request, dietary writes or polling.
        if setup == .reviewed && !hasDailyData && !isSyncing && snapshotError == nil &&
            (features.recovery || (features.nutrition == .health && healthNutrition == nil)) {
            isSyncing = true
            defer { isSyncing = false }
            do {
                try await syncEngine.recoverDailyReadings()
                await refreshLocalSnapshot()
            } catch {
                if HealthDeltaSyncEngine.isDatabaseInaccessibleError(error) || error as? HealthSyncError == .databaseInaccessible {
                    healthSetup = .locked
                } else {
                    healthError = error.localizedDescription
                }
            }
        }
    }

    func retryHealth() async {
        guard !isSyncing, let healthSetup else { return }
        if healthSetup == .unavailable || healthSetup == .locked { await restoreHealth() }
        else { await syncNow() }
    }

    private func refreshAfterObserver(_ result: SyncRunOutcome) async {
        recordHealthResult(result)
        guard UIApplication.shared.applicationState == .active else { return }
        await refreshAfterSync()
    }

    private func recordHealthResult(_ outcome: SyncRunOutcome) {
        if features.training {
            drainReviews()
            Task {
                pendingWebhookCount = await webhookDispatcher.pendingDeliveries().count
                lastFinish = await webhookDispatcher.lastSent()
            }
        }
        syncStatus = outcome.status
        waitingForUnlock = outcome.deferredUntilUnlock
        healthError = outcome.status.lastError
    }

    func onBecomeActive() async {
        guard ready, !loadingFeatures, UserDefaults.standard.bool(forKey: "ballast.hasSeenWelcome") else { return }
        let router = commandRouter
        let startingConfig = config
        if let current = await Task.detached(priority: .userInitiated, operation: { try? router.getConfig() }).value, config == startingConfig {
            let previousMirror = mirrorHealthGate.isEnabled
            if !current.scopes.privateWebhooks && config.scopes.privateWebhooks {
                webhookEnabled = false
                await webhookDispatcher.updateConfiguration(.init())
            }
            if config != current { config = current }
            syncHealthBridgeGate(current)
            let nextMirror = mirrorHealthGate.isEnabled
            if previousMirror && !nextMirror {
                scheduleHealthBridgeTransition(mirror: false)
            }
        }
        if features.scale { await ScaleRuntime.becameActive() }
        if features.nutrition == .points { NutritionRuntime.reconcile() }
        if config.scopes.privateWebhooks && features.training && webhookEnabled {
            _ = await webhookDispatcher.flushQueue()
            lastFinish = await webhookDispatcher.lastSent()
        }
        drainReviews()
        guard features.usesHealthSummary else {
            if features.training || config.aiEnabled {
                await refreshTraining()
            }
            if isHevyConnected && features.strength {
                await syncHevyNow(syncRoutines: true, syncWorkouts: true)
            }
            return
        }
        if healthSetup == .locked { await restoreHealth(); return }
        if await consumeAgentSync() { return }
        if let outcome = await syncEngine.retryIfNeededOnUnlock() {
            recordHealthResult(outcome)
            await refreshAfterSync()
        } else {
            async let display: Void = refreshLocalSnapshot()
            await refreshTraining()
            await display
        }
        if isHevyConnected && features.strength {
            Task { @MainActor [weak self] in
                await self?.syncHevyNow(syncRoutines: false, syncWorkouts: true)
            }
        }
        pendingWebhookCount = await webhookDispatcher.pendingDeliveries().count
    }

    func onProtectedDataAvailable() async {
        guard ready else { return }
        NutritionRuntime.reconcile()
        guard features.usesHealthSummary else { return }
        if healthSetup == .locked { await restoreHealth(); return }
        guard let outcome = await syncEngine.retryIfNeededOnUnlock() else { return }
        recordHealthResult(outcome)
        await refreshAfterSync()
    }

    func performBackgroundRefresh() async {
        guard ready, features.usesHealthSummary, UserDefaults.standard.bool(forKey: "ballast.hasSeenWelcome") else { return }
        let outcome = await syncEngine.syncNow(dailyLookbackDays: nil, preferBackgroundWebhook: true)
        recordHealthResult(outcome)
        if UIApplication.shared.applicationState == .active { await refreshAfterSync() }
    }

    func handleRemoteNotification(userInfo: [AnyHashable: Any]) async -> Bool {
        guard config.aiEnabled, cloudKitCoordinator.isBallastPlanNotification(userInfo: userInfo) else {
            return false
        }
        if !(await consumeAgentSync()) { await refreshTraining() }
        return true
    }

    private func consumeAgentSync() async -> Bool {
        let router = commandRouter, device = trainingDeviceID
        let requested = await Task.detached {
            (try? router.needsAgentSync(deviceID: device)) == true
        }.value
        guard requested, !isSyncing else { return false }
        await syncNow()
        return true
    }

    func agentActivity(_ grant: AgentGrant) async -> [AgentActivity] {
        let router = commandRouter
        return await Task.detached { (try? router.recentActivity(for: grant)) ?? [] }.value
    }

    func handleDeepLink(_ url: URL) async {
        switch BallastRoute(url) {
        case .tab(let tab):
            sheet = nil
            selectedTab = tabs.contains(tab) ? tab : (tabs.first ?? .today)
        case .settings:
            sheet = .settings
        case .sync:
            sheet = nil
            selectedTab = tabs.contains(.today) ? .today : (tabs.first ?? .today)
            await syncNow()
        case nil:
            break
        }
    }

    // MARK: - User Actions

    func syncNow(requestAccess: Bool = false) async {
        guard features.usesHealthSummary, !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }

        healthError = nil
        let outcome: SyncRunOutcome
        do {
            outcome = requestAccess ? try await syncEngine.connect() : await syncEngine.syncNow()
            if requestAccess { healthSetup = .reviewed }
        } catch {
            healthError = error.localizedDescription
            statusMessage = error.localizedDescription
            return
        }
        recordHealthResult(outcome)
        syncFeedbackTick += 1
        if outcome.deferredUntilUnlock {
            statusMessage = "iPhone locked — queued retry on unlock"
        } else if let err = outcome.status.lastError {
            statusMessage = err
        } else {
            let deletedNote = outcome.deletedWorkoutIDs.isEmpty ? "" : " · \(outcome.deletedWorkoutIDs.count) removed"
            statusMessage = "Synced \(outcome.syncedWorkouts.count) new workouts\(deletedNote) · \(outcome.syncedDailySummaries.count) days"
        }
        await refreshAfterSync()
        if isHevyConnected && features.strength {
            await syncHevyNow(syncRoutines: true, syncWorkouts: true)
        }
        if features.recovery && !hasDailyData && !outcome.deferredUntilUnlock && outcome.status.lastError == nil {
            statusMessage = "No data available yet. Check Ballast’s access in the Health app."
        }
        pendingWebhookCount = await webhookDispatcher.pendingDeliveries().count
    }

    func rebuildHealthCache() async {
        guard features.usesHealthSummary, !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        healthError = nil
        let outcome = await syncEngine.rebuildHealthCache()
        recordHealthResult(outcome)
        syncFeedbackTick += 1
        if outcome.deferredUntilUnlock {
            statusMessage = "iPhone locked — queued rebuild on unlock"
        } else if let err = outcome.status.lastError {
            statusMessage = err
        } else {
            statusMessage = "Rebuilt cache: \(outcome.syncedWorkouts.count) workouts · \(outcome.syncedDailySummaries.count) days"
        }
        await refreshAfterSync()
    }

    func saveWorkoutSupplement(_ supplement: WorkoutSupplement) async throws {
        let router = commandRouter
        let saved = try await Task.detached(priority: .userInitiated) {
            try router.saveWorkoutSupplement(supplement)
        }.value
        workoutSupplements[supplement.workoutID] = saved
    }

    private func syncHealthBridgeGate(_ cfg: BallastConfig) {
        mirrorHealthGate.isEnabled = cfg.scopes.ballastMCP && cfg.scopes.macHealthBridge
    }

    private func scheduleHealthBridgeTransition(mirror: Bool) {
        let store = containerStore
        let prior = bridgeTask
        bridgeTask = Task.detached(priority: .utility) {
            await prior?.value
            if mirror {
                try? store.mirrorHealthCacheToContainer()
            } else {
                try? store.purgeMirroredHealthCache()
            }
        }
    }

    func updateConfig(_ patch: BallastConfigPatch) async {
        await serializedConfigMutation { [self] in
            await self.updateConfigLocked(patch)
        }
    }

    private func updateConfigLocked(_ patch: BallastConfigPatch) async {
        do {
            let previousMode = config.aiMode
            let previousMirror = mirrorHealthGate.isEnabled
            let router = commandRouter
            let updated = try await Task.detached(priority: .userInitiated) {
                try router.updateConfig(patch)
            }.value
            config = updated
            syncHealthBridgeGate(updated)
            let nextMirror = mirrorHealthGate.isEnabled
            if previousMirror != nextMirror {
                scheduleHealthBridgeTransition(mirror: nextMirror)
                await bridgeTask?.value
            }
            if previousMode != updated.aiMode { await setReviewEnabled(false) }
            NutritionRuntime.setEnabled(features.nutrition == .points, agentsEnabled: config.aiEnabled)
            if !updated.scopes.privateWebhooks {
                if patch.privateWebhooksScope == false {
                    webhookEnabled = false
                    _ = await saveWebhookSettings()
                }
                await webhookDispatcher.updateConfiguration(.init())
            }
            if patch.healthspanScope != nil || patch.bodyOutlierDiscovery != nil || patch.vitalsOutlierDiscovery != nil ||
                patch.sleepGoalHours != nil || patch.maxHeartRateBPM != nil || patch.journalScope != nil {
                await refreshLocalSnapshot(forceRevisionBump: true)
            } else if config.aiEnabled { await readTraining() }
            statusMessage = "Ballast configuration saved"
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func reloadTrends(days: Int) async {
        guard features.recovery, trendsRevision != reportRevision || days != trendsWindowDays else { return }
        let version = reportRevision
        trendsRevision = nil
        trendsWindowDays = days
        let router = commandRouter
        let report = await Task.detached(priority: .userInitiated) {
            try? router.trends(days: days)
        }.value
        guard !Task.isCancelled, version == reportRevision, days == trendsWindowDays, features.recovery else { return }
        trendsReport = report
        trendsUnavailable = report == nil
        if report != nil {
            trendsRevision = version
            if days >= 30 {
                detailTrendPoints = report?.points ?? []
                detailTrendsRevision = version
            }
        }
    }

    /// Loads at least `days` of trend points for modal detail sheets without mutating Biology's selected window.
    func ensureDetailTrends(days: Int = 30) async {
        guard features.recovery else { return }
        if let report = trendsReport, report.daysRequested >= days, trendsRevision == reportRevision {
            detailTrendPoints = report.points
            detailTrendsRevision = reportRevision
            return
        }
        guard detailTrendsRevision != reportRevision || detailTrendPoints.isEmpty else { return }
        let version = reportRevision
        let router = commandRouter
        let report = await Task.detached(priority: .userInitiated) {
            try? router.trends(days: days)
        }.value
        guard !Task.isCancelled, version == reportRevision, features.recovery, let report else { return }
        detailTrendPoints = report.points
        detailTrendsRevision = version
    }

    func setMCPEnabled(_ enabled: Bool) async {
        await serializedConfigMutation { [self] in
            await self.updateConfigLocked(.init(
                strengthScope: enabled,
                ballastMCPScope: enabled,
                macHealthBridgeScope: enabled,
                openMCPAccessScope: enabled,
                aiMode: .off
            ))
            guard enabled, self.config.scopes.ballastMCP else { return }
            if self.training.ownerID == nil {
                try? await self.claimTraining()
            }
            guard self.config.scopes.ballastMCP else { return }
            if self.isICloudContainer {
                self.cloudKitResult = await self.cloudKitCoordinator.ensurePrivateSubscription()
                await self.syncEngine.setCloudKitSubscriptionActive(self.cloudKitResult.state == .active)
            }
            await self.refreshTraining()
        }
    }

    func setRequireAgentApproval(_ required: Bool) async {
        await updateConfig(.init(requireAgentApprovalScope: required))
    }

    func upsertCondition(id: UUID = UUID(), name: String, kind: HealthConditionKind, notes: String? = nil) async throws {
        let router = commandRouter
        let saved = try await Task.detached(priority: .userInitiated) {
            try router.upsertHealthCondition(id: id, name: name, kind: kind, notes: notes)
        }.value
        conditionsSnapshot = saved
    }

    func deleteCondition(id: UUID) async throws {
        let router = commandRouter
        let saved = try await Task.detached(priority: .userInitiated) {
            try router.deleteHealthCondition(id: id)
        }.value
        conditionsSnapshot = saved
    }

    func setConditionEpisode(
        conditionID: UUID? = nil,
        conditionName: String? = nil,
        kind: HealthConditionKind = .chronic,
        active: Bool,
        severity: EpisodeSeverity = .moderate,
        notes: String? = nil
    ) async throws {
        let router = commandRouter
        let saved = try await Task.detached(priority: .userInitiated) {
            try router.setConditionEpisode(
                conditionID: conditionID,
                conditionName: conditionName,
                kind: kind,
                active: active,
                severity: severity,
                notes: notes
            )
        }.value
        conditionsSnapshot = saved
    }

    func openBodyTrends() async {
        if tabs.contains(.weight) {
            selectedTab = .weight
        } else { openHealth() }
    }

    func openHealth() {
        if let url = URL(string: "x-apple-health://") { UIApplication.shared.open(url) }
    }

    // MARK: - Training

    var ownsCalendar: Bool { training.ownerID == nil || training.ownerID == trainingDeviceID }

    var resolvedWatchMaxHeartRateBPM: Double {
        config.maxHeartRateBPM ?? syncStatus.watchConfiguredMaxHeartRateBPM ?? 190.0
    }

    var resolvedWatchRestingHeartRateBPM: Double? {
        cockpit?.stress?.restingBaselineBPM ?? restingHistory.compactMap { $0 }.last
    }

    func refreshTraining() async {
        guard features.training || config.aiEnabled else { return }
        do {
            let report = try await inboxProcessor.processInbox()
            if let message = report.failedIDs.values.first { trainingError = message }
        } catch is CancellationError { return }
        catch { trainingError = error.localizedDescription }
        await readTraining()
        await refreshWatchStatus()
        if isHevyConnected && features.strength {
            Task { @MainActor [weak self] in
                await self?.syncHevyNow(syncRoutines: true, syncWorkouts: false)
            }
        }
    }

    func saveTraining(_ actions: [TrainingAction], baseRevision: Int, library: StrengthLibrary? = nil) async throws {
        do {
            try await inboxProcessor.save(actions, baseRevision: baseRevision, library: library, pinNew: true)
        } catch {
            await readTraining()
            throw error
        }
        await readTraining()
        await refreshWatchStatus()
        if isHevyConnected && features.strength {
            Task { @MainActor [weak self] in
                await self?.syncHevyNow(syncRoutines: true, syncWorkouts: false)
            }
        }
    }

    // MARK: - Apple Watch WorkoutKit (Native Cardio Scheduling & Preview)

    func refreshWatchStatus() async {
        watchAuthState = await watchScheduler.authorizationState()
        scheduledWatchPlans = await watchScheduler.scheduledPlans()
    }

    func requestWatchSchedulingAccess() async {
        watchAuthState = await watchScheduler.requestAuthorization()
        if watchAuthState == .authorized {
            await refreshTraining()
        } else {
            scheduledWatchPlans = await watchScheduler.scheduledPlans()
        }
    }

    func workoutPlan(for slot: TrainingSlot) -> WorkoutPlan? {
        guard !slot.isStrength else { return nil }
        if let planned = slot.watchPlan {
            return try? WorkoutPlanBuilder.buildWorkoutPlan(from: planned)
        }
        // Allow native WorkoutKit preview even for untimed cardio sessions (clock time is only required for Watch scheduling).
        let previewDate = slot.date ?? BulkheadHealthCodec.date(fromDayString: slot.day) ?? Date()
        let fallback = PlannedWatchWorkout(
            id: slot.id,
            kind: slot.kind,
            activityType: slot.activity,
            isIndoor: slot.indoor,
            displayName: slot.title,
            scheduledFor: previewDate,
            warmup: slot.warmup,
            blocks: slot.blocks,
            cooldown: slot.cooldown,
            singleGoal: slot.goal,
            pacerDistanceMeters: slot.distanceMeters,
            pacerDurationSeconds: slot.durationSeconds,
            notes: slot.notes
        )
        return try? WorkoutPlanBuilder.buildWorkoutPlan(from: fallback)
    }

    func loadHealthWorkoutsForHistory(limit: Int = 120) async -> [WorkoutDeltaRecord] {
        let store = containerStore
        return await Task.detached(priority: .userInitiated) {
            (try? store.loadWorkouts(since: nil, activityType: nil, limit: limit)) ?? []
        }.value
    }

    func loadHealthWorkout(matchingID id: UUID) async -> WorkoutDeltaRecord? {
        if let cached = recentWorkouts.first(where: { $0.externalUUID == id }) {
            return cached
        }
        let store = containerStore
        return await Task.detached(priority: .userInitiated) {
            try? store.loadWorkout(matchingID: id)
        }.value
    }

    // MARK: - Hevy Integration (Direct HTTPS api.hevyapp.com/v1 + Zero-Server HealthKit Wake)

    func hevyRoutineURL(for slotID: UUID) -> URL? {
        hevyState.routineID(for: slotID).flatMap(HevyClient.routineWebURL(for:))
    }

    func hevyWorkout(forHealthID healthID: UUID) -> HevyWorkoutRecord? {
        if let direct = hevyWorkouts.first(where: { $0.linkedHealthWorkoutID == healthID }) {
            return direct
        }
        if let id = hevyState.hevyWorkoutID(forHealthID: healthID) {
            return hevyWorkouts.first(where: { $0.id == id })
        }
        return nil
    }

    func hevyWorkout(forSessionID sessionID: UUID) -> HevyWorkoutRecord? {
        hevyWorkouts.first(where: { $0.linkedSessionID == sessionID })
    }

    func weeklyMuscleVolume(days: Int = 7) -> WeeklyMuscleVolumeReport {
        let now = Date()
        let through = BulkheadHealthCodec.dayString(from: now)
        let fromDate = Calendar.current.date(byAdding: .day, value: -(max(1, days) - 1), to: now) ?? now
        let from = BulkheadHealthCodec.dayString(from: fromDate)
        return MuscleVolumeEngine.weeklyVolume(
            calendar: training,
            hevyWorkouts: hevyWorkouts,
            hevyTemplates: hevyState.templatesByID,
            fromDay: from,
            throughDay: through
        )
    }

    func connectHevy(apiKey: String) async throws {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw HevyError.emptyAPIKey }
        hevyError = nil
        let workoutCount = try await hevyClient.validateAPIKey(trimmed)
        try keychain.setData(Data(trimmed.utf8), forAccount: Self.hevyAPIKeyAccount)
        isHevyConnected = true
        hevyStatusMessage = "Connected · \(workoutCount) workouts on Hevy"
        await syncHevyNow(syncRoutines: true, syncWorkouts: true)
    }

    func disconnectHevy(clearCachedWorkouts: Bool = false) async {
        try? keychain.delete(account: Self.hevyAPIKeyAccount)
        isHevyConnected = false
        let pending = hevySyncInFlight
        pending?.cancel()
        await pending?.value
        hevyError = nil
        hevyStatusMessage = "Hevy disconnected"
        if clearCachedWorkouts {
            let store = containerStore
            await Task.detached(priority: .utility) {
                try? store.clearHevyData()
            }.value
            hevyState = HevySyncState()
            hevyWorkouts = []
        }
    }

    func loadCachedHevyData() async {
        let store = containerStore
        let loaded = await Task.detached(priority: .userInitiated) {
            let state = (try? store.loadHevyState()) ?? HevySyncState()
            let workouts = (try? store.loadHevyWorkouts(since: nil, limit: 120)) ?? []
            return (state, workouts)
        }.value
        hevyState = loaded.0
        hevyWorkouts = loaded.1
    }

    /// Invoked by HealthDeltaSyncEngine BEFORE firing `workout.finished` webhooks so Hevy sets are
    /// already in iCloud and attached to the single enriched `WorkoutFinish` payload.
    private func enrichStrengthWorkoutsFromHevy(_ newStrength: [WorkoutDeltaRecord]) async -> [UUID: HevyWorkoutRecord] {
        guard isHevyConnected, features.strength, !newStrength.isEmpty else { return [:] }
        await syncHevyNow(
            syncRoutines: false,
            syncWorkouts: true,
            triggeredByHealthWorkouts: newStrength,
            emitWebhooks: false
        )
        var result: [UUID: HevyWorkoutRecord] = [:]
        for workout in newStrength {
            if let matched = hevyWorkout(forHealthID: workout.externalUUID) {
                result[workout.externalUUID] = matched
            }
        }
        return result
    }

    func syncHevyNow(
        syncRoutines: Bool = true,
        syncWorkouts: Bool = true,
        triggeredByHealthWorkouts: [WorkoutDeltaRecord] = [],
        emitWebhooks: Bool = true
    ) async {
        guard isHevyConnected, features.strength else { return }
        let prior = hevySyncInFlight
        let next = Task { @MainActor [weak self] in
            await prior?.value
            guard let self, !Task.isCancelled else { return }
            await self.performHevySync(
                syncRoutines: syncRoutines,
                syncWorkouts: syncWorkouts,
                triggeredByHealthWorkouts: triggeredByHealthWorkouts,
                emitWebhooks: emitWebhooks
            )
        }
        hevySyncInFlight = next
        await next.value
    }

    private func performHevySync(
        syncRoutines: Bool,
        syncWorkouts: Bool,
        triggeredByHealthWorkouts: [WorkoutDeltaRecord],
        emitWebhooks: Bool
    ) async {
        guard isHevyConnected, features.strength else { return }
        guard let keyData = try? keychain.data(forAccount: Self.hevyAPIKeyAccount),
              let apiKey = String(data: keyData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !apiKey.isEmpty else {
            isHevyConnected = false
            return
        }

        isHevySyncing = true
        hevyError = nil
        defer { isHevySyncing = false }

        let store = containerStore
        let client = hevyClient
        let router = commandRouter
        let calendarSnapshot: TrainingCalendar
        if hasLoadedTraining {
            calendarSnapshot = training
        } else {
            calendarSnapshot = await Task.detached(priority: .userInitiated) {
                (try? router.trainingCalendar()) ?? TrainingCalendar()
            }.value
        }
        let entriesSnapshot = calendarSnapshot.entries
        let librarySnapshot = calendarSnapshot.strengthLibrary

        let initialState = await Task.detached(priority: .utility) {
            (try? store.loadHevyState()) ?? HevySyncState()
        }.value
        var state = initialState

        let isCancellation: (Error) -> Bool = { error in
            error is CancellationError || (error as? URLError)?.code == .cancelled
        }

        var errors: [String] = []
        var routineSummary: String?
        var haltSyncAfterFatalError = false
        if syncRoutines {
            do {
                let report = try await client.syncPlannedRoutines(
                    apiKey: apiKey,
                    entries: entriesSnapshot,
                    library: librarySnapshot,
                    state: &state
                )
                let touched = report.createdCount + report.updatedCount
                if touched > 0 {
                    routineSummary = "\(touched) routines synced"
                }
            } catch {
                if !isCancellation(error) {
                    errors.append(error.localizedDescription)
                    if let hevyErr = error as? HevyError, hevyErr == .unauthorized || hevyErr == .rateLimited {
                        haltSyncAfterFatalError = true
                    }
                }
            }
            // Persist routine/folder/template mutations immediately so retries never duplicate them and workout sync can proceed independently.
            if state != initialState, !Task.isCancelled, isHevyConnected {
                let checkpoint = state
                try? await Task.detached(priority: .utility) { try store.saveHevyState(checkpoint) }.value
                hevyState = checkpoint
            }
        }

        guard !Task.isCancelled, isHevyConnected else { return }

        var newlyUpserted: [HevyWorkoutRecord] = []
        let hadPriorCursor = !(state.lastEventCursor?.isEmpty ?? true)
        if syncWorkouts && !haltSyncAfterFatalError {
            do {
                let firstDelta = try await client.syncWorkouts(apiKey: apiKey, state: &state)
                var upsertedMap = Dictionary(firstDelta.upserted.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
                var deletedSet = Set(firstDelta.deletedIDs)

                // If Apple Health woke us for a brand-new strength workout not yet visible in Hevy Cloud, retry once after 4s.
                if !triggeredByHealthWorkouts.isEmpty {
                    let matchedFirst = HevyClient.matchToHealthWorkouts(
                        hevyWorkouts: Array(upsertedMap.values),
                        healthWorkouts: triggeredByHealthWorkouts
                    )
                    if matchedFirst.isEmpty {
                        try? await Task.sleep(for: .seconds(4))
                        guard !Task.isCancelled, isHevyConnected else { return }
                        if let retryDelta = try? await client.syncWorkouts(apiKey: apiKey, state: &state) {
                            for w in retryDelta.upserted { upsertedMap[w.id] = w }
                            for id in retryDelta.deletedIDs { deletedSet.insert(id) }
                        }
                    }
                }

                guard !Task.isCancelled, isHevyConnected else { return }

                let upsertedList = Array(upsertedMap.values)
                let deletedList = Array(deletedSet)

                // Load existing cached workouts & Health workouts from disk for accurate deduplication and 1:1 matching.
                let allHealth = await Task.detached(priority: .utility) {
                    (try? store.loadWorkouts(since: Calendar.current.date(byAdding: .day, value: -180, to: Date()), activityType: nil, limit: nil)) ?? []
                }.value
                let existingCached = await Task.detached(priority: .utility) {
                    (try? store.loadHevyWorkouts(since: nil, limit: nil)) ?? []
                }.value

                let diskPriorIDs = Set(existingCached.map(\.id))
                // Never emit webhooks on initial historical backfill when first connecting Hevy.
                newlyUpserted = upsertedList.filter { workout in
                    !diskPriorIDs.contains(workout.id) && hadPriorCursor
                }

                let merged = Self.reconcileHevyWorkouts(
                    existing: existingCached,
                    upserted: upsertedList,
                    deletedIDs: deletedList,
                    healthWorkouts: allHealth,
                    entries: entriesSnapshot,
                    routineIDBySlot: state.routineIDBySlot
                )

                var enrichedFinishes: [WorkoutFinish] = []
                let healthByID = Dictionary(allHealth.map { ($0.externalUUID, $0) }, uniquingKeysWith: { a, _ in a })

                for id in deletedList {
                    try? await Task.detached(priority: .utility) { try store.deleteHevyWorkout(id: id) }.value
                    if let oldHealth = state.healthLinkByHevyID.removeValue(forKey: id) {
                        state.workoutLinkByHealthID.removeValue(forKey: oldHealth)
                    }
                }

                for record in merged.records {
                    if let hid = record.linkedHealthWorkoutID {
                        state.workoutLinkByHealthID[hid.uuidString] = record.id
                        state.healthLinkByHevyID[record.id] = hid.uuidString
                    }
                    if merged.dirtyIDs.contains(record.id) {
                        let toPersist = record
                        try? await Task.detached(priority: .utility) { try store.saveHevyWorkout(toPersist) }.value
                    }
                    // Only emit a webhook here if we have a matched Health workout (HealthDeltaSyncEngine handles live Health wakes).
                    if emitWebhooks,
                       newlyUpserted.contains(where: { $0.id == record.id }),
                       let hid = record.linkedHealthWorkoutID,
                       let hk = healthByID[hid],
                       let finish = WorkoutFinish(hk, hevy: record) {
                        enrichedFinishes.append(finish)
                    }
                }

                let autoLinkActions = merged.autoLinkActions
                state.totalWorkoutsSynced = merged.records.count
                let stateToSave = state
                try? await Task.detached(priority: .utility) { try store.saveHevyState(stateToSave) }.value

                hevyState = state
                await loadCachedHevyData()

                if !autoLinkActions.isEmpty {
                    do {
                        try await inboxProcessor.save(autoLinkActions, baseRevision: training.revision, library: nil, pinNew: false)
                    } catch {
                        await readTraining()
                        try? await inboxProcessor.save(autoLinkActions, baseRevision: training.revision, library: nil, pinNew: false)
                    }
                    await readTraining()
                }
                if !enrichedFinishes.isEmpty {
                    await emitWorkoutFinishes(enrichedFinishes)
                }
            } catch {
                if !isCancellation(error) {
                    let message = error.localizedDescription
                    if !errors.contains(message) {
                        errors.append(message)
                    }
                }
            }
        }

        guard !Task.isCancelled, isHevyConnected else { return }
        let workoutNote = newlyUpserted.isEmpty ? nil : "\(newlyUpserted.count) new workouts"
        let parts = [routineSummary, workoutNote].compactMap { $0 }
        if !errors.isEmpty {
            hevyError = errors.joined(separator: "\n")
            if !parts.isEmpty {
                hevyStatusMessage = "Hevy: " + parts.joined(separator: " · ")
            }
        } else {
            hevyError = nil
            hevyStatusMessage = parts.isEmpty ? "Up to date with Hevy" : "Hevy: " + parts.joined(separator: " · ")
            syncFeedbackTick += 1
        }
    }

    struct HevyReconcileResult: Equatable, Sendable {
        let records: [HevyWorkoutRecord]
        let dirtyIDs: Set<String>
        let autoLinkActions: [TrainingAction]
    }

    /// Deterministically merges Hevy API upserts over cached workouts while preserving Ballast-owned
    /// `linkedSessionID` / `linkedHealthWorkoutID` links across 30s overlap re-syncs and edits.
    nonisolated static func reconcileHevyWorkouts(
        existing: [HevyWorkoutRecord],
        upserted: [HevyWorkoutRecord],
        deletedIDs: [String],
        healthWorkouts: [WorkoutDeltaRecord],
        entries: [TrainingEntry],
        routineIDBySlot: [String: String]
    ) -> HevyReconcileResult {
        var mergedByID = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
        let deletedSet = Set(deletedIDs)
        for id in deletedSet { mergedByID.removeValue(forKey: id) }

        let upsertedIDs = Set(upserted.map(\.id))
        for var incoming in upserted where !deletedSet.contains(incoming.id) {
            if let prior = mergedByID[incoming.id] {
                if incoming.linkedSessionID == nil { incoming.linkedSessionID = prior.linkedSessionID }
                if incoming.linkedHealthWorkoutID == nil { incoming.linkedHealthWorkoutID = prior.linkedHealthWorkoutID }
            }
            mergedByID[incoming.id] = incoming
        }

        var records = mergedByID.values.sorted { ($0.startTime, $0.id) < ($1.startTime, $1.id) }
        let priorHealthByID = Dictionary(existing.map { ($0.id, $0.linkedHealthWorkoutID) }, uniquingKeysWith: { _, b in b })
        let priorSessionByID = Dictionary(existing.map { ($0.id, $0.linkedSessionID) }, uniquingKeysWith: { _, b in b })

        let healthMatches = HevyClient.matchToHealthWorkouts(hevyWorkouts: records, healthWorkouts: healthWorkouts)
        var healthIDByHevyID: [String: UUID] = [:]
        for (hid, hw) in healthMatches { healthIDByHevyID[hw.id] = hid }

        let entriesByID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let entryByWorkoutID = Dictionary(
            entries.compactMap { entry -> (UUID, TrainingEntry)? in
                guard entry.status != .cancelled, let wid = entry.workoutID else { return nil }
                return (wid, entry)
            },
            uniquingKeysWith: { a, _ in a }
        )

        var slotIDByRoutineID: [String: UUID] = [:]
        for (slotStr, routineID) in routineIDBySlot {
            if let slotUUID = UUID(uuidString: slotStr) {
                slotIDByRoutineID[routineID] = slotUUID
            }
        }

        // First attach Health matches and backstop linkedSessionID from already-linked calendar entries.
        for idx in records.indices {
            if let hid = healthIDByHevyID[records[idx].id] {
                records[idx].linkedHealthWorkoutID = hid
            }
            if records[idx].linkedSessionID == nil,
               let hid = records[idx].linkedHealthWorkoutID,
               let linkedEntry = entryByWorkoutID[hid] {
                records[idx].linkedSessionID = linkedEntry.id
            }
        }

        // Pre-seed usedEntryIDs with every already-linked session so two workouts never claim the same slot.
        var usedEntryIDs = Set(records.compactMap(\.linkedSessionID))

        // Pass 1: Exact routineId -> planned Ballast slot matching (takes priority over same-day fallback).
        for idx in records.indices where records[idx].linkedSessionID == nil {
            if let rid = records[idx].routineId,
               let targetSlotID = slotIDByRoutineID[rid],
               let matchingEntry = entriesByID[targetSlotID],
               matchingEntry.status == .planned,
               !usedEntryIDs.contains(matchingEntry.id) {
                records[idx].linkedSessionID = matchingEntry.id
                usedEntryIDs.insert(matchingEntry.id)
            }
        }

        // Pass 2: Deterministic same-day planned strength slot fallback.
        let orderedPlannedEntries = entries
            .filter { $0.slot.isStrength && $0.status == .planned }
            .sorted { ($0.slot.day, $0.slot.order, $0.id.uuidString) < ($1.slot.day, $1.slot.order, $1.id.uuidString) }
        for idx in records.indices where records[idx].linkedSessionID == nil {
            let workoutDay = BulkheadHealthCodec.dayString(from: records[idx].startTime)
            if let matchingEntry = orderedPlannedEntries.first(where: {
                $0.slot.day == workoutDay && !usedEntryIDs.contains($0.id)
            }) {
                records[idx].linkedSessionID = matchingEntry.id
                usedEntryIDs.insert(matchingEntry.id)
            }
        }

        var dirtyIDs = Set<String>()
        var autoLinkActions: [TrainingAction] = []
        for record in records {
            if let sid = record.linkedSessionID,
               let hid = record.linkedHealthWorkoutID,
               let entry = entriesByID[sid],
               entry.status == .planned,
               entry.workoutID == nil {
                autoLinkActions.append(.link(sid, workoutID: hid))
            }
            let healthChanged = record.linkedHealthWorkoutID != (priorHealthByID[record.id] ?? nil)
            let sessionChanged = record.linkedSessionID != (priorSessionByID[record.id] ?? nil)
            if upsertedIDs.contains(record.id) || healthChanged || sessionChanged {
                dirtyIDs.insert(record.id)
            }
        }

        return HevyReconcileResult(records: records, dirtyIDs: dirtyIDs, autoLinkActions: autoLinkActions)
    }

    /// Removes a workout from Ballast's local history cache, deletes its Ballast supplement/Hevy cache,
    /// cleans stale Hevy link maps, and unlinks any planned TrainingEntry.
    func deleteWorkoutFromBallast(healthWorkoutID: UUID? = nil, hevyWorkoutID: String? = nil) async {
        await hevySyncInFlight?.value
        let store = containerStore
        let resolvedHevyID = hevyWorkoutID ?? healthWorkoutID.flatMap { hevyWorkout(forHealthID: $0)?.id }
        let savedState: HevySyncState? = await Task.detached(priority: .utility) {
            if let hid = healthWorkoutID {
                _ = try? store.deleteWorkouts(matchingIDs: [hid])
                try? store.deleteWorkoutSupplement(workoutID: hid)
            }
            if let hevyID = resolvedHevyID {
                try? store.deleteHevyWorkout(id: hevyID)
            }
            var persisted = (try? store.loadHevyState()) ?? HevySyncState()
            let initial = persisted
            if let hid = healthWorkoutID {
                persisted.workoutLinkByHealthID.removeValue(forKey: hid.uuidString)
            }
            if let hevyID = resolvedHevyID {
                if let mappedHealth = persisted.healthLinkByHevyID.removeValue(forKey: hevyID) {
                    persisted.workoutLinkByHealthID.removeValue(forKey: mappedHealth)
                }
                persisted.totalWorkoutsSynced = (try? store.loadHevyWorkouts(since: nil, limit: nil).count) ?? 0
            }
            if persisted != initial {
                try? store.saveHevyState(persisted)
                return persisted
            }
            return nil
        }.value
        if let savedState { hevyState = savedState }
        if let hid = healthWorkoutID {
            recentWorkouts.removeAll { $0.externalUUID == hid }
            workoutSupplements.removeValue(forKey: hid)
            let linkedEntries = training.entries.filter { $0.workoutID == hid }
            if !linkedEntries.isEmpty {
                let actions = linkedEntries.map { TrainingAction.unlink($0.id) }
                try? await saveTraining(actions, baseRevision: training.revision)
            }
        }
        if let hevyID = resolvedHevyID {
            hevyWorkouts.removeAll { $0.id == hevyID }
        }
        await refreshLocalSnapshot(forceRevisionBump: true)
        statusMessage = "Removed from Ballast history"
    }

    func emitWorkoutFinishes(_ events: [WorkoutFinish]) async {
        guard features.training, (webhookEnabled && config.scopes.privateWebhooks) || reviewSince != nil else { return }
        for event in events where event.sport == .strength ? features.strength : features.running {
            if !(await webhookDispatcher.receive(event)) {
                statusMessage = "Could not save the workout trigger. Ballast will retry when it next reads the log."
                break
            }
        }
        lastFinish = await webhookDispatcher.lastSent()
        pendingWebhookCount = await webhookDispatcher.pendingDeliveries().count
        drainReviews()
    }

    func performLift(_ operation: LiftOperation) async throws {
        do {
            let snapshot = try await inboxProcessor.performLift(operation)
            if snapshot.revision >= training.revision {
                calendarRead += 1
                training = snapshot
                if let entry = snapshot.entries.first(where: { $0.id == operation.sessionID }), let finish = WorkoutFinish(entry) {
                    handleFinishes([finish])
                }
            }
        } catch {
            await readTraining()
            throw error
        }
    }

    func reviewTraining(_ request: TrainingRequest, accepting proposal: TrainingProposal?) async throws {
        do {
            if let proposal { try await inboxProcessor.approve(proposal) }
            else { try await inboxProcessor.review(request.id, digest: request.digest, approve: false) }
        } catch {
            await readTraining()
            throw error
        }
        await readTraining()
        await refreshWatchStatus()
        if isHevyConnected && features.strength {
            Task { @MainActor [weak self] in
                await self?.syncHevyNow(syncRoutines: true, syncWorkouts: false)
            }
        }
    }

    func changeStatusAccess(for agent: String, allowed: Bool) async throws {
        try await inboxProcessor.setStatusAccess(agentID: agent, allowed: allowed)
        await readTraining()
    }

    func changeAgentAccess(for agent: String, grant: AgentGrant?) async throws {
        try await inboxProcessor.setAgentGrant(agentID: agent, grant: grant)
        if agent == AgentGrant.builtInID {
            assistantTask?.cancel()
            await setReviewEnabled(false)
        }
        await readTraining()
    }

    func changeDelegation(_ grant: TrainingGrant?) async throws {
        try await inboxProcessor.setGrant(grant)
        await readTraining()
    }

    func claimTraining() async throws {
        try await inboxProcessor.claimCalendar()
        await readTraining()
    }

    func undoTraining(_ revision: Int) async throws {
        try await inboxProcessor.revert(baseRevision: revision)
        await readTraining()
    }

    private func readTraining() async {
        calendarRead += 1
        let generation = calendarRead
        let router = commandRouter
        do {
            let snapshot = try await Task.detached(priority: .userInitiated) {
                try router.trainingReviewSnapshot()
            }.value
            guard generation == calendarRead else { return }
            hasLoadedTraining = true
            if training != snapshot.0 { training = snapshot.0 }
            if features.strength && (webhookEnabled || reviewSince != nil) {
                handleFinishes(snapshot.0.entries.compactMap { WorkoutFinish($0) })
            }
            if trainingRequests != snapshot.1.requests { trainingRequests = snapshot.1.requests }
            if trainingUnreadable != snapshot.1.unreadable { trainingUnreadable = snapshot.1.unreadable }
        } catch { trainingError = error.localizedDescription }
    }

    // MARK: - Webhook Settings

    @discardableResult func saveWebhookSettings() async -> Bool {
        let trimmed = webhookURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedURL = trimmed.isEmpty ? nil : URL(string: trimmed)
        if webhookEnabled {
            guard let parsedURL, (try? WebhookDispatcher.validateEndpointURL(parsedURL)) != nil else {
                statusMessage = "Enter a valid HTTPS endpoint before enabling."
                webhookEnabled = (await webhookDispatcher.currentConfiguration()).isEnabled
                return false
            }
        }
        let prior = await webhookDispatcher.currentConfiguration()
        let same = prior.isEnabled && prior.endpointURL == parsedURL
        let webhookConfig = WebhookConfiguration(
            endpointURL: parsedURL,
            isEnabled: webhookEnabled && config.scopes.privateWebhooks && features.training,
            authMode: webhookAuthMode,
            finishesSince: finishesOnly ? ((same ? prior.finishesSince : nil) ?? Date()) : nil
        )
        do {
            try keychain.setData(JSONEncoder().encode(webhookConfig), forAccount: Self.webhookConfigDefaultsKey)
        } catch {
            statusMessage = "Could not save your private endpoint. Unlock the phone and try again."
            return false
        }
        await webhookDispatcher.updateConfiguration(webhookConfig)
        statusMessage = "Webhook settings saved"
        return true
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
        guard await saveWebhookSettings() else { return }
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

    // The observer has already processed training requests. Do not re-run the inbox.
    private func refreshAfterSync() async {
        async let display: Void = refreshLocalSnapshot()
        if features.training || config.aiEnabled {
            await readTraining()
        }
        await display
    }

    // First paint depends on the active features only. Trend and journal windows are
    // invalidated here, then computed lazily when their views become visible.
    private func refreshLocalSnapshot(forceRevisionBump: Bool = false) async {
        snapshotRead += 1
        let read = snapshotRead
        let store = containerStore
        let router = commandRouter
        let selected = features
        let startingConfig = config
        let snapshot = await Task.detached(priority: .userInitiated) {
            let status = (try? store.loadSyncStatus()) ?? SyncStatusRecord()
            let loadedConfig = try? router.getConfig()
            let result = Result { try selected.recovery ? router.todayData(includeGram: selected.nutrition == .points) : nil }
            let today = try? result.get()
            let workouts = (selected.training || selected.recovery)
                ? (today?.recent ?? (try? store.loadWorkouts(since: nil, activityType: nil, limit: 25)) ?? [])
                : []
            let trainingMetrics: (acwr: EWMAACWRAssessment?, prs: [CardioPersonalRecord])
            if let today {
                trainingMetrics = (today.cockpit.strain.acwr, today.cockpit.personalRecords)
            } else if selected.training {
                let lookback = Calendar.current.date(byAdding: .day, value: -90, to: Date())
                let history = (try? store.loadWorkouts(since: lookback, activityType: nil, limit: nil)) ?? workouts
                let eval = BallastPhysiologyEngine().evaluateCockpit(
                    targetDay: BulkheadHealthCodec.dayString(from: Date()),
                    dailySummaries: [],
                    workouts: history
                )
                trainingMetrics = (eval.strain.acwr, eval.personalRecords)
            } else {
                trainingMetrics = (nil, [])
            }
            let supplements = (selected.training || selected.recovery)
                ? ((try? router.workoutSupplements()) ?? [:])
                : [:]
            let nutrition = selected.nutrition == .health
                ? (today?.cockpit.nutrition ?? (try? store.loadDailySummaries(days: 1, exactDay: nil).first?.nutrition))
                : nil
            let conditionsResult = Result { try router.healthConditions() }
            return (status, loadedConfig, workouts, result, nutrition, supplements, conditionsResult, trainingMetrics)
        }.value
        guard read == snapshotRead, selected == features else { return }
        if syncStatus != snapshot.0 { syncStatus = snapshot.0 }
        if let current = snapshot.1, config == startingConfig {
            let previousMirror = mirrorHealthGate.isEnabled
            if config != current { config = current }
            syncHealthBridgeGate(current)
            if previousMirror && !mirrorHealthGate.isEnabled {
                scheduleHealthBridgeTransition(mirror: false)
            }
        }
        var didChangeDisplay = forceRevisionBump || reportRevision == 0
        if recentWorkouts != snapshot.2 { recentWorkouts = snapshot.2; didChangeDisplay = true }
        if workoutSupplements != snapshot.5 { workoutSupplements = snapshot.5; didChangeDisplay = true }
        if case .success(let loadedConditions) = snapshot.6, conditionsSnapshot != loadedConditions {
            conditionsSnapshot = loadedConditions
            didChangeDisplay = true
        }
        if trainACWR != snapshot.7.acwr { trainACWR = snapshot.7.acwr }
        if trainPersonalRecords != snapshot.7.prs { trainPersonalRecords = snapshot.7.prs }
        if healthNutrition != snapshot.4 { healthNutrition = snapshot.4; didChangeDisplay = true }
        switch snapshot.3 {
        case .success(let today):
            if snapshotError != nil { snapshotError = nil; didChangeDisplay = true }
            if cockpit != today?.cockpit {
                cockpit = today?.cockpit
                recoveryExplanation = today.map { BallastPhysiologyEngine.explanation(for: $0.cockpit) }
                morningBrief = today.map { BallastAIService.deterministicMorningBrief(for: $0.cockpit) }
                didChangeDisplay = true
            }
            let nextHRV = today?.hrv ?? []
            let nextResting = today?.resting ?? []
            if hrvHistory != nextHRV { hrvHistory = nextHRV; didChangeDisplay = true }
            if restingHistory != nextResting { restingHistory = nextResting; didChangeDisplay = true }
        case .failure(let error):
            if snapshotError != error.localizedDescription {
                snapshotError = error.localizedDescription
                didChangeDisplay = true
            }
        }
        if didChangeDisplay { reportRevision += 1 }
    }

    private static func loadWebhookConfiguration(_ keychain: any KeychainStore) -> WebhookConfiguration {
        do {
            if let data = try keychain.data(forAccount: webhookConfigDefaultsKey) {
                if let saved = try? JSONDecoder().decode(WebhookConfiguration.self, from: data) { return saved }
                return try BulkheadHealthCodec.makeDecoder().decode(WebhookConfiguration.self, from: data)
            }
            if let data = UserDefaults.standard.data(forKey: webhookConfigDefaultsKey) {
                let settings = try BulkheadHealthCodec.makeDecoder().decode(WebhookConfiguration.self, from: data)
                try keychain.setData(data, forAccount: webhookConfigDefaultsKey)
                UserDefaults.standard.removeObject(forKey: webhookConfigDefaultsKey)
                return settings
            }
        } catch { return WebhookConfiguration() }
        return WebhookConfiguration()
    }
}
