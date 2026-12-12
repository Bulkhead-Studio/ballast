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
    var selectedTab: BallastTab = .today
    var sheet: BallastSheet?
    var config = BallastConfig() {
        didSet {
            // Includes changes synced from Shortcuts or Telegraph while Journal is open.
            if !config.scopes.journal && selectedTab == .journal { selectedTab = .today }
        }
    }

    var hasDailyData: Bool {
        guard let cockpit else { return false }
        return cockpit.recovery != nil || cockpit.sleep != nil || cockpit.strain.score > 0 ||
            cockpit.bodyComposition != nil || cockpit.nutrition != nil || !cockpit.healthMonitor.checks.isEmpty ||
            cockpit.stress != nil || cockpit.strain.workoutCount > 0
    }

    // Cockpit, Trends, Journal & Bounded AI Telemetry
    var cockpit: BallastCockpitSnapshot?
    var recoveryExplanation: RecoveryExplanation?
    var trendsReport: BallastTrendsReport?
    var journalEntries: [JournalEntry] = []
    var journalImpacts: [JournalTagImpact] = []
    var weightTagImpacts: [WeightTagImpact] = []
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
    var showsBody: Bool {
        isTareInstalled || cockpit?.bodyComposition != nil || cockpit?.bodyTrends?.trendWeightKg != nil
    }
    var showsNutrition: Bool {
        isGramInstalled || cockpit?.nutrition?.energyKcal != nil || cockpit?.nutrition?.proteinGrams != nil
    }

    // Container & CloudKit diagnostics
    let containerURL: URL
    let isICloudContainer: Bool
    var cloudKitResult: CloudKitPushResult = CloudKitPushResult(state: .disabled, detail: "Checking iCloud...")
    var watchAuthState: WatchSchedulerAuthState = .notDetermined

    // Watch plans
    var training = TrainingCalendar()
    var trainingFocus: TrainingSlot?
    var trainingRequests: [TrainingRequest] = []
    var trainingUnreadable = 0
    var trainingReviewCount: Int { trainingRequests.count }
    private var calendarRead = 0
    let trainingDeviceID: UUID
    var scheduledWatchPlans: [ScheduledWatchPlanSummary] = []
    var trainingError: String?
    var trainingSchedule: [TrainingSession] {
        TrainingSession.schedule(entries: training.entries, watch: scheduledWatchPlans)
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
    private var snapshotRead = 0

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
        let key = "ballast.training.device"
        let device = UserDefaults.standard.string(forKey: key).flatMap(UUID.init(uuidString:)) ?? UUID()
        UserDefaults.standard.set(device.uuidString, forKey: key)
        self.trainingDeviceID = device
        self.inboxProcessor = WorkoutInboxProcessor(store: containerStore, scheduler: watchScheduler, deviceID: device)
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
        await syncEngine.resumeObserversIfConnected { [weak self] in
            await self?.refreshAfterObserver()
        }
        await refreshTraining()
        await refreshLocalSnapshot()
        cloudKitResult = await cloudKitCoordinator.ensurePrivateSubscription()
        await syncEngine.setCloudKitSubscriptionActive(cloudKitResult.state == .active)
        pendingWebhookCount = await webhookDispatcher.pendingDeliveries().count
    }

    private func refreshAfterObserver() async {
        guard UIApplication.shared.applicationState == .active else { return }
        await refreshLocalSnapshot()
    }

    func onBecomeActive() async {
        refreshSiblingDetection()
        aiAvailability = BallastAIService.availabilityReport()
        if await consumeAgentSync() { return }
        if let outcome = await syncEngine.retryIfNeededOnUnlock() {
            syncStatus = outcome.status
        } else {
            await refreshTraining()
        }
        _ = try? await dietaryProcessor.processInbox(gramInstalled: isGramInstalled)
        await refreshLocalSnapshot()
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

    func agentActivity(_ grant: TelegraphGrant) async -> [TelegraphActivity] {
        let router = commandRouter
        return await Task.detached { (try? router.recentActivity(for: grant)) ?? [] }.value
    }

    func handleDeepLink(_ url: URL) async {
        switch BallastRoute(url) {
        case .tab(let tab):
            sheet = nil
            selectedTab = tab == .journal && !config.scopes.journal ? .today : tab
        case .settings:
            sheet = .settings
        case .sync:
            sheet = nil
            selectedTab = .today
            await syncNow()
        case nil:
            break
        }
    }

    // MARK: - User Actions

    func authorizeMedicationsContext() async {
        do {
            try await syncEngine.requestMedicationPerObjectAuthorization()
            statusMessage = "Medications context updated"
            await syncNow()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func syncNow(requestAccess: Bool = false) async {
        guard !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }

        let outcome: SyncRunOutcome
        do {
            outcome = requestAccess ? try await syncEngine.connect() : await syncEngine.syncNow()
        } catch {
            statusMessage = error.localizedDescription
            return
        }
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
        if !hasDailyData && !outcome.deferredUntilUnlock && outcome.status.lastError == nil {
            statusMessage = "No data available yet. Check Ballast’s access in the Health app."
        }
        pendingWebhookCount = await webhookDispatcher.pendingDeliveries().count
    }

    func updateConfig(_ patch: BallastConfigPatch) async {
        do {
            let updated = try commandRouter.updateConfig(patch)
            config = updated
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
        guard days == trendsWindowDays, let report, report.vitals == nil || config.vitalsOutlierDiscovery else { return }
        trendsReport = report
    }

    func logJournalQuickInput(_ text: String) async throws {
        let day = BulkheadHealthCodec.dayString(from: Date())
        let parsed = await aiService.parseJournalTags(from: text, mode: config.aiMode)
        _ = try commandRouter.logJournalEntry(day: day, tags: parsed.tags, note: parsed.note, mergeExisting: true)
        await refreshLocalSnapshot()
    }

    func toggleJournalTag(_ tag: String) async throws {
        try commandRouter.toggleJournalTag(tag)
        await refreshLocalSnapshot()
    }

    func askBoundedQuestion(_ question: String) async -> BallastEphemeralAnswer {
        await aiService.askBoundedQuestion(question, router: commandRouter, mode: config.aiMode)
    }

    func openBodyTrends() async {
        if isTareInstalled, let url = URL(string: "tare://trends"), await UIApplication.shared.open(url) { return }
        if let health = URL(string: "x-apple-health://") { await UIApplication.shared.open(health) }
    }

    func openSiblingVessel(_ scheme: String) {
        guard let url = URL(string: "\(scheme)://") else { return }
        UIApplication.shared.open(url)
    }

    // MARK: - Training

    var ownsCalendar: Bool { training.ownerID == nil || training.ownerID == trainingDeviceID }

    func authorizeWorkoutKit() async {
        watchAuthState = await watchScheduler.requestAuthorization()
        await refreshTraining()
    }

    func refreshTraining() async {
        do {
            let report = try await inboxProcessor.processInbox()
            if let message = report.failedIDs.values.first { trainingError = message }
        } catch is CancellationError { return }
        catch { trainingError = error.localizedDescription }
        await readTraining()
    }

    func saveTraining(_ actions: [TrainingAction], baseRevision: Int) async throws {
        do {
            try await inboxProcessor.save(actions, baseRevision: baseRevision)
        } catch {
            await readTraining()
            throw error
        }
        await readTraining()
    }

    func reviewTraining(_ request: TrainingRequest, approve: Bool) async throws {
        do {
            try await inboxProcessor.review(request.id, digest: request.digest, approve: approve)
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

    func changeAgentAccess(for agent: String, grant: TelegraphGrant?) async throws {
        try await inboxProcessor.setAgentGrant(agentID: agent, grant: grant)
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
                (try router.trainingCalendar(), try router.trainingMailbox())
            }.value
            let auth = await watchScheduler.authorizationState()
            let rows = auth == .authorized ? await watchScheduler.scheduledPlans() : []
            guard generation == calendarRead else { return }
            training = snapshot.0
            // Grant-bound changes are resolved by the coordinator. Only proposals need a review button.
            trainingRequests = snapshot.1.requests.filter { $0.grantID == nil }
            trainingUnreadable = snapshot.1.unreadable
            watchAuthState = auth
            scheduledWatchPlans = rows
        } catch { trainingError = error.localizedDescription }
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
        snapshotRead += 1
        let read = snapshotRead
        let store = containerStore
        let router = commandRouter
        let days = trendsWindowDays
        let snapshot = await Task.detached(priority: .userInitiated) {
            let status = (try? store.loadSyncStatus()) ?? SyncStatusRecord()
            let loadedConfig = (try? router.getConfig()) ?? BallastConfig()
            let workouts = (try? store.loadWorkouts(since: nil, activityType: nil, limit: 25)) ?? []
            let dailies = (try? store.loadDailySummaries(days: 1, exactDay: nil)) ?? []
            let computedCockpit = try? router.cockpitSnapshot()
            let computedExplain = try? router.explainRecovery()
            let computedTrends = try? router.trends(days: days)
            let loadedJournal = (try? router.journalEntries(days: 60)) ?? []
            let computedImpacts = (try? router.journalImpacts(days: 90)) ?? []
            let weightImpacts = (try? router.weightTagImpacts(days: 90)) ?? []
            return (status, loadedConfig, workouts, dailies.first, computedCockpit, computedExplain, computedTrends, loadedJournal, computedImpacts, weightImpacts)
        }.value

        guard read == snapshotRead else { return }
        syncStatus = snapshot.0
        config = snapshot.1
        recentWorkouts = snapshot.2
        latestDailySummary = snapshot.3
        cockpit = snapshot.4
        recoveryExplanation = snapshot.5
        if days == trendsWindowDays { trendsReport = snapshot.6 }
        journalEntries = snapshot.7
        journalImpacts = snapshot.8
        weightTagImpacts = snapshot.9

        await readTraining()
        if let computedCockpit = snapshot.4 {
            let brief = await aiService.generateMorningBrief(cockpit: computedCockpit, mode: snapshot.1.aiMode)
            if read == snapshotRead { morningBrief = brief }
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
