// ScaleEngine.swift — Zero-battery CoreBluetooth State Restoration coordinator + HealthKit archive state.
// INVARIANT: Uses persistent pending central.connect(peripheral) with RestoreIdentifier — zero background polling/timers.
// WHY: Stays suspended at 0% CPU between weigh-ins, wakes silently when stepping on the scale, and re-arms on disconnect.

import BulkheadCore
import BulkheadSignals
import Foundation
@preconcurrency import CoreBluetooth
import Observation
import UIKit

@Observable
@MainActor
final class ScaleEngine: NSObject {
    static let shared = ScaleEngine()

    enum Phase: Equatable {
        case bluetoothOff
        case unauthorized
        case unpaired
        case pairing
        case armed
        case connecting
        case measuring
        case synced
        case heldForReview
        case syncFailed
    }

    private enum Keys {
        static let restoreID = "studio.bulkhead.tare.central.v2"
        static let scaleUUID = "tare.scaleUUID.v1"
        static let scaleMAC = "tare.scaleMAC.v1"
        static let driverID = "tare.driverID.v2"
        static let lastSaveEpoch = "tare.lastSaveEpoch.v1"
        static let lastSaveWeightKg = "tare.lastSaveWeightKg.v1"
        static let lastSaveImpedanceOhm = "tare.lastSaveImpedanceOhm.v1"
        static let pendingTargetFat = "tare.pendingTargetFat.v2"
    }

    private(set) var phase: Phase = .unpaired
    private(set) var liveWeightKg: Double?
    private(set) var liveImpedanceOhm: Int?
    private(set) var scaleMAC: String?
    private(set) var driverName: String = QNScaleDriver().displayName
    private(set) var weighIns: [HealthWeighIn] = []
    private(set) var archiveVersion: Int = 0
    private(set) var latestWaistEntry: (waistCm: Double, date: Date)?
    private(set) var latestBodyFatPercent: Double?
    private(set) var audit: HealthArchiveAudit = .empty
    private(set) var syncCount: Int = 0
    private(set) var holdCount: Int = 0
    private(set) var lastImpedanceDiagnostic: (weightKg: Double, impedanceOhm: Int)?
    private(set) var lastRSSIDbm: Int?
    private(set) var guardSettings: WeighInGuardSettings
    private(set) var heldWeighIns: [HeldWeighIn]
    private(set) var baselineHistory: [BaselineWeightPoint]
    private(set) var weightGoal: WeightGoal
    private(set) var outlierSettings: TrendOutlierSettings
    private(set) var latestSyncedAt: Date?
    @ObservationIgnored private var requestedOutlierSettings: TrendOutlierSettings
    @ObservationIgnored private var recomputeGeneration: UInt64 = 0
    @ObservationIgnored private(set) var trendRefresh: Task<Void, Never>?
    var pendingOpenHeldSheet: Bool = false
    var profile: UserProfile

    let health = HealthRepository()

    @ObservationIgnored private var cachedAnalyses: [ChartMetric: MetricTrendAnalysis] = [:]
    /// Precomputed `year * 100 + month` keys aligned 1:1 with `weighIns` (built off-main so Trends metric switching does 0 Calendar calls).
    @ObservationIgnored private(set) var weighInMonthKeys: [Int] = []
    @ObservationIgnored private(set) var monthLabelsByKey: [Int: String] = [:]
    @ObservationIgnored private var isBootstrapping = false
    @ObservationIgnored private var lastBootstrapCompletedAt: ContinuousClock.Instant?
    @ObservationIgnored private var isReloadingHealth = false
    @ObservationIgnored private var needsFollowUpReload = false
    @ObservationIgnored private var lastHealthReloadCompletedAt: ContinuousClock.Instant?

    private var central: CBCentralManager!
    private var armedPeripheral: CBPeripheral?
    private var activeDriver: any ScaleDriver = QNScaleDriver()
    private var activeSession: (any ScaleSession)?
    private var discoveredChars: [String: CBCharacteristic] = [:]
    private var sessionCommitted = false
    private var sessionRSSISamples: [Int] = []
    private var lastRSSIRequestEpoch: TimeInterval = 0
    private var inFlightApprovalIDs: Set<UUID> = []
    private var inFlightUndoIDs: Set<UUID> = []
    private var protectedDataObserver: NSObjectProtocol?
    private var bgTask: UIBackgroundTaskIdentifier = .invalid
    private var activeBgCommitCount = 0
    private var resetTransientPhaseWorkItem: DispatchWorkItem?
    #if DEBUG
    private var previewForcePaired = false
    #endif

    var currentGuardBand: WeighInGuardBand? {
        WeighInGuard.acceptedBand(
            baselineHistory: baselineHistory,
            referenceDate: Date(),
            settings: guardSettings
        )
    }

    var isPaired: Bool {
        #if DEBUG
        if previewForcePaired { return true }
        #endif
        return UserDefaults.standard.string(forKey: Keys.scaleUUID) != nil
    }

    var latestWeighIn: HealthWeighIn? { weighIns.first }

    var latestDeltaKg: Double? {
        guard weighIns.count >= 2 else { return nil }
        return weighIns[0].weightKg - weighIns[1].weightKg
    }

    /// O(1) access to the pre-warmed MetricTrendAnalysis for any metric (populated off-main during archive reloads).
    func trendAnalysis(for metric: ChartMetric) -> MetricTrendAnalysis {
        // Before the first archive arrives only an empty placeholder is needed.
        cachedAnalyses[metric] ?? BodyMeasurementTrendEngine.analyze([], metric: metric, outlierSettings: outlierSettings)
    }

    func setRobustTrendsEnabled(_ enabled: Bool) {
        updateOutlierSettings { $0.isEnabled = enabled }
    }

    func setOutlierOverride(_ override: OutlierOverride?, for date: Date) {
        updateOutlierSettings { $0.manualOverrides[BodyMeasurementTrendEngine.dayKey(for: date)] = override }
    }

    func clearAllOutlierOverrides() {
        updateOutlierSettings { $0.manualOverrides.removeAll() }
    }

