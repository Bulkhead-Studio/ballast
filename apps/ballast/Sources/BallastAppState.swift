// BallastAppState — Scoped MainActor observable state coordinating BallastCommandRouter,
// HealthDeltaSyncEngine, Ballast Watch sync, Ballast MCP and workout completion.
// INVARIANT: All heavy HealthKit, NSFileCoordinator, AI, and network work executes off-main;
// raw webhook secrets stay exclusively in KeychainStore and are never mirrored into UserDefaults.
// WHY: Keeps UI updates at 120Hz with zero secret leakage and deterministic background/unlock handoffs.

import Foundation
import Observation
import Synchronization
import UIKit
import BulkheadCore
import BulkheadHealth

@MainActor
@Observable
final class BallastAppState {
    private static let webhookConfigDefaultsKey = "ballast.webhook.config.v1"

    struct PresentedLift: Identifiable, Hashable {
        let id: UUID
    }

    // Navigation & Scoped State
    var selectedTab: BallastTab = .today
    var sheet: BallastSheet?
    var presentedLift: PresentedLift?
    var activeLiftEntry: TrainingEntry? {
        training.entries.first { $0.lift?.active == true }
    }
    func openActiveLift(_ sessionID: UUID) {
        presentedLift = PresentedLift(id: sessionID)
    }
    private static let endedCompanionsDefaultsKey = "ballast.lift.endedCompanions.v1"
    private var endedCompanionHistory: [CompanionOutcome] = {
        guard let data = UserDefaults.standard.data(forKey: "ballast.lift.endedCompanions.v1"),
              let decoded = try? JSONDecoder().decode([CompanionOutcome].self, from: data) else {
            return []
        }
        return Array(decoded.suffix(8))
    }()
    private var pendingCardioLaunch: WatchCardioLaunch?
    private var configMutationTask: Task<Void, Never>?
    private var hasLoadedTraining = false
    private var pendingRecorderRestore = false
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
    var trainACWR: EWMAACWRAssessment?
    var trainPersonalRecords: [CardioPersonalRecord] = []
    var conditionsSnapshot: HealthConditionsSnapshot = .empty
    var morningBrief: BallastMorningBrief?
    var syncStatus: SyncStatusRecord = SyncStatusRecord()
    var recentWorkouts: [WorkoutDeltaRecord] = []
    var workoutSupplements: [UUID: WorkoutSupplement] = [:]
    var healthNutrition: NutritionSummary?
    private(set) var hrvHistory: [Double?] = []
    private(set) var restingHistory: [Double?] = []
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

