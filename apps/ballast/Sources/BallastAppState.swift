// BallastAppState — Own HealthKit observation, MCP authorization and WorkoutKit delivery.
// INVARIANT: The iPhone controls each grant. A queued change is never proof of delivery.
// WHY: Background sync and the single foreground screen use the same coordinator.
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
    private struct BridgeEndpoint: Codable {
        let configuration: WebhookConfiguration
    }

    private var configMutationTask: Task<Void, Never>?
    private let features = BallastFeatures.bridge
    private let healthSource = LiveHealthKitDataSource()
    private(set) var config = BallastConfig()
    private(set) var ready = false
    private(set) var activity: [ClientActivity] = []
    private(set) var handoffError: String?
    private(set) var bridgeError: String?
    private(set) var isSaving = false
    private(set) var isRequestingWatch = false
    var finishesOnly = true
    var lastFinish: Date?
    var isConnected: Bool { healthSetup == .reviewed || healthSetup == .reviewChanges }
    var syncStatus = SyncStatusRecord()
    private(set) var healthSetup: HealthSetup?
    private(set) var healthError: String?
    private(set) var waitingForUnlock = false
    var isSyncing = false
    private(set) var confirmedSync: Date?
    var statusMessage: String?
    let containerURL: URL
    let isICloudContainer: Bool
    var cloudKitResult: CloudKitPushResult = CloudKitPushResult(state: .disabled, detail: "Checking iCloud...")

    // Apple Watch WorkoutKit plans (native cardio/running/circuits)
    private(set) var watchAuthState: WatchSchedulerAuthState = .notDetermined
    private(set) var scheduledWatchPlans: [ScheduledWatchPlanSummary] = []
    var training = TrainingCalendar()
    var trainingRequests: [TrainingRequest] = []
    var trainingUnreadable = 0
    private var calendarRead = 0
    let trainingDeviceID: UUID
    var trainingError: String?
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
    let mac: MacCompanion
    private let containerStore: CoordinatedContainerFileStore
    private let localStateURL: URL
    let commandRouter: BallastCommandRouter
    private let anchorStore: FileAnchorStore
    private let keychain: SecurityKeychainStore
    let webhookDispatcher: WebhookDispatcher
    private let watchScheduler: LiveWorkoutKitScheduler
    private let inboxProcessor: WorkoutInboxProcessor
    private let cloudKitCoordinator: LiveCloudKitPushCoordinator
    private let syncEngine: HealthDeltaSyncEngine

    private var didBootstrap = false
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
        self.localStateURL = localDir
        // HealthKit anchors and their cache must keep the same identity if iCloud is unavailable.
        let resolvedHealthCache = healthCacheURL ?? appSupport.appendingPathComponent("BallastHealthCache", isDirectory: true)
        self.containerStore = CoordinatedContainerFileStore(
            rootURL: resolved.url,
            healthCacheURL: resolvedHealthCache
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
        let key = "ballast.training.device"
        let device = UserDefaults.standard.string(forKey: key).flatMap(UUID.init(uuidString:)) ?? UUID()
        UserDefaults.standard.set(device.uuidString, forKey: key)
        self.trainingDeviceID = device
        self.mac = MacCompanion(transfer: MacTransfer(store: containerStore, device: device))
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

    var agents: [AgentGrant] {
        (training.agentGrants ?? [:]).values.filter { $0.agentID != AgentGrant.builtInID && $0.bridgePrepared == true }
            .sorted { $0.agentID < $1.agentID }
    }

    var upcoming: [TrainingSession] {
        TrainingSession.upcomingSchedule(entries: training.entries, watch: scheduledWatchPlans, features: features)
            .filter { $0.isUpcoming(at: .now) }
    }

    func bootstrap() async {
        guard !didBootstrap else { return }
        didBootstrap = true
        await transferAccessories()
        await healthSource.configure(features: features)
        await webhookDispatcher.selectFeatures(features)
        await restoreConfiguration()
        if bridgeError == nil { await restoreHealth() }
        await readTraining()
        ready = true
        await refreshTraining()
        if bridgeError == nil { _ = await consumeAgentSync() }
        await setUpNotifications()
    }

    private func transferAccessories() async {
        do {
            try await Task.detached(priority: .utility) { try TareHandoff.exportIfNeeded() }.value
            handoffError = nil
        } catch {
            handoffError = "Couldn’t transfer scale settings to Tare. Unlock this iPhone and retry."
        }
        await AccessoryMigration.retireNotifications()
    }

    // Preserve the existing external opt-in and grants. Never infer a principal from an old global switch.
    nonisolated static func restoreBridge(_ router: BallastCommandRouter, using processor: WorkoutInboxProcessor) async throws -> BallastConfig {
        // Calendar and config arrive independently. Retry any outstanding grant migration.
        try await processor.prepareBridgeGrants()
        let prior = try router.getConfig()
        guard prior.features != .bridge || prior.scopes.openMCPAccess || prior.scopes.strength ||
                prior.scopes.journal || prior.aiMode != .off else { return prior }
        return try router.updateConfig(.init(
            journalScope: false, strengthScope: false,
            privateWebhooksScope: prior.features == .bridge ? nil : false, openMCPAccessScope: false,
            aiMode: .off, features: .bridge
        ))
    }

    nonisolated static func prepareDeviceStorage(_ store: CoordinatedContainerFileStore, localState: URL) throws {
        // Only the rebuildable Health cache, anchors and webhook queue stay out of backups.
        // Never exclude the calendar, permissions or supplemental records in the shared root.
        let folders = store.hasSeparateHealthCache ? [localState, store.healthCacheURL] : [localState]
        for var folder in folders {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var flags = URLResourceValues()
            flags.isExcludedFromBackup = true
            try folder.setResourceValues(flags)
        }
        try store.migrateLegacyHealthCacheIfNeeded()
    }

    private func restoreConfiguration() async {
        let router = commandRouter, store = containerStore, processor = inboxProcessor, localState = localStateURL
        do {
            let current = try await Task.detached(priority: .userInitiated) {
                try await Self.restoreBridge(router, using: processor)
            }.value
            config = current
            // Read any pre-split cache into local storage before retiring its iCloud copy.
            try await Task.detached(priority: .utility) {
                try Self.prepareDeviceStorage(store, localState: localState)
            }.value
            bridgeError = nil
        } catch {
            mac.pause()
            await readTraining()
            bridgeError = ownsCalendar ? "Couldn’t open the private store. Check iCloud and retry." :
                "Another iPhone manages this schedule. Transfer ownership to continue."
        }
        if !config.scopes.privateWebhooks {
            webhookEnabled = false
            await webhookDispatcher.updateConfiguration(.init())
        }
    }

    private func setUpNotifications() async {
        guard config.scopes.ballastMCP, isICloudContainer else {
            cloudKitResult = .init(state: .disabled, detail: "Off")
            await syncEngine.setCloudKitSubscriptionActive(false)
            return
        }
        let result = await cloudKitCoordinator.ensurePrivateSubscription()
        guard config.scopes.ballastMCP else { return }
        cloudKitResult = result
        await syncEngine.setCloudKitSubscriptionActive(result.state == .active)
    }

    private func restoreHealth() async {
        let store = containerStore
        healthSetup = await syncEngine.resumeObserversIfConnected { [weak self] outcome in
            await self?.refreshAfterObserver(outcome)
        }
        if let last = await Task.detached(priority: .utility, operation: { try? store.loadSyncStatus() }).value {
            syncStatus = last
            healthError = last.lastError
            waitingForUnlock = last.wasDatabaseInaccessible
        }
    }

    func onBecomeActive() async {
        guard ready, !isSaving else { return }
        if handoffError != nil { await transferAccessories() }
        if bridgeError != nil {
            await restoreConfiguration()
            if bridgeError == nil { await restoreHealth(); await setUpNotifications() }
        }
        guard bridgeError == nil else { return }
        if config.scopes.privateWebhooks && webhookEnabled {
            _ = await webhookDispatcher.flushQueue()
            lastFinish = await webhookDispatcher.lastSent()
        }
        if !isConnected { await restoreHealth() }
        if await consumeAgentSync() { return }
        if isConnected, let outcome = await syncEngine.retryIfNeededOnUnlock() {
            await recordHealthResult(outcome)
            await refreshAfterSync()
        } else {
            await refreshTraining()
        }
    }

    func onProtectedDataAvailable() async {
        guard ready else { return }
        if handoffError != nil { await transferAccessories() }
        if healthSetup == .locked { await restoreHealth() }
        if await consumeAgentSync() { return }
        if let outcome = await syncEngine.retryIfNeededOnUnlock() {
            await recordHealthResult(outcome)
            await refreshAfterSync()
        }
    }

    func handleDeepLink(_ url: URL) async {
        guard url.scheme == "ballast", url.host == "sync" else { return }
        await refresh()
    }

    func refresh() async {
        if bridgeError != nil {
            await restoreConfiguration()
            if bridgeError == nil { await restoreHealth(); await setUpNotifications() }
        }
        if handoffError != nil { await transferAccessories() }
        guard bridgeError == nil else { return }
        if isConnected { await syncNow() } else { await refreshTraining() }
    }

    func updateConfig(_ patch: BallastConfigPatch) async {
        await serializedConfigMutation { [self] in
            isSaving = true
            defer { isSaving = false }
            let router = commandRouter
            do {
                let updated = try await Task.detached(priority: .userInitiated) {
                    try router.updateConfig(patch)
                }.value
                config = updated
                if !updated.scopes.ballastMCP || !updated.scopes.macHealthBridge { mac.pause() }
                if patch.privateWebhooksScope == false {
                    webhookEnabled = false
                    _ = await saveWebhookSettings()
                    await webhookDispatcher.updateConfiguration(.init())
                }
                if patch.ballastMCPScope != nil {
                    await readTraining()
                    await checkMac()
                    await setUpNotifications()
                }
                if patch.watchDeliveryEnabled != nil { await refreshTraining() }
            } catch {
                statusMessage = "Couldn’t finish updating access. " + error.localizedDescription
            }
        }
    }

    func setMCPEnabled(_ enabled: Bool) async {
        guard !enabled || isICloudContainer else { return }
        if !enabled { mac.pause() }
        await updateConfig(.init(ballastMCPScope: enabled, macHealthBridgeScope: enabled, openMCPAccessScope: false))
    }

    func changeAgentAccess(for id: String, grant: AgentGrant?) async throws {
        mac.resetDelivery()
        try await inboxProcessor.setAgentGrant(agentID: id, grant: grant)
        await readTraining()
        await checkMac()
    }

    func changeMacPairing(code: String?) async {
        guard isICloudContainer, config.scopes.ballastMCP, ownsCalendar, bridgeError == nil,
              !isSaving, !mac.changing else { return }
        if let code, !config.scopes.macHealthBridge {
            guard case let .invitation(invite) = mac.link, invite.code == code else { return }
            await updateConfig(.init(macHealthBridgeScope: true))
            guard config.scopes.macHealthBridge else { return }
        }
        await mac.changePairing(code: code, processor: inboxProcessor)
        await readTraining()
        if mac.paired, code != nil, isConnected { await syncNow() }
    }

    private func inspectMac() async {
        guard isICloudContainer, config.scopes.ballastMCP, ownsCalendar, bridgeError == nil else {
            mac.pause()
            return
        }
        if UIApplication.shared.applicationState == .active {
            mac.observe { [weak self] in
                guard UIApplication.shared.applicationState == .active, self?.mac.changing == false else { return }
                await self?.checkMac(retry: false)
            }
        }
        await mac.reload()
    }

    func checkMac(retry: Bool = true) async {
        await inspectMac()
        guard mac.paired, isConnected, !isSyncing else { return }
        if mac.needsRefresh { await syncNow() }
        else if retry, !mac.isSending { mac.publish(syncStatus) }
    }

    func requestWatchSchedulingAccess() async {
        guard !isRequestingWatch else { return }
        isRequestingWatch = true
        defer { isRequestingWatch = false }
        watchAuthState = await watchScheduler.requestAuthorization()
        await refreshTraining()
    }

    func refreshTraining() async {
        guard bridgeError == nil else { return }
        do {
            let report = try await inboxProcessor.processInbox()
            trainingError = report.failedIDs.values.first
        } catch is CancellationError { return }
        catch { trainingError = error.localizedDescription }
        await refreshAfterSync()
    }

    func claimTraining() async throws {
        try await inboxProcessor.claimCalendar()
        await restoreConfiguration()
        await refreshAfterSync()
    }

    func undoTraining(_ revision: Int) async throws {
        try await inboxProcessor.revert(baseRevision: revision)
        await refreshAfterSync()
    }

    func review(_ request: TrainingRequest, approve: Bool) async throws {
        do { try await inboxProcessor.review(request.id, digest: request.digest, approve: approve) }
        catch { await readTraining(); throw error }
        await refreshAfterSync()
    }

    private func refreshAfterSync() async {
        await readTraining()
        watchAuthState = await watchScheduler.authorizationState()
        scheduledWatchPlans = watchAuthState == .authorized ? await watchScheduler.scheduledPlans() : []
        pendingWebhookCount = await webhookDispatcher.pendingDeliveries().count
    }

    private func readTraining() async {
        calendarRead += 1
        let generation = calendarRead
        let router = commandRouter
        do {
            let (calendar, mailbox, actions) = try await Task.detached(priority: .userInitiated) {
                let (calendar, mailbox) = try router.trainingReviewSnapshot()
                let actions = (calendar.agentGrants ?? [:]).values.flatMap { grant -> [ClientActivity] in
                    guard grant.agentID != AgentGrant.builtInID else { return [] }
                    return ((try? router.recentActivity(for: grant)) ?? []).map { ClientActivity(agent: grant.agentID, item: $0) }
                }
                return (calendar, mailbox, actions.sorted { $0.item.date > $1.item.date })
            }.value
            guard generation == calendarRead else { return }
            training = calendar
            trainingRequests = mailbox.requests
            trainingUnreadable = mailbox.unreadable
            activity = Array(actions.prefix(24))
        } catch { trainingError = error.localizedDescription }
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

    private func refreshAfterObserver(_ result: SyncRunOutcome) async {
        await recordHealthResult(result)
        guard UIApplication.shared.applicationState == .active else { return }
        await refreshAfterSync()
    }

    private func recordHealthResult(_ outcome: SyncRunOutcome, request: UUID? = nil) async {
        Task {
            pendingWebhookCount = await webhookDispatcher.pendingDeliveries().count
            lastFinish = await webhookDispatcher.lastSent()
        }
        let success = outcome.confirmation(after: syncStatus.lastSuccessAt)
        syncStatus = outcome.status
        waitingForUnlock = outcome.deferredUntilUnlock
        healthError = outcome.status.lastError
        if waitingForUnlock || healthError != nil || confirmedSync != syncStatus.lastSuccessAt {
            confirmedSync = nil
        }
        // Foreground actions remain interactive while the Mac connects. Background work
        // must finish within the OS wake or cancel alongside its parent task.
        if success != nil, let delivery = mac.publish(syncStatus, request: request),
           UIApplication.shared.applicationState != .active {
            await withTaskCancellationHandler { await delivery.value } onCancel: { delivery.cancel() }
        }
    }

    func performBackgroundRefresh() async {
        guard ready, isConnected else { return }
        await inspectMac()
        let request = mac.pending
        let outcome = await syncEngine.syncNow(dailyLookbackDays: nil, preferBackgroundWebhook: true)
        await recordHealthResult(outcome, request: request)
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
        await inspectMac()
        let router = commandRouter, device = trainingDeviceID
        let requested = await Task.detached {
            (try? router.needsAgentSync(deviceID: device)) == true
        }.value
        guard isConnected, !isSyncing else { return false }
        // A launch after a locked background wake has the durable status but no in-memory retry.
        let unlocked = waitingForUnlock && UIApplication.shared.isProtectedDataAvailable
        guard requested || mac.needsRefresh || unlocked else {
            if !mac.isSending { mac.publish(syncStatus) }
            return false
        }
        await syncNow()
        return true
    }

    func syncNow(requestAccess: Bool = false) async {
        guard (requestAccess || isConnected), !isSyncing, bridgeError == nil else { return }
        confirmedSync = nil
        isSyncing = true
        let request = mac.pending
        defer {
            isSyncing = false
            // A Mac request that arrived during this read still needs its own fresh result.
            if mac.needsRefresh, mac.pending != request {
                Task { await checkMac(retry: false) }
            }
        }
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
        let receipt = outcome.confirmation(after: syncStatus.lastSuccessAt)
        await recordHealthResult(outcome, request: request)
        await refreshAfterSync()
        if receipt == syncStatus.lastSuccessAt, healthError == nil, !waitingForUnlock {
            confirmedSync = receipt
        }
    }

    func openHealth() {
        if let url = URL(string: "x-apple-health://") { UIApplication.shared.open(url) }
    }

    // MARK: - Training

    var ownsCalendar: Bool { training.ownerID == nil || training.ownerID == trainingDeviceID }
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
            try keychain.setData(JSONEncoder().encode(BridgeEndpoint(configuration: webhookConfig)), forAccount: Self.webhookConfigDefaultsKey)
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

    static func loadWebhookConfiguration(_ keychain: any KeychainStore) -> WebhookConfiguration {
        do {
            let stored = try keychain.data(forAccount: webhookConfigDefaultsKey)
            guard let data = stored ?? UserDefaults.standard.data(forKey: webhookConfigDefaultsKey) else { return .init() }
            if let saved = try? JSONDecoder().decode(BridgeEndpoint.self, from: data) {
                return saved.configuration
            }
            // A combined-app endpoint never consented to the new Health categories.
            var previous = try (try? JSONDecoder().decode(WebhookConfiguration.self, from: data))
                ?? BulkheadHealthCodec.makeDecoder().decode(WebhookConfiguration.self, from: data)
            previous.isEnabled = false
            let paused = try JSONEncoder().encode(BridgeEndpoint(configuration: previous))
            try keychain.setData(paused, forAccount: webhookConfigDefaultsKey)
            UserDefaults.standard.removeObject(forKey: webhookConfigDefaultsKey)
            return previous
        } catch { return WebhookConfiguration() }
    }
}

struct ClientActivity: Identifiable, Sendable {
    var id: String { agent + "." + item.id }
    let agent: String
    let item: AgentActivity
}

extension SyncRunOutcome {
    // Failed, cancelled and deferred reads can carry forward an earlier timestamp.
    func confirmation(after previous: Date?) -> Date? {
        guard let success = status.lastSuccessAt, success > (previous ?? .distantPast),
              status.lastError == nil, !status.wasDatabaseInaccessible, !deferredUntilUnlock else { return nil }
        return success
    }
}