    private func updateOutlierSettings(_ edit: (inout TrendOutlierSettings) -> Void) {
        // Rapid edits compose against the latest request while readers keep the last complete snapshot.
        var settings = requestedOutlierSettings
        edit(&settings)
        guard settings != requestedOutlierSettings else { return }
        requestedOutlierSettings = settings
        health.saveOutlierSettings(settings)
        recomputeGeneration &+= 1
        trendRefresh?.cancel()
        trendRefresh = Task { [weak self, entries = weighIns, settings, generation = recomputeGeneration] in
            guard !Task.isCancelled else { return }
            let analyses = await Task.detached(priority: .userInitiated) {
                BodyMeasurementTrendEngine.analyzeAll(entries.map(\.measurement), outlierSettings: settings)
            }.value
            guard let self, !Task.isCancelled, generation == self.recomputeGeneration else { return }
            self.cachedAnalyses = analyses
            self.outlierSettings = settings
            self.archiveVersion &+= 1
        }
    }

    private nonisolated static func computeMonthIndex(for entries: [HealthWeighIn]) -> (keys: [Int], labels: [Int: String]) {
        let cal = Calendar.current
        let fmt = DateFormatter()
        fmt.dateFormat = "MMM yyyy"
        var keys: [Int] = []
        keys.reserveCapacity(entries.count)
        var labels: [Int: String] = [:]
        for entry in entries {
            let comps = cal.dateComponents([.year, .month], from: entry.date)
            let key = (comps.year ?? 0) * 100 + (comps.month ?? 0)
            keys.append(key)
            if key > 0 && labels[key] == nil {
                labels[key] = fmt.string(from: entry.date)
            }
        }
        return (keys, labels)
    }

    private func applyArchiveSnapshot(
        entries: [HealthWeighIn],
        summary: HealthArchiveAudit,
        monthKeys: [Int],
        monthLabels: [Int: String]
    ) async {
        // Settings may change during the Health query or calculation. Reuse the fetched rows.
        var analyses: [ChartMetric: MetricTrendAnalysis]
        var generation: UInt64
        repeat {
            generation = recomputeGeneration
            analyses = await Task.detached(priority: .userInitiated) { [settings = requestedOutlierSettings] in
                BodyMeasurementTrendEngine.analyzeAll(entries.map(\.measurement), outlierSettings: settings)
            }.value
        } while generation != recomputeGeneration

        var foundWaist: (waistCm: Double, date: Date)?
        var foundFat: Double?
        for item in entries {
            if foundWaist == nil, let w = item.waistCm {
                foundWaist = (w, item.date)
            }
            if foundFat == nil, let f = item.bodyFatPercent {
                foundFat = f
            }
            if foundWaist != nil && foundFat != nil { break }
        }
        recomputeGeneration &+= 1
        trendRefresh?.cancel()
        cachedAnalyses = analyses
        outlierSettings = requestedOutlierSettings
        if let latestSyncedAt, let newest = entries.first, newest.date >= latestSyncedAt {
            self.latestSyncedAt = nil
        }
        weighInMonthKeys = monthKeys
        monthLabelsByKey = monthLabels
        latestWaistEntry = foundWaist
        latestBodyFatPercent = foundFat
        weighIns = entries
        audit = summary
        archiveVersion &+= 1
    }

    var currentSmartTapeEstimate: TapeBodyFatEstimate? {
        guard let latestWaist = latestWaistEntry else { return nil }
        return SmartBodyFat.estimate(
            waistCm: latestWaist.waistCm,
            heightCm: profile.heightCm,
            sex: profile.sex,
            neckCm: profile.calibrationNeckCm,
            hipCm: profile.calibrationHipCm
        )
    }

    /// Suggested calibration offset so Tare matches the most recent external app (e.g. Poise / Feelfit) in Apple Health.
    var suggestedExternalCalibration: (sourceName: String, targetFat: Double, newOffset: Double)? {
        guard let ext = audit.latestExternalFat ?? health.loadCachedExternalFat(),
              let diag = lastImpedanceDiagnostic,
              let offset = BodyComposition.calibrationOffset(
                targetFatPercent: ext.fatPercent,
                weightKg: diag.weightKg,
                impedanceOhm: diag.impedanceOhm,
                profile: profile
              ) else {
            return nil
        }
        guard abs(offset - profile.bodyFatOffsetPercent) >= 0.2 else { return nil }
        return (ext.sourceName, ext.fatPercent, offset)
    }

    /// Pending target fat % to lock automatically on the next barefoot weigh-in when no Ω is cached yet.
    var pendingTargetFatPercent: Double? {
        get {
            let v = UserDefaults.standard.double(forKey: Keys.pendingTargetFat)
            return v > 0 ? v : nil
        }
        set {
            if let v = newValue {
                UserDefaults.standard.set(v, forKey: Keys.pendingTargetFat)
            } else {
                UserDefaults.standard.removeObject(forKey: Keys.pendingTargetFat)
            }
        }
    }

