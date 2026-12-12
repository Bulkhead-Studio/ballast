// BallastAppState — Scoped MainActor observable state coordinating BallastCommandRouter,
// HealthDeltaSyncEngine, WorkoutKit, Ballast MCP and workout completion.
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
    var tabs: [BallastTab] { features.tabs(journal: config.scopes.journal) }
    var showScale = false
    var scaleTrends = false
    var externalAgentsEnabled: Bool { config.scopes.ballastMCP }
    var inAppAgentEnabled: Bool { config.aiMode != .off }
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

    // Cockpit, Trends, Journal & Bounded AI Telemetry
    var cockpit: BallastCockpitSnapshot?
    var recoveryExplanation: RecoveryExplanation?
    var trendsReport: BallastTrendsReport?
    var journalEntries: [JournalEntry] = []
    var journalImpacts: [JournalTagImpact] = []
    var weightTagImpacts: [WeightTagImpact] = []
    var morningBrief: BallastMorningBrief?
    var syncStatus: SyncStatusRecord = SyncStatusRecord()
    var recentWorkouts: [WorkoutDeltaRecord] = []
    var latestDailySummary: DailyHealthSummary?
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
    var watchAuthState: WatchSchedulerAuthState = .notDetermined

    // Watch plans
    private let liftLink = LiftLink()
    private(set) var wrist: WatchReport?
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
        TrainingSession.schedule(entries: training.entries.filter { features.allows($0.slot) },
                                 watch: features.running ? scheduledWatchPlans : [])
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
    let commandRouter: BallastCommandRouter
    let chatGPT = ChatGPTClient()
    private let anchorStore: FileAnchorStore
    private let keychain: SecurityKeychainStore
    let webhookDispatcher: WebhookDispatcher
    private let watchScheduler: LiveWorkoutKitScheduler
    private let inboxProcessor: WorkoutInboxProcessor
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
        config = (try? commandRouter.getConfig()) ?? BallastConfig()
        if let data = UserDefaults.standard.data(forKey: "ballast.features"),
           let local = try? JSONDecoder().decode(BallastFeatures.self, from: data), local.active {
            features = local
        }
        selectedTab = tabs.first ?? .today
        ready = true
        guard UserDefaults.standard.bool(forKey: "ballast.hasSeenWelcome") else { return }
        await activateFeatures()
    }

    enum FeatureError: LocalizedError {
        case activeLift
        var errorDescription: String? { "Finish the active lift before disabling strength." }
    }

    func selectFeatures(_ value: BallastFeatures) async throws {
        guard value.active else { throw CocoaError(.featureUnsupported) }
        if !value.strength && training.entries.contains(where: { $0.lift?.active == true }) {
            throw FeatureError.activeLift
        }
        let clearingRuns = features.running && !value.running
        let updated = try commandRouter.updateConfig(.init(features: value))
        UserDefaults.standard.set(try JSONEncoder().encode(value), forKey: "ballast.features")
        features = value
        config = updated
        snapshotRead += 1
        if !features.recovery {
            morningBrief = nil
            recoveryExplanation = nil
            journalEntries = []
            trendsReport = nil
            cockpit = nil
        }
        if clearingRuns && !features.training && !config.aiEnabled {
            do { _ = try await inboxProcessor.processInbox() }
            catch { trainingError = error.localizedDescription }
        }
        selectedTab = tabs.first ?? .today
        await activateFeatures()
    }

    private func activateFeatures() async {
        await healthSource.configure(features: features)
        if !features.usesHealthSummary { BallastAppDelegate.cancelBackgroundRefresh() }
        NutritionRuntime.setEnabled(features.nutrition == .points, agentsEnabled: config.aiEnabled)
        ScaleRuntime.setEnabled(features.scale)
        liftLink.activate { [weak self] data in Task { await self?.receiveWatch(data) } }
        try? publishWatch()
        if !inAppAgentEnabled || !features.training { await setReviewEnabled(false) }
        await webhookDispatcher.selectFeatures(features)
        await webhookDispatcher.setReviewSince(reviewSince)
        if !config.scopes.privateWebhooks || !features.training {
            await webhookDispatcher.updateConfiguration(.init())
        } else { await webhookDispatcher.updateConfiguration(Self.loadWebhookConfiguration(keychain)) }
        if features.usesHealthSummary { await restoreHealth() }
        if features.training || config.aiEnabled { await refreshTraining() }
        if features.strength {
            await LiftHealthRecorder.shared.restore(in: training)
            if training.entries.contains(where: { $0.lift?.active == true }) { selectedTab = .train }
        }
        if config.aiEnabled && isICloudContainer {
            cloudKitResult = await cloudKitCoordinator.ensurePrivateSubscription()
            await syncEngine.setCloudKitSubscriptionActive(cloudKitResult.state == .active)
        }
        pendingWebhookCount = await webhookDispatcher.pendingDeliveries().count
        drainReviews()
    }

    private func restoreHealth() async {
        healthSetup = nil
        waitingForUnlock = false
        healthError = nil
        let setup = await syncEngine.resumeObserversIfConnected { [weak self] result in
            await self?.refreshAfterObserver(result)
        }
        if setup == .firstRequest { healthSetup = setup }
        await refreshLocalSnapshot()
        guard healthSetup == nil else { return }
        healthSetup = setup
        // One bounded recovery on launch. No consent request, dietary writes or polling.
        if setup == .reviewed && !hasDailyData && !isSyncing && snapshotError == nil {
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
        await refreshLocalSnapshot()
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
        guard ready, UserDefaults.standard.bool(forKey: "ballast.hasSeenWelcome") else { return }
        if let current = try? commandRouter.getConfig() {
            if !current.scopes.privateWebhooks && config.scopes.privateWebhooks {
                webhookEnabled = false
                await webhookDispatcher.updateConfiguration(.init())
            }
            config = current
        }
        if features.scale { await ScaleRuntime.becameActive() }
        if features.nutrition == .points { NutritionRuntime.reconcile() }
        if config.scopes.privateWebhooks && features.training && webhookEnabled {
            _ = await webhookDispatcher.flushQueue()
            lastFinish = await webhookDispatcher.lastSent()
        }
        drainReviews()
        guard features.usesHealthSummary else { return }
        if healthSetup == .locked { await restoreHealth(); return }
        if await consumeAgentSync() { return }
        if let outcome = await syncEngine.retryIfNeededOnUnlock() {
            recordHealthResult(outcome)
        } else {
            await refreshTraining()
        }
        await refreshLocalSnapshot()
        pendingWebhookCount = await webhookDispatcher.pendingDeliveries().count
    }

    func onProtectedDataAvailable() async {
        guard ready else { return }
        NutritionRuntime.reconcile()
        guard features.usesHealthSummary else { return }
        if healthSetup == .locked { await restoreHealth(); return }
        guard let outcome = await syncEngine.retryIfNeededOnUnlock() else { return }
        recordHealthResult(outcome)
        await refreshLocalSnapshot()
    }

    func performBackgroundRefresh() async {
        guard ready, features.usesHealthSummary, UserDefaults.standard.bool(forKey: "ballast.hasSeenWelcome") else { return }
        recordHealthResult(await syncEngine.syncNow(dailyLookbackDays: nil, preferBackgroundWebhook: true))
        await refreshLocalSnapshot()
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
            if tab == .scale && features.scale && !tabs.contains(.scale) {
                scaleTrends = false
                showScale = true
            } else { selectedTab = tabs.contains(tab) ? tab : (tabs.first ?? .today) }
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
            let previousMode = config.aiMode
            let updated = try commandRouter.updateConfig(patch)
            config = updated
            if previousMode != updated.aiMode { await setReviewEnabled(false) }
            NutritionRuntime.setEnabled(features.nutrition == .points, agentsEnabled: config.aiEnabled)
            if !updated.scopes.privateWebhooks {
                if patch.privateWebhooksScope == false {
                    webhookEnabled = false
                    _ = await saveWebhookSettings()
                }
                await webhookDispatcher.updateConfiguration(.init())
            }
            if features.usesHealthSummary { await refreshLocalSnapshot() }
            else if config.aiEnabled { await readTraining() }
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
        let tags = BallastAIService.deterministicKeywordTags(from: text)
        _ = try commandRouter.logJournalEntry(day: day, tags: tags, note: text, mergeExisting: true)
        await refreshLocalSnapshot()
    }

    func toggleJournalTag(_ tag: String) async throws {
        try commandRouter.toggleJournalTag(tag)
        await refreshLocalSnapshot()
    }

    func openBodyTrends() async {
        if features.scale {
            scaleTrends = true
            showScale = true
        } else { openHealth() }
    }

    func openHealth() {
        if let url = URL(string: "x-apple-health://") { UIApplication.shared.open(url) }
    }

    // MARK: - Training

    var ownsCalendar: Bool { training.ownerID == nil || training.ownerID == trainingDeviceID }

    func authorizeWorkoutKit() async {
        watchAuthState = await watchScheduler.requestAuthorization()
        await refreshTraining()
    }

    func refreshTraining() async {
        guard features.training || config.aiEnabled else { return }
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

    func retryWatch() {
        liftLink.refresh()
    }

    private func publishWatch() throws {
        guard ownsCalendar, let wrist else { return }
        let current = training.entries.first { $0.lift?.watchID == wrist.device && $0.lift?.finishedAt == nil }
        let offer = current.flatMap { WatchOffer($0, library: training.strengthLibrary) }
        let released = wrist.active.flatMap { id in
            training.entries.contains { $0.lift?.id == id && $0.lift?.finishedAt != nil } ? id : nil
        }
        try liftLink.publish(PhoneReport(offer: (features.strength || wrist.active == offer?.execution) ? offer : nil, released: released, features: features, training: training))
    }

    private func receiveWatch(_ data: Data?) async {
        guard let data, data.count < 64_000, let report = try? JSONDecoder().decode(WatchReport.self, from: data)
        else { wrist = nil; return }
        wrist = report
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
                try liftLink.publish(PhoneReport(offer: nil, released: batch.execution, features: features, training: training))
            } else {
                try publishWatch()
            }
        } catch { trainingError = error.localizedDescription }
    }

    func performLift(_ operation: LiftOperation) async throws {
        do {
            try await inboxProcessor.performLift(operation)
            let router = commandRouter
            let snapshot = try await Task.detached(priority: .userInitiated) { try router.trainingCalendar() }.value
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
                (try router.trainingCalendar(), try router.trainingReviewMailbox())
            }.value
            let auth = await watchScheduler.authorizationState()
            let rows = auth == .authorized ? await watchScheduler.scheduledPlans() : []
            guard generation == calendarRead else { return }
            training = snapshot.0
            try? publishWatch()
            if features.strength && (webhookEnabled || reviewSince != nil) {
                handleFinishes(snapshot.0.entries.compactMap { WorkoutFinish($0) })
            }
            trainingRequests = snapshot.1.requests
            trainingUnreadable = snapshot.1.unreadable
            watchAuthState = auth
            scheduledWatchPlans = rows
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
            let cockpitResult = Result { try router.cockpitSnapshot() }
            let computedExplain = try? router.explainRecovery()
            let computedTrends = try? router.trends(days: days)
            let loadedJournal = (try? router.journalEntries(days: 60)) ?? []
            let computedImpacts = (try? router.journalImpacts(days: 90)) ?? []
            let weightImpacts = (try? router.weightTagImpacts(days: 90)) ?? []
            return (status, loadedConfig, workouts, dailies.first, cockpitResult, computedExplain, computedTrends, loadedJournal, computedImpacts, weightImpacts)
        }.value

        guard read == snapshotRead else { return }
        syncStatus = snapshot.0
        config = snapshot.1
        recentWorkouts = snapshot.2
        latestDailySummary = snapshot.3
        switch snapshot.4 {
        case .success(let loaded):
            snapshotError = nil
            cockpit = loaded
        case .failure(let error): snapshotError = error.localizedDescription
        }
        recoveryExplanation = snapshot.5
        if days == trendsWindowDays { trendsReport = snapshot.6 }
        journalEntries = snapshot.7
        journalImpacts = snapshot.8
        weightTagImpacts = snapshot.9

        if features.training || config.aiEnabled { await readTraining() }
        if features.recovery, case .success(let computedCockpit) = snapshot.4 {
            let brief = BallastAIService.deterministicMorningBrief(for: computedCockpit)
            if read == snapshotRead { morningBrief = brief }
        } else {
            morningBrief = nil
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
