// HealthKitService — Apple Health kernel bridge for live weight trends and idempotent Dietary* writes.
// INVARIANT: Never persist a duplicate weight DB in SwiftData; never run HKQuery/deleteObjects before saving.
// WHY: Keeps the nutrition feature MCP watertight, zero-network, and lock-screen safe.

import Foundation
import HealthKit

@MainActor
@Observable
final class HealthKitService {
    enum PermissionStatus: Equatable, Sendable {
        case notDetermined
        case authorized
        case denied
    }

    var weightPermissionStatus: PermissionStatus = .notDetermined
    var nutritionPermissionStatus: PermissionStatus = .notDetermined
    var weightSamples: [WeightSample] = []
    var lastWeightSyncDate: Date?
    var lastNutritionSyncDate: Date?

    private var active = true
    var priorSourceOwnsToday: Bool { versionStore.belongsToPreviousSource(Date().isoDateString) }
    private let store = HKHealthStore()
    private let versionStore: NutritionSyncVersionStore
    private let calendar: Calendar
    private var nutritionDebounceTask: Task<Void, Never>?
    private var pendingSnapshots: [String: DailyNutritionSnapshot] = [:]

    private let weightType = HKQuantityType(.bodyMass)
    private let heightType = HKQuantityType(.height)
    private let writeNutritionTypes: Set<HKSampleType> = Set(
        DietaryNutrientKind.allCases.map(\.quantityType)
    )

    init(
        versionStore: NutritionSyncVersionStore = NutritionSyncVersionStore(),
        calendar: Calendar = .current
    ) {
        self.versionStore = versionStore
        self.calendar = calendar
        refreshNutritionPermissionStatus()
    }

    func deactivate() {
        active = false
        cancelNutritionWrites()
        weightSamples = []
    }

    func cancelNutritionWrites() {
        nutritionDebounceTask?.cancel()
        nutritionDebounceTask = nil
        pendingSnapshots.removeAll()
    }

    var readWeight: Bool = UserDefaults.standard.bool(forKey: "ballast.nutrition.weight") {
        didSet {
            UserDefaults.standard.set(readWeight, forKey: "ballast.nutrition.weight")
            if !readWeight { weightSamples.removeAll() }
        }
    }

    var writeNutrition: Bool = UserDefaults.standard.bool(forKey: "ballast.nutrition.write") {
        didSet {
            UserDefaults.standard.set(writeNutrition, forKey: "ballast.nutrition.write")
            if !writeNutrition { cancelNutritionWrites() }
        }
    }

    // MARK: - Availability

    var isAvailable: Bool { active && HKHealthStore.isHealthDataAvailable() }

    // MARK: - Permissions

    func refreshPermissionStatuses() async {
        refreshNutritionPermissionStatus()
        await refreshWeightReadStatus()
    }

    func requestWeightPermission() async {
        readWeight = true
        guard isAvailable else { return }
        do {
            try await store.requestAuthorization(toShare: [], read: [weightType, heightType])
            await refreshWeightReadStatus()
            await syncWeightHistory()
        } catch {
            weightPermissionStatus = .denied
        }
    }

    func requestNutritionPermission() async {
        guard isAvailable else { return }
        do {
            try await store.requestAuthorization(toShare: writeNutritionTypes, read: [])
            refreshNutritionPermissionStatus()
        } catch {
            nutritionPermissionStatus = .denied
        }
    }

    private func refreshNutritionPermissionStatus() {
        guard isAvailable else {
            nutritionPermissionStatus = .notDetermined
            return
        }
        let energyStatus = store.authorizationStatus(for: DietaryNutrientKind.energy.quantityType)
        switch energyStatus {
        case .sharingAuthorized:
            nutritionPermissionStatus = .authorized
        case .sharingDenied:
            nutritionPermissionStatus = .denied
        case .notDetermined:
            nutritionPermissionStatus = .notDetermined
        @unknown default:
            nutritionPermissionStatus = .notDetermined
        }
    }

