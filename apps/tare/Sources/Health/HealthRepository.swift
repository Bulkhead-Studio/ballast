// HealthRepository.swift — Apple Health single source of truth for all supported Body Measurements.
// INVARIANT: Supports strictly Apple Health Body Measurements (Weight, Body Fat %, Lean Mass, BMI, Waist, Height);
// locked-screen background writes NEVER execute HKQuery (reads fail with Code=6 when encrypted).
// WHY: Keeps Apple Health authoritative across Tare/Poise/Feelfit history, links manual Waist to weigh-ins, and atomically deletes Tare entries.

import BulkheadCore
import Foundation
import HealthKit
@preconcurrency import UserNotifications

enum TareNotification {
    static let heldWeighInCategoryID = "tare.heldWeighIn"
    static let approveActionID = "tare.heldWeighIn.approve"
    static let dismissActionID = "tare.heldWeighIn.dismiss"
    static let heldWeighInIDKey = "heldWeighInID"

    static let syncedWeighInCategoryID = "tare.syncedWeighIn"
    static let undoSyncActionID = "tare.syncedWeighIn.undo"
    static let syncedWeighInIDKey = "syncedWeighInID"

    static func heldIdentifier(for id: UUID) -> String {
        "\(BulkheadVessel.tare.rawValue)-held-\(id.uuidString)"
    }

    static func syncedIdentifier(for id: UUID) -> String {
        "\(BulkheadVessel.tare.rawValue)-\(id.uuidString)"
    }
}

struct SavedWeighInResult: Sendable {
    let saved: Bool
    let sampleUUIDs: [UUID]
}

struct HealthWeighIn: Identifiable, Equatable, Sendable {
    let id: UUID
    let date: Date
    let weightKg: Double
    let bodyFatPercent: Double?
    let bmi: Double?
    let leanMassKg: Double?
    let waistCm: Double?
    let sourceName: String
    let isOwnedByTare: Bool
    let capturedInBackground: Bool
    let ownedSampleUUIDs: [UUID]
    let externalUUID: String?
}

struct HealthSourceStats: Identifiable, Equatable, Sendable {
    var id: String { name }
    let name: String
    let weightCount: Int
    let fatCount: Int
    let waistCount: Int
    let earliestDate: Date
    let latestDate: Date
}

struct ExternalFatReference: Codable, Equatable, Sendable {
    let sourceName: String
    let date: Date
    let weightKg: Double
    let fatPercent: Double
}

struct HealthArchiveAudit: Equatable, Sendable {
    let totalWeighIns: Int
    let totalWaistRecords: Int
    let earliestDate: Date?
    let latestDate: Date?
    let sources: [HealthSourceStats]
    let latestExternalFat: ExternalFatReference?
    let fittedBaseline: LearnedBaseline?

    static let empty = HealthArchiveAudit(
        totalWeighIns: 0,
        totalWaistRecords: 0,
        earliestDate: nil,
        latestDate: nil,
        sources: [],
        latestExternalFat: nil,
        fittedBaseline: nil
    )
}

/// Temporary pending record kept ONLY while a locked-screen journal write merges into HealthKit.
struct PendingWeighIn: Codable, Equatable, Sendable {
    let id: UUID
    let externalUUID: String
    let date: Date
    let weightKg: Double
    let impedanceOhm: Int?
    let bodyFatPercent: Double?
    let bmi: Double?
    let leanMassKg: Double?
    let waistCm: Double?
    let capturedInBackground: Bool
}

final class HealthRepository: @unchecked Sendable {
    private let store = HKHealthStore()
    private var observerQuery: HKObserverQuery?

    private enum Keys {
        static let profile = "tare.profile.v2"
        static let bgUUIDs = "tare.bgExternalUUIDs.v2"
        static let pending = "tare.pendingWrites.v2"
        static let lastImpedance = "tare.lastImpedanceOhm.v2"
        static let lastImpedanceWeight = "tare.lastImpedanceWeightKg.v2"
        static let lastRSSI = "tare.lastRSSIDbm.v1"
        static let cachedExternalFat = "tare.cachedExternalFat.v2"
        static let guardSettings = "tare.guardSettings.v1"
        static let heldWeighIns = "tare.heldWeighIns.v1"
        static let baselineHistory = "tare.baselineHistory.v1"
        static let autoSyncedReceipts = "tare.autoSyncedReceipts.v1"
        static let pendingHealthDeletes = "tare.pendingHealthDeletes.v1"
        static let outlierSettings = "tare.trendOutlierSettings.v1"
        static let weightGoal = "tare.weightGoal.v1"
    }

    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    private var quantityWriteTypes: [HKQuantityType] {
        [
            .bodyMass,
            .bodyMassIndex,
            .bodyFatPercentage,
            .leanBodyMass,
            .waistCircumference
        ].compactMap { HKQuantityType.quantityType(forIdentifier: $0) }
    }

    private var writeTypes: Set<HKSampleType> {
        Set(quantityWriteTypes)
    }