    // Watch plans
    private let liftLink = LiftLink()
    private var watchPacketTask: Task<Void, Never>?
    private(set) var wrist: WatchReport?
    private(set) var isWatchAppAvailable = false
    var training = TrainingCalendar()
    var trainingFocus: TrainingSlot?
    var trainingRequests: [TrainingRequest] = []
    var trainingUnreadable = 0
    var trainingReviewCount: Int { trainingRequests.count }
    private var calendarRead = 0
    let trainingDeviceID: UUID
    var trainingError: String?
    var trainingSchedule: [TrainingSession] {
        TrainingSession.upcomingSchedule(entries: training.entries, watch: [], features: features)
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
    private let watchScheduler: BallastWatchOwnedScheduler
    private let inboxProcessor: WorkoutInboxProcessor
    private let cloudKitCoordinator: LiveCloudKitPushCoordinator
    private let syncEngine: HealthDeltaSyncEngine

    private var didBootstrap = false
    private var trendsWindowDays: Int = 30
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
        self.watchScheduler = BallastWatchOwnedScheduler()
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
            if !LiftHealthRecorder.shared.hasPendingRecoveryMarker {
                LiftHealthRecorder.shared.markRestoredWithoutActiveLift()
            }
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
        liftLink.activate(
            { [weak self] data in Task { await self?.receiveWatch(data) } },
            livePacket: { [weak self] packet in self?.enqueueWatchCompanionPacket(packet) },
            watchStateChange: { [weak self] in
                guard let self else { return }
                let available = self.liftLink.isWatchAppAvailable
                if self.isWatchAppAvailable != available { self.isWatchAppAvailable = available }
                if available && self.hasLoadedTraining { try? self.publishWatch() }
            },
            reachable: { [weak self] in
                guard let self, let launch = self.pendingCardioLaunch,
                      abs(launch.createdAt.timeIntervalSinceNow) <= 120 else { return }
                self.liftLink.sendPacket(.cardioLaunch(launch))
            }
        )
        isWatchAppAvailable = liftLink.isWatchAppAvailable
        LiftHealthRecorder.shared.onWatchCommand = { [weak self] packet in
            self?.enqueueWatchCompanionPacket(packet)
        }
        LiftHealthRecorder.shared.onNeedCompanionEnd = { [weak self] exec, finishedAt, discarded in
            self?.notifyCompanionLiftEnded(execution: exec, finishedAt: finishedAt, discarded: discarded)
        }
        try? publishWatch()
        if !inAppAgentEnabled || !features.training { await setReviewEnabled(false) }
        await webhookDispatcher.selectFeatures(features)
        await webhookDispatcher.setReviewSince(reviewSince)
        if !config.scopes.privateWebhooks || !features.training {
            await webhookDispatcher.updateConfiguration(.init())
        } else { await webhookDispatcher.updateConfiguration(Self.loadWebhookConfiguration(keychain)) }
        async let health: Void = restoreSelectedHealth()
        if features.training || config.aiEnabled || LiftHealthRecorder.shared.hasPendingRecoveryMarker {
            await refreshTraining()
        }
        if features.strength || LiftHealthRecorder.shared.hasPendingRecoveryMarker {
            if hasLoadedTraining {
                pendingRecorderRestore = false
                await LiftHealthRecorder.shared.restore(in: training)
            } else {
                // Keep pendingMirroredSession buffered until a real calendar snapshot loads (never discard on empty default).
                pendingRecorderRestore = true
            }
            if features.strength, let active = activeLiftEntry {
                selectedTab = .train
                if active.lift?.owner == .phone, presentedLift == nil {
                    presentedLift = PresentedLift(id: active.id)
                }
            }
        } else {
            LiftHealthRecorder.shared.markRestoredWithoutActiveLift()
        }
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
            if features.training || config.aiEnabled || pendingRecorderRestore || LiftHealthRecorder.shared.hasPendingRecoveryMarker {
                await refreshTraining()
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
        recordHealthResult(await syncEngine.syncNow(dailyLookbackDays: nil, preferBackgroundWebhook: true))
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
                if patch.maxHeartRateBPM != nil { try? publishWatch() }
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
        if report != nil { trendsRevision = version }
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
        guard features.training || config.aiEnabled || pendingRecorderRestore || LiftHealthRecorder.shared.hasPendingRecoveryMarker else { return }
        do {
            let report = try await inboxProcessor.processInbox()
            if let message = report.failedIDs.values.first { trainingError = message }
        } catch is CancellationError { return }
        catch { trainingError = error.localizedDescription }
        await readTraining()
    }

    func saveTraining(_ actions: [TrainingAction], baseRevision: Int, library: StrengthLibrary? = nil) async throws {
        do {
            try await inboxProcessor.save(actions, baseRevision: baseRevision, library: library, pinNew: true)
        } catch {
            await readTraining()
            throw error
        }
        await readTraining()
    }

    func prepareWatch(sessionID: UUID, revision: Int) async throws {
        guard let wrist, wrist.active == nil else { throw CocoaError(.featureUnsupported) }
        try await performLift(.init(sessionID: sessionID, revision: revision, action: .prepareWatch(wrist.device)))
        try publishWatch()
    }

    func awaitWatchActivation() async {
        await liftLink.awaitActivation()
        let available = liftLink.isWatchAppAvailable
        if isWatchAppAvailable != available { isWatchAppAvailable = available }
    }

    func retryWatch() {
        liftLink.refresh()
    }

    private func publishWatch() throws {
        guard ownsCalendar else { return }
        let current = wrist.flatMap { report in
            training.entries.first { $0.lift?.watchID == report.device && $0.lift?.finishedAt == nil }
        }
        let offer = current.flatMap { WatchOffer($0, library: training.strengthLibrary) }
        let released = wrist?.active.flatMap { id in
            training.entries.contains { $0.lift?.id == id && $0.lift?.finishedAt != nil } ? id : nil
        }
        let liveLift = activeLiftEntry.flatMap { PhoneLiveLift.make(from: $0, library: training.strengthLibrary) }
        let activeLaunch = pendingCardioLaunch.flatMap { abs($0.createdAt.timeIntervalSinceNow) <= 120 ? $0 : nil }
        try liftLink.publish(PhoneReport(
            offer: (features.strength || wrist?.active == offer?.execution) ? offer : nil,
            released: released,
            features: features,
            training: training,
            liveLift: liveLift,
            endedCompanions: endedCompanionHistory,
            cardioLaunch: activeLaunch,
            maxHeartRateBPM: resolvedWatchMaxHeartRateBPM,
            restingHeartRateBPM: resolvedWatchRestingHeartRateBPM
        ))
    }

    func launchCardioOnWatch(entry: TrainingEntry?, activity: String, title: String, indoor: Bool) async throws {
        let plan = entry.flatMap { WatchRunPlan.plan(for: $0.slot) }
        let launch = WatchCardioLaunch(
            plannedSlotID: entry?.id,
            activity: activity,
            title: title,
            indoor: indoor,
            plan: plan
        )
        pendingCardioLaunch = launch
        try? publishWatch()
        liftLink.sendPacket(.cardioLaunch(launch))
        try await LiftHealthRecorder.shared.startCardioOnWatch(activity: activity, indoor: indoor)
        liftLink.sendPacket(.cardioLaunch(launch))
    }

    func notifyCompanionLiftEnded(execution: UUID, finishedAt: Date?, discarded: Bool) {
        let outcome = CompanionOutcome(execution: execution, finishedAt: finishedAt, endedAt: Date(), discarded: discarded)
        endedCompanionHistory.removeAll { $0.execution == execution }
        endedCompanionHistory.append(outcome)
        if endedCompanionHistory.count > 8 {
            endedCompanionHistory = Array(endedCompanionHistory.suffix(8))
        }
        if let encoded = try? JSONEncoder().encode(endedCompanionHistory) {
            UserDefaults.standard.set(encoded, forKey: Self.endedCompanionsDefaultsKey)
        }
        if discarded {
            liftLink.sendPacket(.discard(execution: execution))
        } else {
            liftLink.sendPacket(.finish(execution: execution, at: finishedAt ?? .now))
        }
        try? publishWatch()
    }

    private func syncActiveCompanionSnapshot() {
        if let entry = activeLiftEntry,
           let snapshot = PhoneLiveLift.make(from: entry, library: training.strengthLibrary) {
            let packet = LiftMirrorPacket.snapshot(snapshot)
            LiftHealthRecorder.shared.sendToWatch(packet)
            liftLink.sendPacket(packet)
        }
        try? publishWatch()
    }

    @discardableResult
    func enqueueWatchCompanionPacket(_ packet: LiftMirrorPacket) -> Task<Void, Never> {
        let previous = watchPacketTask
        let next = Task { @MainActor [weak self] in
            await previous?.value
            await self?.handleWatchCompanionPacket(packet)
        }
        watchPacketTask = next
        return next
    }

    private func handleWatchCompanionPacket(_ packet: LiftMirrorPacket) async {
        switch packet {
        case .logCurrentSet(let execution, let targetID, let commandID):
            guard let entry = training.entries.first(where: { $0.lift?.id == execution && $0.lift?.owner == .phone && $0.lift?.active == true }),
                  let log = entry.lift,
                  let target = log.remaining.first(where: { $0.id == targetID }) else { return }
            let library = training.strengthLibrary
            let sides: [SetSegment.Side?] = library.variant(target.exercise.variantID)?.measure == .eachSide ? [.left, .right] : [nil]
            let segments = sides.map { SetSegment(load: target.exercise.load, count: target.exercise.seconds ?? target.exercise.minReps, side: $0) }
            let result = SetPerformance(segments: segments, kind: log.pendingSetKind(for: target))
            try? await performLift(.init(id: commandID, sessionID: entry.id, revision: training.revision, action: .recordSet(target.id, result)))
        case .logEditedSet(let execution, let targetID, let editedLoad, let editedCount, let commandID):
            guard let entry = training.entries.first(where: { $0.lift?.id == execution && $0.lift?.owner == .phone && $0.lift?.active == true }),
                  let log = entry.lift,
                  let target = log.remaining.first(where: { $0.id == targetID }) else { return }
            let library = training.strengthLibrary
            let variant = library.variant(target.exercise.variantID)
            let isTimed = target.exercise.seconds != nil
            let clampedCount = max(1, min(isTimed ? 86_400 : 1_000, editedCount))
            let resolvedLoad: Double?
            if variant?.kind == .bodyweight {
                resolvedLoad = nil
            } else if let editedLoad, editedLoad.isFinite, editedLoad >= 0, editedLoad <= 2_500 {
                resolvedLoad = editedLoad
            } else {
                resolvedLoad = target.exercise.load
            }
            let sides: [SetSegment.Side?] = variant?.measure == .eachSide ? [.left, .right] : [nil]
            let segments = sides.map { SetSegment(load: resolvedLoad, count: clampedCount, side: $0) }
            let result = SetPerformance(segments: segments, kind: log.pendingSetKind(for: target))
            try? await performLift(.init(id: commandID, sessionID: entry.id, revision: training.revision, action: .recordSet(target.id, result)))
        case .skipCurrentSet(let execution, let targetID, let commandID):
            guard let entry = training.entries.first(where: { $0.lift?.id == execution && $0.lift?.owner == .phone && $0.lift?.active == true }),
                  let log = entry.lift,
                  log.remaining.contains(where: { $0.id == targetID }) else { return }
            try? await performLift(.init(id: commandID, sessionID: entry.id, revision: training.revision, action: .skipSet(targetID)))
        case .endRest(let execution, let commandID, let expectedRestUntil):
            guard let entry = training.entries.first(where: { $0.lift?.id == execution && $0.lift?.owner == .phone && $0.lift?.active == true }),
                  let log = entry.lift,
                  expectedRestUntil == nil || log.restUntil == expectedRestUntil else { return }
            try? await performLift(.init(id: commandID, sessionID: entry.id, revision: training.revision, action: .endRest))
        case .skipRest(let execution, let targetID, let commandID):
            guard let entry = training.entries.first(where: { $0.lift?.id == execution && $0.lift?.owner == .phone && $0.lift?.active == true }),
                  let log = entry.lift,
                  log.restUntil != nil,
                  targetID == nil || log.remaining.first?.id == targetID else { return }
            try? await performLift(.init(id: commandID, sessionID: entry.id, revision: training.revision, action: .endRest))
        case .adjustRest(let execution, let targetID, let deltaSeconds, let commandID):
            guard let entry = training.entries.first(where: { $0.lift?.id == execution && $0.lift?.owner == .phone && $0.lift?.active == true }),
                  let log = entry.lift,
                  log.restUntil != nil,
                  targetID == nil || log.remaining.first?.id == targetID else { return }
            try? await performLift(.init(id: commandID, sessionID: entry.id, revision: training.revision, action: .adjustRest(seconds: deltaSeconds)))
        case .healthUnavailable(let execution):
            await LiftHealthRecorder.shared.handleWatchHealthUnavailable(execution: execution)
        case .watchEndedLocally(let execution):
            LiftHealthRecorder.shared.handleWatchEndedLocally(execution: execution)
        case .metrics, .snapshot, .finish, .discard, .cardioLaunch:
            break
        }
    }

    private func receiveWatch(_ data: Data?) async {
        guard let data, data.count < 64_000, let report = try? JSONDecoder().decode(WatchReport.self, from: data)
        else { wrist = nil; return }
        wrist = report
        if let unavailableExec = report.companionUnavailable {
            await LiftHealthRecorder.shared.handleWatchHealthUnavailable(execution: unavailableExec)
        }
        if let endedLocalExec = report.watchEndedLocally {
            LiftHealthRecorder.shared.handleWatchEndedLocally(execution: endedLocalExec)
        }
        do {
            // Existing reservations must drain even when new lifts are disabled.
            // receive validates both the Watch and execution before persisting a batch.
            if let batch = report.batch {
                do { try await inboxProcessor.receive(batch) }
                catch {
                    // An empty cancellation may already be durable even though its reply was lost.
                    let router = commandRouter
                    let snapshot = try await Task.detached { try router.trainingCalendar() }.value
                    guard batch.isCancellation, snapshot.ownerID == trainingDeviceID,
                          !snapshot.entries.contains(where: { $0.lift?.id == batch.execution }) else { throw error }
                }
            }
            await readTraining()
            if let batch = report.batch, batch.isCancellation {
                let liveLift = activeLiftEntry.flatMap { PhoneLiveLift.make(from: $0, library: training.strengthLibrary) }
                let activeLaunch = pendingCardioLaunch.flatMap { abs($0.createdAt.timeIntervalSinceNow) <= 120 ? $0 : nil }
                try liftLink.publish(PhoneReport(
                    offer: nil,
                    released: batch.execution,
                    features: features,
                    training: training,
                    liveLift: liveLift,
                    endedCompanions: endedCompanionHistory,
                    cardioLaunch: activeLaunch,
                    maxHeartRateBPM: resolvedWatchMaxHeartRateBPM,
                    restingHeartRateBPM: resolvedWatchRestingHeartRateBPM
                ))
            } else {
                try publishWatch()
            }
        } catch { trainingError = error.localizedDescription }
    }

    func performLift(_ operation: LiftOperation) async throws {
        do {
            let snapshot = try await inboxProcessor.performLift(operation)
            if snapshot.revision >= training.revision {
                calendarRead += 1
                training = snapshot
                syncActiveCompanionSnapshot()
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
            if pendingRecorderRestore {
                pendingRecorderRestore = false
                await LiftHealthRecorder.shared.restore(in: training)
            }
            try? publishWatch()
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
        if features.training || config.aiEnabled || pendingRecorderRestore || LiftHealthRecorder.shared.hasPendingRecoveryMarker {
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
        let previousWatchMaxHR = resolvedWatchMaxHeartRateBPM
        let previousWatchRestingHR = resolvedWatchRestingHeartRateBPM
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
        if hasLoadedTraining,
           resolvedWatchMaxHeartRateBPM != previousWatchMaxHR || resolvedWatchRestingHeartRateBPM != previousWatchRestingHR {
            try? publishWatch()
        }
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