    /// Apple hides read-only HealthKit permission from `authorizationStatus(for:)`.
    /// Check whether an authorization prompt is still unnecessary via `statusForAuthorizationRequest`.
    private func refreshWeightReadStatus() async {
        guard isAvailable else {
            weightPermissionStatus = .notDetermined
            return
        }
        do {
            let reqStatus = try await store.statusForAuthorizationRequest(toShare: [], read: [weightType])
            switch reqStatus {
            case .unnecessary:
                weightPermissionStatus = .authorized
            case .shouldRequest, .unknown:
                weightPermissionStatus = .notDetermined
            @unknown default:
                weightPermissionStatus = .notDetermined
            }
        } catch {
            weightPermissionStatus = .notDetermined
        }
    }

    // MARK: - Live Weight Read (Apple Health is SoT)

    func syncWeightHistory() async {
        guard readWeight, isAvailable else { return }
        await refreshWeightReadStatus()
        guard active, readWeight, weightPermissionStatus == .authorized else { return }

        let lookbackStart = calendar.date(byAdding: .year, value: -1, to: .now)
        let predicate = HKQuery.predicateForSamples(withStart: lookbackStart, end: nil)
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: weightType, predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.startDate, order: .forward)]
        )

        do {
            let hkSamples = try await descriptor.result(for: store)
            let raw = hkSamples.map { sample in
                WeightSample(
                    id: sample.uuid,
                    date: sample.startDate,
                    weightKg: sample.quantity.doubleValue(for: .gramUnit(with: .kilo))
                )
            }
            guard active, readWeight else { return }
            weightSamples = TrendCalculator.calculateEMA(entries: raw)
            lastWeightSyncDate = .now
        } catch {
            // Non-fatal (e.g. device locked under NSFileProtectionComplete); retain last in-memory snapshot.
        }
    }

    /// Reads the most recent height (cm) from Apple Health for Goal Wizard pre-population.
    func latestHeightCm() async -> Double? {
        guard readWeight, isAvailable else { return nil }
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: heightType)],
            sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)],
            limit: 1
        )
        guard let sample = try? await descriptor.result(for: store).first else { return nil }
        return sample.quantity.doubleValue(for: .meterUnit(with: .centi))
    }

    // MARK: - Locked-Screen-Safe Idempotent Nutrition Writes

    func scheduleNutritionWrite(log: DailyLog) {
        scheduleNutritionWrite(snapshot: log.nutritionSnapshot)
    }

    func scheduleNutritionWrite(snapshot: DailyNutritionSnapshot) {
        refreshNutritionPermissionStatus()
        guard writeNutrition, nutritionPermissionStatus == .authorized else { return }

        pendingSnapshots[snapshot.dateString] = snapshot
        nutritionDebounceTask?.cancel()
        nutritionDebounceTask = Task {
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            await flushPendingNutritionWrites()
        }
    }

    /// Immediately flushes all queued daily nutrition snapshots to Apple Health.
    /// Call on scene backgrounding so locked/backgrounded writes commit cleanly via HealthKit's journal.
    func flushPendingNutritionWrites() async {
        nutritionDebounceTask?.cancel()
        nutritionDebounceTask = nil

        guard isAvailable else { return }
        refreshNutritionPermissionStatus()
        guard writeNutrition, nutritionPermissionStatus == .authorized else { return }

        let queued = pendingSnapshots
        guard !queued.isEmpty else { return }
        pendingSnapshots.removeAll()

        for (_, snapshot) in queued.sorted(by: { $0.key < $1.key }) {
            guard active, writeNutrition else { return }
            let samples = NutritionSyncPayloadBuilder.buildSamples(
                for: snapshot,
                versionStore: versionStore,
                calendar: calendar
            )
            guard !samples.isEmpty else { continue }

            do {
                try await store.save(samples)
                versionStore.markSynced(snapshot)
                lastNutritionSyncDate = .now
            } catch {
                // Re-queue so the next point change or foreground flush retries cleanly.
                pendingSnapshots[snapshot.dateString] = snapshot
            }
        }
    }
}