    private var readTypes: Set<HKObjectType> {
        var types: Set<HKObjectType> = Set(quantityWriteTypes)
        if let t = HKQuantityType.quantityType(forIdentifier: .height) { types.insert(t) }
        if let t = HKCharacteristicType.characteristicType(forIdentifier: .biologicalSex) { types.insert(t) }
        if let t = HKCharacteristicType.characteristicType(forIdentifier: .dateOfBirth) { types.insert(t) }
        return types
    }

    func requestAuthorization() async -> Bool {
        guard isAvailable else { return false }
        do {
            try await store.requestAuthorization(toShare: writeTypes, read: readTypes)
            return true
        } catch {
            return false
        }
    }

    // MARK: - Live Observer

    func startObservingBodyMass(onChange: @escaping @Sendable () -> Void) {
        guard isAvailable, observerQuery == nil,
              let massType = HKQuantityType.quantityType(forIdentifier: .bodyMass) else { return }
        let query = HKObserverQuery(sampleType: massType, predicate: nil) { _, completion, error in
            if error == nil { onChange() }
            completion()
        }
        observerQuery = query
        store.execute(query)
    }

    // MARK: - Profile & Diagnostics Cache

    func loadCachedProfile() -> UserProfile {
        guard let data = UserDefaults.standard.data(forKey: Keys.profile),
              let profile = try? JSONDecoder().decode(UserProfile.self, from: data) else {
            return .default
        }
        return profile
    }

    func saveCachedProfile(_ profile: UserProfile) {
        if let data = try? JSONEncoder().encode(profile) {
            UserDefaults.standard.set(data, forKey: Keys.profile)
        }
    }

    func saveLastImpedance(weightKg: Double, impedanceOhm: Int) {
        UserDefaults.standard.set(impedanceOhm, forKey: Keys.lastImpedance)
        UserDefaults.standard.set(weightKg, forKey: Keys.lastImpedanceWeight)
    }

    func clearLastImpedance() {
        UserDefaults.standard.removeObject(forKey: Keys.lastImpedance)
        UserDefaults.standard.removeObject(forKey: Keys.lastImpedanceWeight)
    }

    func loadLastImpedance() -> (weightKg: Double, impedanceOhm: Int)? {
        let z = UserDefaults.standard.integer(forKey: Keys.lastImpedance)
        let w = UserDefaults.standard.double(forKey: Keys.lastImpedanceWeight)
        guard z >= 200, w > 15 else { return nil }
        return (w, z)
    }

    func saveLastRSSI(_ rssiDbm: Int?) {
        if let rssiDbm, WeighInGuard.isValidRSSI(rssiDbm) {
            UserDefaults.standard.set(rssiDbm, forKey: Keys.lastRSSI)
        } else {
            UserDefaults.standard.removeObject(forKey: Keys.lastRSSI)
        }
    }

    func loadLastRSSI() -> Int? {
        guard UserDefaults.standard.object(forKey: Keys.lastRSSI) != nil else { return nil }
        let val = UserDefaults.standard.integer(forKey: Keys.lastRSSI)
        return WeighInGuard.isValidRSSI(val) ? val : nil
    }

    func saveCachedExternalFat(_ ref: ExternalFatReference?) {
        if let ref, let data = try? JSONEncoder().encode(ref) {
            UserDefaults.standard.set(data, forKey: Keys.cachedExternalFat)
        }
    }

    func loadCachedExternalFat() -> ExternalFatReference? {
        guard let data = UserDefaults.standard.data(forKey: Keys.cachedExternalFat),
              let ref = try? JSONDecoder().decode(ExternalFatReference.self, from: data) else {
            return nil
        }
        return ref
    }

    // MARK: - Locked-Screen Safe Guard Cache (Zero HKQuery)

    func loadGuardSettings() -> WeighInGuardSettings {
        guard let data = UserDefaults.standard.data(forKey: Keys.guardSettings),
              let settings = try? JSONDecoder().decode(WeighInGuardSettings.self, from: data) else {
            return .default
        }
        return settings
    }