    override init() {
        self.profile = health.loadCachedProfile()
        self.lastImpedanceDiagnostic = health.loadLastImpedance()
        self.lastRSSIDbm = health.loadLastRSSI()
        self.guardSettings = health.loadGuardSettings()
        self.heldWeighIns = health.loadHeldWeighIns()
        self.baselineHistory = health.loadBaselineHistory()
        self.weightGoal = health.loadWeightGoal()
        let settings = health.loadOutlierSettings()
        self.outlierSettings = settings
        self.requestedOutlierSettings = settings
        super.init()

        pruneExpiredHeldWeighIns()

        let savedDriver = ScaleDriverRegistry.driver(id: UserDefaults.standard.string(forKey: Keys.driverID))
        self.activeDriver = savedDriver
        self.driverName = savedDriver.displayName
        self.scaleMAC = UserDefaults.standard.string(forKey: Keys.scaleMAC)
        self.phase = isPaired ? .armed : .unpaired

        // INVARIANT: Synchronous instantiation inside AppDelegate.didFinishLaunching ensures
        // headless bluetooth-central launches always deliver willRestoreState cleanly.
        self.central = CBCentralManager(
            delegate: self,
            queue: .main,
            options: [
                CBCentralManagerOptionRestoreIdentifierKey: Keys.restoreID,
                CBCentralManagerOptionShowPowerAlertKey: true
            ]
        )

        self.protectedDataObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataDidBecomeAvailableNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let drained = await self.health.drainPendingHealthDeletes()
                if drained && UIApplication.shared.applicationState == .active {
                    await self.reloadFromHealth()
                }
            }
        }
    }

    // MARK: - HealthKit & Profile Actions

    func bootstrapOnActive(force: Bool = false) async {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--ui-preview-850") {
            await loadDebugPreviewFixture(count: 850)
            return
        }
        if args.contains("--ui-preview-fixture") {
            await loadDebugPreviewFixture(count: 95)
            return
        }
        #endif
        guard !isBootstrapping else { return }
        if !force,
           let last = lastBootstrapCompletedAt,
           last.duration(to: .now) < .seconds(2) {
            if isPaired { armPendingConnection() }
            return
        }
        isBootstrapping = true
        defer {
            isBootstrapping = false
            lastBootstrapCompletedAt = .now
        }

        pruneExpiredHeldWeighIns()

        let granted = await health.requestAuthorization()
        if granted {
            _ = await health.drainPendingHealthDeletes()
            profile = await health.refreshProfileFromHealth(current: profile)
            await reloadFromHealth()
            health.startObservingBodyMass {
                Task { @MainActor in
                    guard UIApplication.shared.applicationState == .active else { return }
                    await ScaleEngine.shared.reloadFromHealth(fromObserver: true)
                }
            }
        }
        await health.requestNotifications()
        if isPaired { armPendingConnection() }
    }

    func reloadFromHealth(fromObserver: Bool = false) async {
        if fromObserver {
            if isReloadingHealth { return }
            if let last = lastHealthReloadCompletedAt, last.duration(to: .now) < .seconds(2.5) {
                return
            }
        }
        if isReloadingHealth {
            needsFollowUpReload = true
            return
        }

        isReloadingHealth = true
        defer {
            isReloadingHealth = false
            lastHealthReloadCompletedAt = .now
        }

        repeat {
            needsFollowUpReload = false
            let currentProfile = profile
            let repo = health
            let (entries, summary, monthIdx) = await Task.detached(priority: .userInitiated) {
                let (entries, summary) = await repo.fetchArchive(profile: currentProfile)
                return (entries, summary, Self.computeMonthIndex(for: entries))
            }.value
            await applyArchiveSnapshot(
                entries: entries,
                summary: summary,
                monthKeys: monthIdx.keys,
                monthLabels: monthIdx.labels
            )

            if health.isAvailable && !entries.isEmpty {
                let refreshed = WeighInGuard.baselinePoints(
                    from: entries,
                    preservingMetadataFrom: baselineHistory
                )
                baselineHistory = refreshed
                health.saveBaselineHistory(refreshed)
            }
            if let fitted = summary.fittedBaseline {
                var updated = profile
                updated.learnedBaseline = fitted
                // First time we discover a high-confidence multi-year history curve (R² >= 0.95), adopt it cleanly with 0 offset.
                if profile.learnedBaseline == nil && fitted.rSquared >= 0.95 {
                    updated.formula = .learned
                    updated.bodyFatOffsetPercent = 0.0
                    updated.hasCalibratedBaseline = true
                }
                if updated != profile {
                    updateProfile(updated)
                }
            }
        } while needsFollowUpReload
    }

    func attachWaist(_ waistCm: Double, to weighIn: HealthWeighIn, updateTareBodyFat: Bool = false) async -> Bool {
        let ok = await health.attachWaist(waistCm, to: weighIn)
        if ok {
            if profile.smartBodyFatEnabled,
               let estimate = applySmartBodyFatAnchor(waistCm: waistCm, date: weighIn.date),
               updateTareBodyFat && weighIn.isOwnedByTare {
                let leanKg = weighIn.weightKg * (1.0 - estimate.bodyFatPercent / 100.0)
                _ = await health.updateTareBodyComposition(
                    bodyFatPercent: estimate.bodyFatPercent,
                    leanMassKg: leanKg,
                    for: weighIn
                )
            }
            await reloadFromHealth()
        }
        return ok
    }

    func logManualWeighIn(weightKg: Double, bodyFatPercent: Double?, waistCm: Double?, date: Date) async -> Bool {
        guard weightKg > 15 else { return false }
        let hM = profile.heightCm / 100.0
        let bmi: Double? = (profile.heightCm >= 100 && profile.heightCm <= 240) ? (weightKg / (hM * hM)) : nil
        let lean: Double? = bodyFatPercent.map { weightKg * (1.0 - $0 / 100.0) }
        let id = UUID()
        let pending = PendingWeighIn(
            id: id,
            externalUUID: "\(BulkheadVessel.tare.rawValue)-\(id.uuidString)",
            date: date,
            weightKg: weightKg,
            impedanceOhm: nil,
            bodyFatPercent: bodyFatPercent,
            bmi: bmi,
            leanMassKg: lean,
            waistCm: waistCm,
            capturedInBackground: false
        )
        let result = await health.saveLockedSafe(pending, userEntered: true)
        if result.saved {
            recordBaselinePoint(date: date, weightKg: weightKg)
            if let waistCm, profile.smartBodyFatEnabled {
                applySmartBodyFatAnchor(waistCm: waistCm, date: date)
            }
            syncCount += 1
            await reloadFromHealth()
        }
        return result.saved
    }

    func updateProfile(_ updated: UserProfile) {
        profile = updated
        health.saveCachedProfile(updated)
    }

    func updateWeightGoal(_ updated: WeightGoal) {
        let normalized = WeightGoal(
            isEnabled: updated.isEnabled,
            targetWeightKg: updated.targetWeightKg,
            startDate: Calendar.current.startOfDay(for: updated.startDate),
            phasePreference: updated.phasePreference,
            maintenanceBandKg: updated.maintenanceBandKg
        )
        weightGoal = normalized
        health.saveWeightGoal(normalized)
    }

    func clearWeightGoal() {
        var cleared = weightGoal
        cleared.isEnabled = false
        weightGoal = cleared
        health.saveWeightGoal(cleared)
    }

    /// Re-anchors scale BIA offset to anthropometric tape measurements (U.S. Navy or Apple Health RFM) when Smart Body Fat is enabled.
    @discardableResult
    func applySmartBodyFatAnchor(waistCm: Double? = nil, date: Date = Date()) -> TapeBodyFatEstimate? {
        let resolvedWaist = waistCm ?? latestWaistEntry?.waistCm
        guard let resolvedWaist,
              let estimate = SmartBodyFat.estimate(
                waistCm: resolvedWaist,
                heightCm: profile.heightCm,
                sex: profile.sex,
                neckCm: profile.calibrationNeckCm,
                hipCm: profile.calibrationHipCm
              ) else {
            return nil
        }

        if let diag = lastImpedanceDiagnostic,
           let newOffset = SmartBodyFat.anchoredOffset(
            targetFatPercent: estimate.bodyFatPercent,
            weightKg: diag.weightKg,
            impedanceOhm: diag.impedanceOhm,
            profile: profile
           ) {
            var updated = profile
            updated.bodyFatOffsetPercent = newOffset
            updated.hasCalibratedBaseline = true
            updated.lastTapeAnchor = TapeFatAnchor(
                date: date,
                estimatedFatPercent: estimate.bodyFatPercent,
                method: estimate.method,
                waistCm: resolvedWaist,
                appliedOffsetPercent: newOffset
            )
            pendingTargetFatPercent = nil
            updateProfile(updated)
        } else {
            pendingTargetFatPercent = estimate.bodyFatPercent
        }
        return estimate
    }

    // MARK: - Wrong-Person Guard & Held Weigh-Ins

    func updateGuardSettings(_ updated: WeighInGuardSettings) {
        let normalized = WeighInGuardSettings(
            isEnabled: updated.isEnabled,
            sensitivity: updated.sensitivity,
            customThresholdKg: updated.customThresholdKg,
            ignoreExtremeOutliers: updated.ignoreExtremeOutliers,
            confirmAllInBackground: updated.confirmAllInBackground,
            impedanceGuardEnabled: updated.impedanceGuardEnabled,
            proximityGuardEnabled: updated.proximityGuardEnabled,
            holdExpiryHours: updated.holdExpiryHours
        )
        guardSettings = normalized
        health.saveGuardSettings(normalized)
        pruneExpiredHeldWeighIns()
    }

    func pruneExpiredHeldWeighIns(now: Date = Date()) {
        guard !heldWeighIns.isEmpty else { return }
        let pruned = WeighInGuard.pruningExpired(
            heldWeighIns,
            now: now,
            expiryHours: guardSettings.holdExpiryHours
        )
        guard !pruned.expiredIDs.isEmpty else { return }
        heldWeighIns = pruned.active
        health.saveHeldWeighIns(pruned.active)
        health.clearHeldNotifications(ids: pruned.expiredIDs)
        if phase == .heldForReview && heldWeighIns.isEmpty {
            phase = isPaired ? .armed : .unpaired
        }
    }

    @discardableResult
    func approveHeldWeighIn(_ held: HeldWeighIn) async -> Bool {
        guard let current = heldWeighIns.first(where: { $0.id == held.id }),
              !inFlightApprovalIDs.contains(current.id) else {
            return false
        }
        inFlightApprovalIDs.insert(current.id)
        defer { inFlightApprovalIDs.remove(current.id) }

        let metrics = BodyComposition.compute(
            weightKg: current.weightKg,
            impedanceOhm: current.impedanceOhm,
            profile: profile
        )
        let pending = PendingWeighIn(
            id: current.id,
            externalUUID: "\(BulkheadVessel.tare.rawValue)-\(current.id.uuidString)",
            date: current.date,
            weightKg: current.weightKg,
            impedanceOhm: current.impedanceOhm,
            bodyFatPercent: metrics.bodyFatPercent,
            bmi: metrics.bmi,
            leanMassKg: metrics.leanBodyMassKg,
            waistCm: nil,
            capturedInBackground: current.capturedInBackground
        )

        let result = await health.saveLockedSafe(pending)
        guard result.saved else {
            if UIApplication.shared.applicationState == .active {
                phase = .syncFailed
            }
            return false
        }

        if let z = current.impedanceOhm, WeighInGuard.isValidImpedance(z) {
            health.saveLastImpedance(weightKg: current.weightKg, impedanceOhm: z)
            lastImpedanceDiagnostic = (current.weightKg, z)
        }
        if let rssi = current.rssiDbm, WeighInGuard.isValidRSSI(rssi) {
            health.saveLastRSSI(rssi)
            lastRSSIDbm = rssi
        }

        recordBaselinePoint(
            date: current.date,
            weightKg: current.weightKg,
            impedanceOhm: current.impedanceOhm,
            rssiDbm: current.rssiDbm
        )
        heldWeighIns.removeAll { $0.id == current.id }
        health.saveHeldWeighIns(heldWeighIns)
        health.clearHeldNotifications(ids: [current.id])
        latestSyncedAt = max(latestSyncedAt ?? current.date, current.date)
        syncCount += 1

        if UIApplication.shared.applicationState == .active {
            await reloadFromHealth()
        }

        if phase == .heldForReview && heldWeighIns.isEmpty {
            phase = .synced
            scheduleTransientPhaseReset(expectedPhase: .synced)
        }
        return true
    }

    /// Atomically rolls back an auto-synced weigh-in triggered from the "Not Me · Remove" notification action.
    /// If HealthKit is locked (Code=6, e.g. Watch tap while iPhone stays locked), local caches revert immediately
    /// and sample UUIDs are queued to purge automatically on protectedDataDidBecomeAvailable.
    @discardableResult
    func undoAutoSyncedWeighIn(id: UUID) async -> Bool {
        guard !inFlightUndoIDs.contains(id) else { return false }
        var receipts = health.loadAutoSyncedReceipts()
        guard let idx = receipts.firstIndex(where: { $0.id == id }) else {
            health.clearSyncedNotifications(ids: [id])
            return false
        }

        inFlightUndoIDs.insert(id)
        defer { inFlightUndoIDs.remove(id) }

        let receipt = receipts.remove(at: idx)
        health.saveAutoSyncedReceipts(receipts)
        health.clearSyncedNotifications(ids: [id])
        health.removePendingWrite(externalUUID: receipt.externalUUID)

        baselineHistory = WeighInGuard.removingBaselinePoint(
            date: receipt.date,
            weightKg: receipt.weightKg,
            from: baselineHistory
        )
        health.saveBaselineHistory(baselineHistory)

        if let prevW = receipt.previousImpedanceWeightKg, let prevZ = receipt.previousImpedanceOhm {
            health.saveLastImpedance(weightKg: prevW, impedanceOhm: prevZ)
            lastImpedanceDiagnostic = (prevW, prevZ)
        } else if let cur = lastImpedanceDiagnostic, abs(cur.weightKg - receipt.weightKg) < 0.02 {
            health.clearLastImpedance()
            lastImpedanceDiagnostic = nil
        }

        if let prevRSSI = receipt.previousRSSIDbm {
            health.saveLastRSSI(prevRSSI)
            lastRSSIDbm = prevRSSI
        } else {
            let fallbackRSSI = baselineHistory.compactMap(\.rssiDbm).first
            health.saveLastRSSI(fallbackRSSI)
            lastRSSIDbm = fallbackRSSI
        }

        let deletedNow = await health.deleteSamples(uuids: receipt.sampleUUIDs)
        if !deletedNow {
            health.enqueuePendingHealthDeletes(receipt.sampleUUIDs)
        }

        if UIApplication.shared.applicationState == .active {
            await reloadFromHealth()
        }
        return true
    }

    @discardableResult
    func approveHeldWeighIn(id: UUID) async -> Bool {
        guard let held = heldWeighIns.first(where: { $0.id == id }) else { return false }
        return await approveHeldWeighIn(held)
    }

    func discardHeldWeighIn(_ held: HeldWeighIn) {
        discardHeldWeighIn(id: held.id)
    }

    func discardHeldWeighIn(id: UUID) {
        let before = heldWeighIns.count
        heldWeighIns.removeAll { $0.id == id }
        if heldWeighIns.count != before {
            health.saveHeldWeighIns(heldWeighIns)
        }
        health.clearHeldNotifications(ids: [id])
        if phase == .heldForReview && heldWeighIns.isEmpty {
            phase = isPaired ? .armed : .unpaired
        }
    }

    func discardAllHeldWeighIns() {
        let ids = heldWeighIns.map(\.id)
        heldWeighIns = []
        health.saveHeldWeighIns([])
        health.clearHeldNotifications(ids: ids)
        if phase == .heldForReview {
            phase = isPaired ? .armed : .unpaired
        }
    }

    private func recordBaselinePoint(
        date: Date,
        weightKg: Double,
        impedanceOhm: Int? = nil,
        rssiDbm: Int? = nil
    ) {
        let validZ = WeighInGuard.isValidImpedance(impedanceOhm) ? impedanceOhm : nil
        let validRSSI = WeighInGuard.isValidRSSI(rssiDbm) ? rssiDbm : nil
        baselineHistory = WeighInGuard.appendingBaselinePoint(
            BaselineWeightPoint(
                date: date,
                weightKg: weightKg,
                impedanceOhm: validZ,
                rssiDbm: validRSSI
            ),
            to: baselineHistory
        )
        health.saveBaselineHistory(baselineHistory)
    }

    private func scheduleTransientPhaseReset(expectedPhase: Phase) {
        resetTransientPhaseWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.phase == expectedPhase {
                self.phase = self.isPaired ? .armed : .unpaired
                self.liveWeightKg = nil
                self.liveImpedanceOhm = nil
            }
        }
        resetTransientPhaseWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.5, execute: item)
    }

    func applyExternalCalibration() {
        if let suggestion = suggestedExternalCalibration {
            var updated = profile
            updated.bodyFatOffsetPercent = suggestion.newOffset
            updated.hasCalibratedBaseline = true
            pendingTargetFatPercent = nil
            updateProfile(updated)
        } else if let ext = audit.latestExternalFat ?? health.loadCachedExternalFat() {
            // Queue auto-lock for the very next barefoot weigh-in once impedance arrives.
            pendingTargetFatPercent = ext.fatPercent
        }
    }

    func calibrateToTargetFat(_ targetPercent: Double) {
        if let diag = lastImpedanceDiagnostic,
           let offset = BodyComposition.calibrationOffset(
            targetFatPercent: targetPercent,
            weightKg: diag.weightKg,
            impedanceOhm: diag.impedanceOhm,
            profile: profile
           ) {
            var updated = profile
            updated.bodyFatOffsetPercent = offset
            updated.hasCalibratedBaseline = true
            pendingTargetFatPercent = nil
            updateProfile(updated)
        } else {
            pendingTargetFatPercent = targetPercent
        }
    }

    func deleteWeighIn(_ entry: HealthWeighIn) async -> Bool {
        let ok = await health.deleteOwnedWeighIn(entry)
        if ok {
            await reloadFromHealth()
        }
        return ok
    }

    // MARK: - Pairing & Zero-Battery Pending Connection

    func startPairing() {
        guard central.state == .poweredOn else { return }
        stopCurrentConnection()
        phase = .pairing
        liveWeightKg = nil
        liveImpedanceOhm = nil
        let uuids = ScaleDriverRegistry.allDiscoveryServiceUUIDs.map { CBUUID(string: $0) }
        central.scanForPeripherals(
            withServices: uuids,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
    }

    func cancelPairing() {
        central.stopScan()
        phase = isPaired ? .armed : .unpaired
        if isPaired { armPendingConnection() }
    }

    func forgetScale() {
        central.stopScan()
        stopCurrentConnection()
        UserDefaults.standard.removeObject(forKey: Keys.scaleUUID)
        UserDefaults.standard.removeObject(forKey: Keys.scaleMAC)
        UserDefaults.standard.removeObject(forKey: Keys.driverID)
        scaleMAC = nil
        liveWeightKg = nil
        liveImpedanceOhm = nil
        phase = .unpaired
    }

    func armPendingConnection() {
        guard central.state == .poweredOn else { return }
        guard let idStr = UserDefaults.standard.string(forKey: Keys.scaleUUID),
              let uuid = UUID(uuidString: idStr) else {
            phase = .unpaired
            return
        }

        if let existing = armedPeripheral, existing.identifier == uuid {
            if existing.state == .disconnected {
                existing.delegate = self
                central.connect(existing, options: nil)
            }
            if phase != .measuring && phase != .synced && phase != .heldForReview { phase = .armed }
            return
        }

        if let peripheral = central.retrievePeripherals(withIdentifiers: [uuid]).first {
            armedPeripheral = peripheral
            peripheral.delegate = self
            central.connect(peripheral, options: nil)
            if phase != .synced && phase != .heldForReview { phase = .armed }
        }
    }

    private func stopCurrentConnection() {
        if let p = armedPeripheral { central.cancelPeripheralConnection(p) }
        armedPeripheral = nil
        resetSession()
    }

    private func resetSession() {
        activeSession = nil
        discoveredChars = [:]
        sessionCommitted = false
        sessionRSSISamples = []
        lastRSSIRequestEpoch = 0
    }

    private func beginBgTaskIfNeeded() {
        guard bgTask == .invalid else { return }
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "TareScaleSync") { [weak self] in
            Task { @MainActor in self?.endBgTask() }
        }
    }

    private func endBgTask() {
        guard bgTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(bgTask)
        bgTask = .invalid
    }

    // MARK: - Commit Stable Reading

    private func commitStableSample(_ sample: ScaleSample) {
        // Accept readings >= 2.0 kg so lightweight test objects, pets, or luggage hit WeighInGuard
        // (Zone 3 silently ignores in background; Zone 2 holds in foreground so testing remains visible).
        guard !sessionCommitted, sample.weightKg >= WeighInGuard.minimumDetectableWeightKg else { return }

        let now = Date()
        pruneExpiredHeldWeighIns(now: now)

        // Local-only 2D dedup (weight < 0.5 kg AND impedance < 40 Ω) avoids double-saving repeated lock frames
        // while letting a same-weight owner with different body composition weigh in right after a guest.
        let nowEpoch = now.timeIntervalSince1970
        let lastEpoch = UserDefaults.standard.double(forKey: Keys.lastSaveEpoch)
        let lastWeight = UserDefaults.standard.double(forKey: Keys.lastSaveWeightKg)
        let rawLastZ = UserDefaults.standard.integer(forKey: Keys.lastSaveImpedanceOhm)
        let lastImpedance: Int? = WeighInGuard.isValidImpedance(rawLastZ) ? rawLastZ : nil
        if WeighInDeduplicator.shouldSuppress(
            weightKg: sample.weightKg,
            impedanceOhm: sample.impedanceOhm,
            now: nowEpoch,
            lastCommitEpoch: lastEpoch,
            lastCommitWeightKg: lastWeight,
            lastCommitImpedanceOhm: lastImpedance
        ) {
            sessionCommitted = true
            return
        }

        let inBg = UIApplication.shared.applicationState != .active
        let sessionRSSI = WeighInGuard.representativeRSSI(sessionRSSISamples)

        // INVARIANT: Evaluate 3-zone guard BEFORE mutating lastImpedanceDiagnostic, lastRSSIDbm,
        // auto-calibration, baseline cache, dedup markers, or Apple Health so outliers never corrupt owner state.
        let verdict = WeighInGuard.evaluate(
            weightKg: sample.weightKg,
            impedanceOhm: sample.impedanceOhm,
            rssiDbm: sessionRSSI,
            sampleDate: now,
            capturedInBackground: inBg,
            baselineHistory: baselineHistory,
            settings: guardSettings
        )

        // Zone 3: silently ignore physically impossible background outliers without polluting dedup or notifications.
        if case .ignore = verdict {
            sessionCommitted = true
            liveWeightKg = nil
            liveImpedanceOhm = nil
            phase = isPaired ? .armed : .unpaired
            return
        }

        sessionCommitted = true
        UserDefaults.standard.set(nowEpoch, forKey: Keys.lastSaveEpoch)
        UserDefaults.standard.set(sample.weightKg, forKey: Keys.lastSaveWeightKg)
        if let z = sample.impedanceOhm, WeighInGuard.isValidImpedance(z) {
            UserDefaults.standard.set(z, forKey: Keys.lastSaveImpedanceOhm)
        } else {
            UserDefaults.standard.removeObject(forKey: Keys.lastSaveImpedanceOhm)
        }

        // Zone 2: ambiguous reading -> hold locally with auto-expiry and Watch/Lock Screen confirmation.
        if case let .hold(reason, baselineKg, deltaKg, thresholdKg, baselineZ, baselineRSSI) = verdict {
            let held = HeldWeighIn(
                id: UUID(),
                date: now,
                weightKg: sample.weightKg,
                impedanceOhm: sample.impedanceOhm,
                rssiDbm: sessionRSSI,
                reason: reason,
                baselineKg: baselineKg,
                deltaKg: deltaKg,
                thresholdKg: thresholdKg,
                baselineImpedanceOhm: baselineZ,
                baselineRSSIDbm: baselineRSSI,
                capturedInBackground: inBg
            )
            heldWeighIns.insert(held, at: 0)
            if heldWeighIns.count > WeighInGuard.maxHeldWeighInsCount {
                heldWeighIns = Array(heldWeighIns.prefix(WeighInGuard.maxHeldWeighInsCount))
            }
            health.saveHeldWeighIns(heldWeighIns)
            liveWeightKg = nil
            liveImpedanceOhm = nil
            holdCount += 1
            phase = .heldForReview
            scheduleTransientPhaseReset(expectedPhase: .heldForReview)

            beginBgTaskIfNeeded()
            activeBgCommitCount += 1
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer {
                    self.activeBgCommitCount = max(0, self.activeBgCommitCount - 1)
                    if self.activeBgCommitCount == 0 && self.armedPeripheral?.state != .connected {
                        self.endBgTask()
                    }
                }
                await self.health.notifyHeld(held)
            }
            return
        }

        // Zone 1: Auto-Accept (capture prior signal state first so "Not Me · Remove" rolls back cleanly).
        let previousImpedance = lastImpedanceDiagnostic
        let previousRSSI = lastRSSIDbm

        if let z = sample.impedanceOhm, WeighInGuard.isValidImpedance(z) {
            health.saveLastImpedance(weightKg: sample.weightKg, impedanceOhm: z)
            lastImpedanceDiagnostic = (sample.weightKg, z)

            // Auto-preserve longitudinal continuity on first calibrated weigh-in (works even while locked!):
            // uses explicit pending target if queued, else latest external Apple Health fat % within ±4 kg.
            if let queuedTarget = pendingTargetFatPercent,
               let offset = BodyComposition.calibrationOffset(
                targetFatPercent: queuedTarget,
                weightKg: sample.weightKg,
                impedanceOhm: z,
                profile: profile
               ) {
                var updated = profile
                updated.bodyFatOffsetPercent = offset
                updated.hasCalibratedBaseline = true
                updateProfile(updated)
                pendingTargetFatPercent = nil
            } else if !profile.hasCalibratedBaseline,
                      let ext = audit.latestExternalFat ?? health.loadCachedExternalFat(),
                      abs(ext.weightKg - sample.weightKg) <= 4.0,
                      let offset = BodyComposition.calibrationOffset(
                        targetFatPercent: ext.fatPercent,
                        weightKg: sample.weightKg,
                        impedanceOhm: z,
                        profile: profile
                      ) {
                var updated = profile
                updated.bodyFatOffsetPercent = offset
                updated.hasCalibratedBaseline = true
                updateProfile(updated)
            }
        }
        if let sessionRSSI {
            health.saveLastRSSI(sessionRSSI)
            lastRSSIDbm = sessionRSSI
        }

        let metrics = BodyComposition.compute(
            weightKg: sample.weightKg,
            impedanceOhm: sample.impedanceOhm,
            profile: profile
        )
        let id = UUID()
        let pending = PendingWeighIn(
            id: id,
            externalUUID: "\(BulkheadVessel.tare.rawValue)-\(id.uuidString)",
            date: now,
            weightKg: sample.weightKg,
            impedanceOhm: sample.impedanceOhm,
            bodyFatPercent: metrics.bodyFatPercent,
            bmi: metrics.bmi,
            leanMassKg: metrics.leanBodyMassKg,
            waistCm: nil,
            capturedInBackground: inBg
        )

        liveWeightKg = sample.weightKg
        liveImpedanceOhm = sample.impedanceOhm
        syncCount += 1

        beginBgTaskIfNeeded()
        activeBgCommitCount += 1
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.activeBgCommitCount = max(0, self.activeBgCommitCount - 1)
                if self.activeBgCommitCount == 0 && self.armedPeripheral?.state != .connected {
                    self.endBgTask()
                }
            }
            let result = await self.health.saveLockedSafe(pending)
            if result.saved {
                self.recordBaselinePoint(
                    date: now,
                    weightKg: sample.weightKg,
                    impedanceOhm: sample.impedanceOhm,
                    rssiDbm: sessionRSSI
                )
                let receipt = AutoSyncedReceipt(
                    id: pending.id,
                    externalUUID: pending.externalUUID,
                    date: now,
                    weightKg: sample.weightKg,
                    sampleUUIDs: result.sampleUUIDs,
                    previousImpedanceWeightKg: previousImpedance?.weightKg,
                    previousImpedanceOhm: previousImpedance?.impedanceOhm,
                    previousRSSIDbm: previousRSSI
                )
                var receipts = self.health.loadAutoSyncedReceipts()
                receipts.insert(receipt, at: 0)
                self.health.saveAutoSyncedReceipts(receipts)
            }
            // A background save or coalesced reload may finish before its archive is visible.
            if result.saved {
                self.latestSyncedAt = max(self.latestSyncedAt ?? now, now)
            }
            self.phase = result.saved ? .synced : .syncFailed
            self.health.notifySynced(pending, healthOK: result.saved)

            if UIApplication.shared.applicationState == .active {
                await self.reloadFromHealth()
            }

            self.scheduleTransientPhaseReset(expectedPhase: .synced)
        }
    }
}

// MARK: - CBCentralManagerDelegate

extension ScaleEngine: CBCentralManagerDelegate {
    nonisolated func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        nonisolated(unsafe) let restored = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral])?.first
        MainActor.assumeIsolated {
            beginBgTaskIfNeeded()
            if let p = restored {
                armedPeripheral = p
                p.delegate = self
            }
        }
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            switch central.state {
            case .poweredOn:
                if isPaired { armPendingConnection() }
                else if phase != .pairing { phase = .unpaired }
            case .poweredOff:
                phase = .bluetoothOff
            case .unauthorized:
                phase = .unauthorized
            default:
                break
            }
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let localName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name
        let advUUIDs = ((advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []).map(\.uuidString)
        let mfg = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data

        MainActor.assumeIsolated {
            guard phase == .pairing else { return }
            guard let matched = ScaleDriverRegistry.match(name: localName, advertisedServices: advUUIDs, manufacturerData: mfg) else {
                return
            }
            central.stopScan()
            activeDriver = matched
            driverName = matched.displayName
            armedPeripheral = peripheral
            peripheral.delegate = self
            UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: Keys.scaleUUID)
            UserDefaults.standard.set(matched.id, forKey: Keys.driverID)
            phase = .connecting
            central.connect(peripheral, options: nil)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            beginBgTaskIfNeeded()
            resetSession()
            activeSession = activeDriver.makeSession()
            phase = .connecting
            peripheral.delegate = self
            lastRSSIRequestEpoch = Date().timeIntervalSince1970
            peripheral.readRSSI()
            let gattUUIDs = activeDriver.gattServiceUUIDs.map { CBUUID(string: $0) }
            peripheral.discoverServices(gattUUIDs)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            if activeBgCommitCount == 0 {
                endBgTask()
            }
            if isPaired {
                phase = .armed
                armPendingConnection()
            } else {
                phase = .unpaired
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            resetSession()
            if phase != .synced && phase != .syncFailed && phase != .heldForReview {
                phase = isPaired ? .armed : .unpaired
            }
            if isPaired { armPendingConnection() }
            if activeBgCommitCount == 0 {
                endBgTask()
            }
        }
    }
}