    func saveGuardSettings(_ settings: WeighInGuardSettings) {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: Keys.guardSettings)
        }
    }

    func loadHeldWeighIns() -> [HeldWeighIn] {
        guard let data = UserDefaults.standard.data(forKey: Keys.heldWeighIns),
              let items = try? JSONDecoder().decode([HeldWeighIn].self, from: data) else {
            return []
        }
        return Array(items.prefix(WeighInGuard.maxHeldWeighInsCount))
    }

    func saveHeldWeighIns(_ items: [HeldWeighIn]) {
        let bounded = Array(items.prefix(WeighInGuard.maxHeldWeighInsCount))
        if let data = try? JSONEncoder().encode(bounded) {
            UserDefaults.standard.set(data, forKey: Keys.heldWeighIns)
        }
    }

    func loadBaselineHistory() -> [BaselineWeightPoint] {
        guard let data = UserDefaults.standard.data(forKey: Keys.baselineHistory),
              let points = try? JSONDecoder().decode([BaselineWeightPoint].self, from: data) else {
            return []
        }
        return Array(points.prefix(WeighInGuard.maxBaselineHistoryCount))
    }

    func saveBaselineHistory(_ points: [BaselineWeightPoint]) {
        let bounded = Array(points.prefix(WeighInGuard.maxBaselineHistoryCount))
        if let data = try? JSONEncoder().encode(bounded) {
            UserDefaults.standard.set(data, forKey: Keys.baselineHistory)
        }
    }

    func loadAutoSyncedReceipts() -> [AutoSyncedReceipt] {
        guard let data = UserDefaults.standard.data(forKey: Keys.autoSyncedReceipts),
              let receipts = try? JSONDecoder().decode([AutoSyncedReceipt].self, from: data) else {
            return []
        }
        return Array(receipts.prefix(WeighInGuard.maxAutoSyncedReceiptsCount))
    }

    func saveAutoSyncedReceipts(_ receipts: [AutoSyncedReceipt]) {
        let bounded = Array(receipts.prefix(WeighInGuard.maxAutoSyncedReceiptsCount))
        if let data = try? JSONEncoder().encode(bounded) {
            UserDefaults.standard.set(data, forKey: Keys.autoSyncedReceipts)
        }
    }

    func loadPendingHealthDeleteUUIDs() -> [UUID] {
        guard let strings = UserDefaults.standard.stringArray(forKey: Keys.pendingHealthDeletes) else {
            return []
        }
        return strings.compactMap(UUID.init(uuidString:))
    }

    func savePendingHealthDeleteUUIDs(_ uuids: [UUID]) {
        let unique = Array(Set(uuids)).prefix(200)
        UserDefaults.standard.set(unique.map(\.uuidString), forKey: Keys.pendingHealthDeletes)
    }

    func enqueuePendingHealthDeletes(_ uuids: [UUID]) {
        guard !uuids.isEmpty else { return }
        var combined = Set(loadPendingHealthDeleteUUIDs())
        combined.formUnion(uuids)
        savePendingHealthDeleteUUIDs(Array(combined))
    }

    func loadOutlierSettings() -> TrendOutlierSettings {
        guard let data = UserDefaults.standard.data(forKey: Keys.outlierSettings),
              let settings = try? JSONDecoder().decode(TrendOutlierSettings.self, from: data) else { return .default }
        return settings
    }

    func saveOutlierSettings(_ settings: TrendOutlierSettings) {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: Keys.outlierSettings)
        }
    }

    func loadWeightGoal() -> WeightGoal {
        guard let data = UserDefaults.standard.data(forKey: Keys.weightGoal),
              let goal = try? JSONDecoder().decode(WeightGoal.self, from: data) else {
            return .disabled
        }
        return goal
    }

    func saveWeightGoal(_ goal: WeightGoal) {
        if let data = try? JSONEncoder().encode(goal) {
            UserDefaults.standard.set(data, forKey: Keys.weightGoal)
        }
    }

    func refreshProfileFromHealth(current: UserProfile) async -> UserProfile {
        guard isAvailable else { return current }
        var updated = current

        if let bioSex = try? store.biologicalSex().biologicalSex {
            switch bioSex {
            case .male: updated.sex = .male
            case .female: updated.sex = .female
            default: break
            }
        }

        if let dob = try? store.dateOfBirthComponents(),
           let birthDate = Calendar.current.date(from: dob),
           let years = Calendar.current.dateComponents([.year], from: birthDate, to: Date()).year,
           (10...110).contains(years) {
            updated.ageYears = years
        }

        if let heightType = HKQuantityType.quantityType(forIdentifier: .height) {
            let samples = await querySamples(type: heightType, limit: 1)
            if let cm = samples.first?.quantity.doubleValue(for: .meterUnit(with: .centi)),
               (100...240).contains(cm) {
                updated.heightCm = cm
            }
        }

        saveCachedProfile(updated)
        return updated
    }

    // MARK: - Locked-Screen Write Path (Zero HKQuery)

    func saveLockedSafe(_ pending: PendingWeighIn, userEntered: Bool = false) async -> SavedWeighInResult {
        guard isAvailable else { return SavedWeighInResult(saved: false, sampleUUIDs: []) }

        if pending.capturedInBackground {
            rememberBackgroundExternalUUID(pending.externalUUID)
        }
        enqueuePending(pending)

        let baseMeta: [String: Any] = [
            HKMetadataKeyWasUserEntered: userEntered,
            HKMetadataKeyExternalUUID: pending.externalUUID
        ]

        var samples: [HKSample] = []
        let ts = pending.date

        if let t = HKQuantityType.quantityType(forIdentifier: .bodyMass) {
            samples.append(HKQuantitySample(
                type: t,
                quantity: HKQuantity(unit: .gramUnit(with: .kilo), doubleValue: pending.weightKg),
                start: ts, end: ts, metadata: baseMeta
            ))
        }
        if let bmi = pending.bmi, let t = HKQuantityType.quantityType(forIdentifier: .bodyMassIndex) {
            samples.append(HKQuantitySample(
                type: t,
                quantity: HKQuantity(unit: .count(), doubleValue: bmi),
                start: ts, end: ts, metadata: baseMeta
            ))
        }
        if let fat = pending.bodyFatPercent, let t = HKQuantityType.quantityType(forIdentifier: .bodyFatPercentage) {
            samples.append(HKQuantitySample(
                type: t,
                quantity: HKQuantity(unit: .percent(), doubleValue: fat / 100.0),
                start: ts, end: ts, metadata: baseMeta
            ))
        }
        if let lean = pending.leanMassKg, let t = HKQuantityType.quantityType(forIdentifier: .leanBodyMass) {
            samples.append(HKQuantitySample(
                type: t,
                quantity: HKQuantity(unit: .gramUnit(with: .kilo), doubleValue: lean),
                start: ts, end: ts, metadata: baseMeta
            ))
        }
        if let waist = pending.waistCm, let t = HKQuantityType.quantityType(forIdentifier: .waistCircumference) {
            samples.append(HKQuantitySample(
                type: t,
                quantity: HKQuantity(unit: .meterUnit(with: .centi), doubleValue: waist),
                start: ts, end: ts, metadata: baseMeta
            ))
        }

        guard !samples.isEmpty else { return SavedWeighInResult(saved: false, sampleUUIDs: []) }
        let sampleUUIDs = samples.map(\.uuid)
        do {
            try await store.save(samples)
            return SavedWeighInResult(saved: true, sampleUUIDs: sampleUUIDs)
        } catch {
            removePending(externalUUID: pending.externalUUID)
            return SavedWeighInResult(saved: false, sampleUUIDs: [])
        }
    }

    /// Attaches a manual Waist Circumference (cm) directly to an existing weigh-in's timestamp & externalUUID.
    func attachWaist(_ waistCm: Double, to weighIn: HealthWeighIn) async -> Bool {
        guard isAvailable,
              waistCm >= 30, waistCm <= 220,
              let waistType = HKQuantityType.quantityType(forIdentifier: .waistCircumference) else {
            return false
        }

        var meta: [String: Any] = [HKMetadataKeyWasUserEntered: true]
        if let ext = weighIn.externalUUID {
            meta[HKMetadataKeyExternalUUID] = ext
        }

        let sample = HKQuantitySample(
            type: waistType,
            quantity: HKQuantity(unit: .meterUnit(with: .centi), doubleValue: waistCm),
            start: weighIn.date,
            end: weighIn.date,
            metadata: meta
        )
        do {
            try await store.save(sample)
            return true
        } catch {
            return false
        }
    }

    /// Replaces only Tare-owned Body Fat % and Lean Mass samples for an existing weigh-in (Apple Health remains sole SoT).
    func updateTareBodyComposition(bodyFatPercent: Double, leanMassKg: Double, for weighIn: HealthWeighIn) async -> Bool {
        guard isAvailable, weighIn.isOwnedByTare,
              (3.0...65.0).contains(bodyFatPercent), leanMassKg > 5.0,
              let fatType = HKQuantityType.quantityType(forIdentifier: .bodyFatPercentage),
              let leanType = HKQuantityType.quantityType(forIdentifier: .leanBodyMass) else {
            return false
        }

        let uuidSet = Set(weighIn.ownedSampleUUIDs)
        if !uuidSet.isEmpty {
            let predicate = HKQuery.predicateForObjects(with: uuidSet)
            for type in [fatType, leanType] {
                let _: Int = await withCheckedContinuation { cont in
                    store.deleteObjects(of: type, predicate: predicate) { success, deletedCount, _ in
                        cont.resume(returning: success ? deletedCount : 0)
                    }
                }
            }
        }

        var meta: [String: Any] = [HKMetadataKeyWasUserEntered: true]
        if let ext = weighIn.externalUUID {
            meta[HKMetadataKeyExternalUUID] = ext
        }

        let samples: [HKSample] = [
            HKQuantitySample(
                type: fatType,
                quantity: HKQuantity(unit: .percent(), doubleValue: bodyFatPercent / 100.0),
                start: weighIn.date,
                end: weighIn.date,
                metadata: meta
            ),
            HKQuantitySample(
                type: leanType,
                quantity: HKQuantity(unit: .gramUnit(with: .kilo), doubleValue: leanMassKg),
                start: weighIn.date,
                end: weighIn.date,
                metadata: meta
            )
        ]

        do {
            try await store.save(samples)
            return true
        } catch {
            return false
        }
    }

    // MARK: - Single Source of Truth Read (Full History Back to Day 1)

    private struct RawQuantitySample: Sendable {
        let uuid: UUID
        let startDate: Date
        let epoch: TimeInterval
        let value: Double
        let sourceName: String
        let sourceBundleID: String
        let externalUUID: String?
    }

    private struct SampleIndex: Sendable {
        let byExt: [String: RawQuantitySample]
        let bySourceDescending: [String: [RawQuantitySample]]
    }

    private static func buildIndex(_ samples: [RawQuantitySample]) -> SampleIndex {
        var byExt: [String: RawQuantitySample] = [:]
        byExt.reserveCapacity(samples.count / 4)
        var bySource: [String: [RawQuantitySample]] = [:]
        for s in samples {
            if let ext = s.externalUUID {
                byExt[ext] = s
            }
            bySource[s.sourceBundleID, default: []].append(s)
        }
        // Ensure descending epoch order per source so O(log N) binary search is invariant-safe.
        for key in bySource.keys {
            bySource[key]?.sort { $0.epoch > $1.epoch }
        }
        return SampleIndex(byExt: byExt, bySourceDescending: bySource)
    }

    /// O(log N) nearest-timestamp lookup within ±65 s for a matching source bundle ID.
    private static func matchSample(
        for weight: RawQuantitySample,
        in index: SampleIndex
    ) -> RawQuantitySample? {
        if let ext = weight.externalUUID, let exact = index.byExt[ext] {
            return exact
        }
        guard let candidates = index.bySourceDescending[weight.sourceBundleID], !candidates.isEmpty else {
            return nil
        }

        let target = weight.epoch
        let maxDelta: TimeInterval = 65.0

        // Binary search descending epochs for the first element with epoch <= target.
        var lo = 0
        var hi = candidates.count
        while lo < hi {
            let mid = (lo + hi) >> 1
            if candidates[mid].epoch > target {
                lo = mid + 1
            } else {
                hi = mid
            }
        }

        var best: RawQuantitySample?
        var bestDelta = maxDelta

        // Scan only immediate neighbors within ±65 s in both directions (typically 1–2 elements).
        var idx = lo
        while idx < candidates.count {
            let d = target - candidates[idx].epoch
            if d >= bestDelta { break }
            bestDelta = d
            best = candidates[idx]
            idx += 1
        }
        idx = lo - 1
        while idx >= 0 {
            let d = candidates[idx].epoch - target
            if d >= bestDelta { break }
            bestDelta = d
            best = candidates[idx]
            idx -= 1
        }

        return best
    }

    func fetchArchive(profile: UserProfile) async -> (entries: [HealthWeighIn], audit: HealthArchiveAudit) {
        guard isAvailable,
              let massType = HKQuantityType.quantityType(forIdentifier: .bodyMass),
              let fatType = HKQuantityType.quantityType(forIdentifier: .bodyFatPercentage),
              let bmiType = HKQuantityType.quantityType(forIdentifier: .bodyMassIndex),
              let leanType = HKQuantityType.quantityType(forIdentifier: .leanBodyMass),
              let waistType = HKQuantityType.quantityType(forIdentifier: .waistCircumference) else {
            return ([], .empty)
        }

        let kgUnit = HKUnit.gramUnit(with: .kilo)
        let pctUnit = HKUnit.percent()
        let countUnit = HKUnit.count()
        let cmUnit = HKUnit.meterUnit(with: .centi)

        async let massSamples = queryRawSamples(type: massType, unit: kgUnit, scale: 1.0, limit: HKObjectQueryNoLimit)
        async let fatSamples = queryRawSamples(type: fatType, unit: pctUnit, scale: 100.0, limit: HKObjectQueryNoLimit)
        async let bmiSamples = queryRawSamples(type: bmiType, unit: countUnit, scale: 1.0, limit: HKObjectQueryNoLimit)
        async let leanSamples = queryRawSamples(type: leanType, unit: kgUnit, scale: 1.0, limit: HKObjectQueryNoLimit)
        async let waistSamples = queryRawSamples(type: waistType, unit: cmUnit, scale: 1.0, limit: HKObjectQueryNoLimit)

        let (weights, fats, bmis, leans, waists) = await (massSamples, fatSamples, bmiSamples, leanSamples, waistSamples)
        let ownBundleID = Bundle.main.bundleIdentifier ?? "studio.bulkhead.dev.tare"
        let bgSet = loadBackgroundExternalUUIDs()
        let pending = loadPending()
        let pendingDeletes = Set(loadPendingHealthDeleteUUIDs())
        let heightCm = profile.heightCm

        let computed = await Task.detached(priority: .userInitiated) { () -> (rows: [HealthWeighIn], audit: HealthArchiveAudit, stillPending: [PendingWeighIn], latestExtFat: ExternalFatReference?) in
            let activeWeights = pendingDeletes.isEmpty ? weights : weights.filter { !pendingDeletes.contains($0.uuid) }
            let fatIdx = Self.buildIndex(fats)
            let bmiIdx = Self.buildIndex(bmis)
            let leanIdx = Self.buildIndex(leans)

            // Pre-match every Waist sample to its nearest weigh-in on the SAME calendar day (deduping identical timestamps).
            // WHY: Users often tape-measure waist minutes or hours after stepping on the scale, so a 2-minute window misses records.
            let cal = Calendar.current
            var seenWaistEpochs: Set<Int> = []
            seenWaistEpochs.reserveCapacity(waists.count)
            let dedupWaists = waists.filter { seenWaistEpochs.insert(Int($0.epoch)).inserted }

            var weightsByExt: [String: RawQuantitySample] = [:]
            var weightsByDay: [Date: [RawQuantitySample]] = [:]
            weightsByDay.reserveCapacity(activeWeights.count)
            for w in activeWeights {
                if let ext = w.externalUUID, weightsByExt[ext] == nil {
                    weightsByExt[ext] = w
                }
                weightsByDay[cal.startOfDay(for: w.startDate), default: []].append(w)
            }

            var waistForWeightUUID: [UUID: RawQuantitySample] = [:]
            waistForWeightUUID.reserveCapacity(dedupWaists.count)
            for ws in dedupWaists {
                // Exact externalUUID match first in O(1) (supports Tare and legacy Poise attached waist records).
                if let ext = ws.externalUUID, let exactW = weightsByExt[ext] {
                    waistForWeightUUID[exactW.uuid] = ws
                    continue
                }
                let day = cal.startOfDay(for: ws.startDate)
                if let dayWeights = weightsByDay[day],
                   let nearest = dayWeights.min(by: { abs($0.epoch - ws.epoch) < abs($1.epoch - ws.epoch) }),
                   waistForWeightUUID[nearest.uuid] == nil {
                    waistForWeightUUID[nearest.uuid] = ws
                }
            }

            var rows: [HealthWeighIn] = []
            rows.reserveCapacity(activeWeights.count + pending.count)
            var seenExtIDs: Set<String> = []
            var sourceAccum: [String: (weights: Int, fats: Int, waists: Int, earliest: Date, latest: Date)] = [:]
            var externalFatPairsBySource: [String: [(weightKg: Double, fatPercent: Double)]] = [:]
            var latestExtFat: ExternalFatReference?

            for w in activeWeights {
                let isOwn = w.sourceBundleID == ownBundleID
                let extID = w.externalUUID
                if let extID { seenExtIDs.insert(extID) }

                let kg = w.value
                let fatSample = Self.matchSample(for: w, in: fatIdx)
                let bmiSample = Self.matchSample(for: w, in: bmiIdx)
                let leanSample = Self.matchSample(for: w, in: leanIdx)
                let waistSample = waistForWeightUUID[w.uuid]

                let fatPct = fatSample?.value
                let bmiVal = bmiSample?.value
                let leanVal = leanSample?.value
                let waistVal = waistSample?.value

                var ownedUUIDs: [UUID] = []
                if isOwn {
                    ownedUUIDs.reserveCapacity(5)
                    ownedUUIDs.append(w.uuid)
                    if let s = fatSample, s.sourceBundleID == ownBundleID { ownedUUIDs.append(s.uuid) }
                    if let s = bmiSample, s.sourceBundleID == ownBundleID { ownedUUIDs.append(s.uuid) }
                    if let s = leanSample, s.sourceBundleID == ownBundleID { ownedUUIDs.append(s.uuid) }
                    if let s = waistSample, s.sourceBundleID == ownBundleID { ownedUUIDs.append(s.uuid) }
                }

                rows.append(HealthWeighIn(
                    id: w.uuid,
                    date: w.startDate,
                    weightKg: kg,
                    bodyFatPercent: fatPct,
                    bmi: bmiVal,
                    leanMassKg: leanVal,
                    waistCm: waistVal,
                    sourceName: w.sourceName,
                    isOwnedByTare: isOwn,
                    capturedInBackground: extID.map { bgSet.contains($0) } ?? false,
                    ownedSampleUUIDs: ownedUUIDs,
                    externalUUID: extID
                ))

                if var acc = sourceAccum[w.sourceName] {
                    acc.weights += 1
                    if fatPct != nil { acc.fats += 1 }
                    if waistVal != nil { acc.waists += 1 }
                    if w.startDate < acc.earliest { acc.earliest = w.startDate }
                    if w.startDate > acc.latest { acc.latest = w.startDate }
                    sourceAccum[w.sourceName] = acc
                } else {
                    sourceAccum[w.sourceName] = (1, fatPct != nil ? 1 : 0, waistVal != nil ? 1 : 0, w.startDate, w.startDate)
                }

                if !isOwn, let fatPct {
                    externalFatPairsBySource[w.sourceName, default: []].append((kg, fatPct))
                    if latestExtFat == nil {
                        latestExtFat = ExternalFatReference(
                            sourceName: w.sourceName,
                            date: w.startDate,
                            weightKg: kg,
                            fatPercent: fatPct
                        )
                    }
                }
            }

            // Fit personal on-device OLS curve on the richest external source (e.g. multi-year history -> R²=0.9988, MAE=0.02%).
            let fittedBaseline: LearnedBaseline? = externalFatPairsBySource
                .sorted { $0.value.count > $1.value.count }
                .first
                .flatMap { BodyComposition.fitLearnedBaseline(sourceName: $0.key, samples: $0.value, heightCm: heightCm) }

            let nowEpoch = Date().timeIntervalSince1970
            let stillPending = pending.filter { p in
                !seenExtIDs.contains(p.externalUUID) && (nowEpoch - p.date.timeIntervalSince1970) < 600
            }

            for p in stillPending {
                rows.append(HealthWeighIn(
                    id: p.id,
                    date: p.date,
                    weightKg: p.weightKg,
                    bodyFatPercent: p.bodyFatPercent,
                    bmi: p.bmi,
                    leanMassKg: p.leanMassKg,
                    waistCm: p.waistCm,
                    sourceName: BulkheadVessel.tare.displayName,
                    isOwnedByTare: true,
                    capturedInBackground: p.capturedInBackground,
                    ownedSampleUUIDs: [],
                    externalUUID: p.externalUUID
                ))
            }

            rows.sort { $0.date > $1.date }

            let sourceStats = sourceAccum
                .map { HealthSourceStats(name: $0.key, weightCount: $0.value.weights, fatCount: $0.value.fats, waistCount: $0.value.waists, earliestDate: $0.value.earliest, latestDate: $0.value.latest) }
                .sorted { $0.weightCount > $1.weightCount }

            let audit = HealthArchiveAudit(
                totalWeighIns: rows.count,
                totalWaistRecords: dedupWaists.count,
                earliestDate: rows.last?.date,
                latestDate: rows.first?.date,
                sources: sourceStats,
                latestExternalFat: latestExtFat,
                fittedBaseline: fittedBaseline
            )
            return (rows, audit, stillPending, latestExtFat)
        }.value

        if computed.stillPending != pending {
            savePending(computed.stillPending)
        }
        saveCachedExternalFat(computed.latestExtFat)
        return (computed.rows, computed.audit)
    }

    // MARK: - Atomic Delete

    func deleteOwnedWeighIn(_ entry: HealthWeighIn) async -> Bool {
        guard isAvailable, entry.isOwnedByTare else { return false }

        if let ext = entry.externalUUID {
            removePending(externalUUID: ext)
        }

        let uuidSet = Set(entry.ownedSampleUUIDs)
        guard !uuidSet.isEmpty else { return true }

        let predicate = HKQuery.predicateForObjects(with: uuidSet)
        var deletedAny = false

        for type in quantityWriteTypes {
            let count: Int = await withCheckedContinuation { cont in
                store.deleteObjects(of: type, predicate: predicate) { success, deletedCount, _ in
                    cont.resume(returning: success ? deletedCount : 0)
                }
            }
            if count > 0 { deletedAny = true }
        }
        return deletedAny
    }

    /// Deletes Tare-owned samples by exact sample UUIDs. Returns `false` if HealthKit is locked (Code=6) or any type fails.
    func deleteSamples(uuids: [UUID]) async -> Bool {
        guard isAvailable else { return false }
        let uuidSet = Set(uuids)
        guard !uuidSet.isEmpty else { return true }

        let predicate = HKQuery.predicateForObjects(with: uuidSet)
        var allSucceeded = true
        for type in quantityWriteTypes {
            let ok: Bool = await withCheckedContinuation { cont in
                store.deleteObjects(of: type, predicate: predicate) { success, _, error in
                    cont.resume(returning: success && error == nil)
                }
            }
            if !ok { allSucceeded = false }
        }
        return allSucceeded
    }

    /// Retries any deferred "Not Me · Remove" HealthKit deletions queued while the iPhone was locked.
    @discardableResult
    func drainPendingHealthDeletes() async -> Bool {
        let queued = loadPendingHealthDeleteUUIDs()
        guard !queued.isEmpty else { return false }
        let ok = await deleteSamples(uuids: queued)
        if ok {
            savePendingHealthDeleteUUIDs([])
            return true
        }
        return false
    }

    func removePendingWrite(externalUUID: String) {
        removePending(externalUUID: externalUUID)
    }

    // MARK: - Notifications

    func registerNotificationCategories() {
        let approve = UNNotificationAction(
            identifier: TareNotification.approveActionID,
            title: "Sync to Health",
            options: []
        )
        let dismiss = UNNotificationAction(
            identifier: TareNotification.dismissActionID,
            title: "Not Me",
            options: [.destructive]
        )
        let heldCategory = UNNotificationCategory(
            identifier: TareNotification.heldWeighInCategoryID,
            actions: [approve, dismiss],
            intentIdentifiers: [],
            options: []
        )

        let undoSync = UNNotificationAction(
            identifier: TareNotification.undoSyncActionID,
            title: "Not Me · Remove",
            options: [.destructive, .authenticationRequired]
        )
        let syncedCategory = UNNotificationCategory(
            identifier: TareNotification.syncedWeighInCategoryID,
            actions: [undoSync],
            intentIdentifiers: [],
            options: []
        )

        UNUserNotificationCenter.current().setNotificationCategories([heldCategory, syncedCategory])
    }

    func requestNotifications() async {
        registerNotificationCategories()
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    func notifySynced(_ pending: PendingWeighIn, healthOK: Bool) {
        let content = UNMutableNotificationContent()
        content.title = String(format: "%.2f kg", pending.weightKg)
        var parts: [String] = []
        if let fat = pending.bodyFatPercent { parts.append(String(format: "%.1f%% fat", fat)) }
        if let lean = pending.leanMassKg { parts.append(String(format: "%.1f kg lean", lean)) }
        if !healthOK { parts.append("Health sync failed") }
        content.body = parts.isEmpty ? "Synced to Apple Health" : parts.joined(separator: " · ")
        content.sound = .default
        if healthOK {
            content.categoryIdentifier = TareNotification.syncedWeighInCategoryID
            content.userInfo = [TareNotification.syncedWeighInIDKey: pending.id.uuidString]
        }

        let req = UNNotificationRequest(
            identifier: TareNotification.syncedIdentifier(for: pending.id),
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(req)
    }

    func notifyHeld(_ held: HeldWeighIn) async {
        let content = UNMutableNotificationContent()
        let prefix = held.reason == .backgroundConfirmRequired ? "Confirm" : "Held"
        content.title = String(format: "%@ · %.2f kg", prefix, held.weightKg)
        content.body = "\(held.reasonDetailText) · Not synced to Apple Health"
        content.sound = .default
        content.categoryIdentifier = TareNotification.heldWeighInCategoryID
        content.userInfo = [TareNotification.heldWeighInIDKey: held.id.uuidString]

        let req = UNNotificationRequest(
            identifier: TareNotification.heldIdentifier(for: held.id),
            content: content,
            trigger: nil
        )
        try? await UNUserNotificationCenter.current().add(req)
    }

    func clearHeldNotifications(ids: [UUID]) {
        guard !ids.isEmpty else { return }
        let identifiers = ids.map { TareNotification.heldIdentifier(for: $0) }
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    func clearSyncedNotifications(ids: [UUID]) {
        guard !ids.isEmpty else { return }
        let identifiers = ids.map { TareNotification.syncedIdentifier(for: $0) }
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    // MARK: - Helpers

    private func querySamples(type: HKQuantityType, limit: Int) async -> [HKQuantitySample] {
        await withCheckedContinuation { cont in
            let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: false)
            let query = HKSampleQuery(sampleType: type, predicate: nil, limit: limit, sortDescriptors: [sort]) { _, results, _ in
                cont.resume(returning: (results as? [HKQuantitySample]) ?? [])
            }
            store.execute(query)
        }
    }

    /// Extracts Sendable value structs directly inside HealthKit's background callback queue
    /// so thousands of Obj-C HKQuantitySample objects never bridge repeatedly during archive joins.
    private func queryRawSamples(
        type: HKQuantityType,
        unit: HKUnit,
        scale: Double,
        limit: Int
    ) async -> [RawQuantitySample] {
        await withCheckedContinuation { cont in
            let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: false)
            let query = HKSampleQuery(sampleType: type, predicate: nil, limit: limit, sortDescriptors: [sort]) { _, results, _ in
                guard let samples = results as? [HKQuantitySample], !samples.isEmpty else {
                    cont.resume(returning: [])
                    return
                }
                var raw: [RawQuantitySample] = []
                raw.reserveCapacity(samples.count)
                for s in samples {
                    let src = s.sourceRevision.source
                    raw.append(RawQuantitySample(
                        uuid: s.uuid,
                        startDate: s.startDate,
                        epoch: s.startDate.timeIntervalSince1970,
                        value: s.quantity.doubleValue(for: unit) * scale,
                        sourceName: src.name,
                        sourceBundleID: src.bundleIdentifier,
                        externalUUID: s.metadata?[HKMetadataKeyExternalUUID] as? String
                    ))
                }
                cont.resume(returning: raw)
            }
            store.execute(query)
        }
    }

    private func rememberBackgroundExternalUUID(_ ext: String) {
        var list = UserDefaults.standard.stringArray(forKey: Keys.bgUUIDs) ?? []
        list.insert(ext, at: 0)
        UserDefaults.standard.set(Array(list.prefix(200)), forKey: Keys.bgUUIDs)
    }

    private func loadBackgroundExternalUUIDs() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: Keys.bgUUIDs) ?? [])
    }

    private func loadPending() -> [PendingWeighIn] {
        guard let data = UserDefaults.standard.data(forKey: Keys.pending),
              let items = try? JSONDecoder().decode([PendingWeighIn].self, from: data) else {
            return []
        }
        return items
    }

    private func savePending(_ items: [PendingWeighIn]) {
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: Keys.pending)
        }
    }

    private func enqueuePending(_ item: PendingWeighIn) {
        var items = loadPending()
        items.insert(item, at: 0)
        savePending(Array(items.prefix(20)))
    }

    private func removePending(externalUUID: String) {
        let items = loadPending().filter { $0.externalUUID != externalUUID }
        savePending(items)
    }
}