// MARK: - CBPeripheralDelegate

extension ScaleEngine: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            for svc in peripheral.services ?? [] {
                peripheral.discoverCharacteristics(nil, for: svc)
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            guard let session = activeSession else { return }
            let su = service.uuid.uuidString.uppercased()
            for c in service.characteristics ?? [] {
                let cu = c.uuid.uuidString.uppercased()
                discoveredChars[cu] = c
                let shouldSub = session.onCharacteristicDiscovered(
                    serviceUUID: su,
                    characteristicUUID: cu,
                    supportsNotify: c.properties.contains(.notify),
                    supportsIndicate: c.properties.contains(.indicate)
                )
                if shouldSub {
                    peripheral.setNotifyValue(true, for: c)
                }
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard let data = characteristic.value, let session = activeSession else { return }
            let output = session.onNotification(
                characteristicUUID: characteristic.uuid.uuidString.uppercased(),
                data: data
            )

            if let mac = output.macAddress {
                scaleMAC = mac
                UserDefaults.standard.set(mac, forKey: Keys.scaleMAC)
            }

            for cmd in output.writes {
                if let char = discoveredChars[cmd.characteristicUUID.uppercased()] {
                    let type: CBCharacteristicWriteType = (cmd.preferResponse && char.properties.contains(.write))
                        ? .withResponse
                        : .withoutResponse
                    peripheral.writeValue(cmd.data, for: char, type: type)
                }
            }

            if let sample = output.sample {
                if !sessionCommitted && sample.weightKg >= WeighInGuard.minimumDetectableWeightKg {
                    liveWeightKg = sample.weightKg
                    if let z = sample.impedanceOhm { liveImpedanceOhm = z }
                    phase = .measuring
                    let nowEpoch = Date().timeIntervalSince1970
                    if nowEpoch - lastRSSIRequestEpoch >= 1.2 {
                        lastRSSIRequestEpoch = nowEpoch
                        peripheral.readRSSI()
                    }
                }
                if sample.isStable {
                    commitStableSample(sample)
                }
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        let rssiValue = RSSI.intValue
        MainActor.assumeIsolated {
            guard error == nil, WeighInGuard.isValidRSSI(rssiValue) else { return }
            sessionRSSISamples.append(rssiValue)
        }
    }
}

#if DEBUG
extension ScaleEngine {
    /// Strictly in-memory synthetic dataset used only when launched with `--ui-preview-fixture` or `--ui-preview-850` for Simulator QA.
    /// Never writes to HealthKit or UserDefaults, and never runs on normal app launches.
    func loadDebugPreviewFixture(count: Int = 95) async {
        let cal = Calendar.current
        let now = Date()
        let offsets: [Double] = [
            0.0, 0.25, 0.15, -0.35, 0.40, 0.85, 1.05, 0.90, 0.55, 0.30,
            0.65, 1.10, 0.45, 0.80, 1.35, 1.25, 1.50, 1.45, 0.95, 1.40,
            0.60, 0.95, 1.15, 1.25, 1.00, 1.30, 1.20, 1.45, 1.35, 1.60
        ]
        var synthetic: [HealthWeighIn] = []
        synthetic.reserveCapacity(count)
        let tareCount = min(25, count)
        for day in 0..<count {
            guard let date = cal.date(byAdding: .day, value: -day, to: now) else { continue }
            let drift = min(Double(day) * 0.024, 11.5)
            let wave = day < offsets.count ? offsets[day] : (sin(Double(day) * 0.55) * 0.45 + 0.55)
            let weekday = cal.component(.weekday, from: date)
            let rhythm = [0.42, 0.60, 0.12, -0.08, -0.23, -0.38, 0.08][weekday - 1]
            let spike = day == 4 || day == 18 ? 1.8 : 0.0
            let weight = 77.9 + drift * 0.6 + wave * 0.25 + rhythm + spike
            let fat = 15.2 + min(Double(day) * 0.012, 6.5) + (day % 3 == 0 ? 0.15 : -0.1)
            let lean = weight * (1.0 - fat / 100.0)
            let bmi = weight / (1.78 * 1.78)
            let waist: Double? = (day % 7 == 0) ? (81.4 + min(Double(day) * 0.02, 10.0)) : nil
            synthetic.append(HealthWeighIn(
                id: UUID(),
                date: date,
                weightKg: (weight * 100).rounded() / 100,
                bodyFatPercent: (fat * 10).rounded() / 10,
                bmi: (bmi * 10).rounded() / 10,
                leanMassKg: (lean * 10).rounded() / 10,
                waistCm: waist.map { ($0 * 10).rounded() / 10 },
                sourceName: day < tareCount ? "Tare" : "Apple Health",
                isOwnedByTare: day < tareCount,
                capturedInBackground: day % 2 == 0,
                ownedSampleUUIDs: [],
                externalUUID: nil
            ))
        }
        let earliest = synthetic.last?.date ?? now
        let latest = synthetic.first?.date ?? now
        let waistTotal = synthetic.reduce(0) { $0 + ($1.waistCm != nil ? 1 : 0) }
        let tareWaist = synthetic.prefix(tareCount).reduce(0) { $0 + ($1.waistCm != nil ? 1 : 0) }
        let summary = HealthArchiveAudit(
            totalWeighIns: synthetic.count,
            totalWaistRecords: waistTotal,
            earliestDate: earliest,
            latestDate: latest,
            sources: [
                HealthSourceStats(name: "Tare", weightCount: tareCount, fatCount: tareCount, waistCount: tareWaist, earliestDate: earliest, latestDate: latest),
                HealthSourceStats(name: "Apple Health", weightCount: count - tareCount, fatCount: count - tareCount, waistCount: waistTotal - tareWaist, earliestDate: earliest, latestDate: latest)
            ],
            latestExternalFat: nil,
            fittedBaseline: nil
        )
        let monthIdx = Self.computeMonthIndex(for: synthetic)
        await applyArchiveSnapshot(
            entries: synthetic,
            summary: summary,
            monthKeys: monthIdx.keys,
            monthLabels: monthIdx.labels
        )

        baselineHistory = WeighInGuard.baselinePoints(from: synthetic)
        let band = WeighInGuard.acceptedBand(baselineHistory: baselineHistory, referenceDate: now, settings: guardSettings)
        let baseKg = band?.baselineKg ?? 78.2
        let threshKg = band?.thresholdKg ?? 4.3
        heldWeighIns = [
            HeldWeighIn(
                id: UUID(),
                date: now.addingTimeInterval(-360),
                weightKg: 78.30,
                impedanceOhm: 615,
                rssiDbm: -81,
                reason: .impedanceMismatch,
                baselineKg: baseKg,
                deltaKg: 78.30 - baseKg,
                thresholdKg: threshKg,
                baselineImpedanceOhm: 465,
                baselineRSSIDbm: -54,
                capturedInBackground: true
            ),
            HeldWeighIn(
                id: UUID(),
                date: now.addingTimeInterval(-1200),
                weightKg: 73.60,
                impedanceOhm: 515,
                rssiDbm: -79,
                reason: .weightOutOfBand,
                baselineKg: baseKg,
                deltaKg: 73.60 - baseKg,
                thresholdKg: threshKg,
                baselineImpedanceOhm: 465,
                baselineRSSIDbm: -54,
                capturedInBackground: true
            )
        ]
        weightGoal = WeightGoal(
            isEnabled: true,
            targetWeightKg: 74.5,
            startDate: cal.date(byAdding: .day, value: -45, to: now) ?? now,
            phasePreference: .auto,
            maintenanceBandKg: 1.0
        )
        previewForcePaired = true
        phase = .armed
    }
}
#endif
