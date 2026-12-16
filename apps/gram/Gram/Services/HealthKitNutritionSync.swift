// HealthKitNutritionSync — Pure, locked-screen-safe HealthKit Dietary* payload builder & monotonic sync version store.
// INVARIANT: Never query or delete from HKHealthStore before saving; use HKMetadataKeySyncIdentifier +
// strictly monotonic HKMetadataKeySyncVersion so HealthKit atomically replaces prior samples with zero duplicates.
// WHY: HealthKit locks under NSFileProtectionComplete ~10s after screen lock; write-only saves journal cleanly.

import Foundation
import HealthKit

struct DailyNutritionSnapshot: Codable, Equatable, Sendable {
    let dateString: String
    let proteinPoints: Double
    let carbPoints: Double
    let fatPoints: Double
    let alcoholPoints: Double
    let cheatPoints: Double
    let fiberGrams: Double?
    let waterMilliliters: Double?

    init(
        dateString: String,
        proteinPoints: Double = 0,
        carbPoints: Double = 0,
        fatPoints: Double = 0,
        alcoholPoints: Double = 0,
        cheatPoints: Double = 0,
        fiberGrams: Double? = nil,
        waterMilliliters: Double? = nil
    ) {
        self.dateString = dateString
        self.proteinPoints = max(0, proteinPoints)
        self.carbPoints = max(0, carbPoints)
        self.fatPoints = max(0, fatPoints)
        self.alcoholPoints = max(0, alcoholPoints)
        self.cheatPoints = max(0, cheatPoints)
        self.fiberGrams = fiberGrams.map { max(0, $0) }
        self.waterMilliliters = waterMilliliters.map { max(0, $0) }
    }

    var estimatedCalories: Double {
        (proteinPoints * PointCategory.protein.caloriesPerPoint) +
        (carbPoints * PointCategory.carb.caloriesPerPoint) +
        (fatPoints * PointCategory.fat.caloriesPerPoint) +
        (alcoholPoints * PointCategory.alcohol.caloriesPerPoint) +
        (cheatPoints * PointCategory.cheat.caloriesPerPoint)
    }

    var estimatedProteinGrams: Double { proteinPoints * (PointCategory.protein.gramsPerPoint ?? 22.5) }
    var estimatedCarbGrams: Double { carbPoints * (PointCategory.carb.gramsPerPoint ?? 50) }
    var estimatedFatGrams: Double { fatPoints * (PointCategory.fat.gramsPerPoint ?? 13) }
}

enum DietaryNutrientKind: String, CaseIterable, Sendable {
    case energy
    case protein
    case carbohydrates
    case fatTotal
    case fiber
    case water

    static let coreKinds: [DietaryNutrientKind] = [.energy, .protein, .carbohydrates, .fatTotal]

    var quantityTypeIdentifier: HKQuantityTypeIdentifier {
        switch self {
        case .energy: .dietaryEnergyConsumed
        case .protein: .dietaryProtein
        case .carbohydrates: .dietaryCarbohydrates
        case .fatTotal: .dietaryFatTotal
        case .fiber: .dietaryFiber
        case .water: .dietaryWater
        }
    }

    var quantityType: HKQuantityType {
        HKQuantityType(quantityTypeIdentifier)
    }

    var unit: HKUnit {
        switch self {
        case .energy: .kilocalorie()
        case .protein, .carbohydrates, .fatTotal, .fiber: .gram()
        case .water: .literUnit(with: .milli)
        }
    }

    func syncIdentifier(for dateString: String) -> String {
        "studio.bulkhead.gram.daily.\(dateString).\(rawValue)"
    }
}

/// Persists monotonic HKMetadataKeySyncVersion counters and last-synced daily digests
/// in UserDefaults (completeUntilFirstUserAuthentication — safe while screen is locked).
final class NutritionSyncVersionStore: @unchecked Sendable {
    // Sync identifiers are scoped to their author's bundle. Preserve its published days.
    private static let originalGramDaysKey = "ballast.nutrition.previousSourceDays"
    private static let previousSourceKey = "gram.health.ballastDays.v1"
    private static let versionsKey = "gram.health.syncVersions.v1"
    private static let digestsKey = "gram.health.lastSyncedSnapshots.v1"

    private let defaults: UserDefaults
    private let lock = NSLock()

    init(defaults: UserDefaults = GramConfig.sharedDefaults) {
        self.defaults = defaults
    }

    func adoptExistingDays() {
        lock.withLock {
            guard defaults.object(forKey: Self.previousSourceKey) == nil else { return }
            // Ballast recorded the days that Gram had already exported before the merge.
            // If Ballast never opened this store, all existing exports belong to Gram.
            guard defaults.object(forKey: Self.originalGramDaysKey) != nil else { return }
            let originalDays = defaults.stringArray(forKey: Self.originalGramDaysKey) ?? []
            var days = Set(loadDigestsLocked().keys)
            // The old digest history is capped. Its version counters retain older days.
            let prefix = "studio.bulkhead.gram.daily."
            for identifier in loadVersionsLocked().keys where identifier.hasPrefix(prefix) {
                if let day = identifier.dropFirst(prefix.count).split(separator: ".").first {
                    days.insert(String(day))
                }
            }
            defaults.set(days.subtracting(originalDays).sorted(), forKey: Self.previousSourceKey)
        }
    }

    func belongsToPreviousSource(_ day: String) -> Bool {
        defaults.stringArray(forKey: Self.previousSourceKey)?.contains(day) == true
    }

    func nextVersion(for syncIdentifier: String) -> Int {
        lock.withLock {
            var versions = loadVersionsLocked()
            let next = (versions[syncIdentifier] ?? 0) + 1
            versions[syncIdentifier] = next
            saveVersionsLocked(versions)
            return next
        }
    }

    func currentVersion(for syncIdentifier: String) -> Int {
        lock.withLock {
            loadVersionsLocked()[syncIdentifier] ?? 0
        }
    }

    func lastSyncedSnapshot(for dateString: String) -> DailyNutritionSnapshot? {
        lock.withLock {
            loadDigestsLocked()[dateString]
        }
    }

    func markSynced(_ snapshot: DailyNutritionSnapshot) {
        lock.withLock {
            var digests = loadDigestsLocked()
            digests[snapshot.dateString] = snapshot
            // Keep ring bounded to the most recent 180 days to prevent unbounded defaults growth.
            if digests.count > 180 {
                let oldestKeys = digests.keys.sorted().prefix(digests.count - 180)
                for key in oldestKeys {
                    digests.removeValue(forKey: key)
                }
            }
            saveDigestsLocked(digests)
        }
    }

    func clearSyncedDigest(for dateString: String) {
        lock.withLock {
            var digests = loadDigestsLocked()
            digests.removeValue(forKey: dateString)
            saveDigestsLocked(digests)
        }
    }

    private func loadVersionsLocked() -> [String: Int] {
        guard let data = defaults.data(forKey: Self.versionsKey),
              let decoded = try? JSONDecoder().decode([String: Int].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private func saveVersionsLocked(_ versions: [String: Int]) {
        if let data = try? JSONEncoder().encode(versions) {
            defaults.set(data, forKey: Self.versionsKey)
        }
    }

    private func loadDigestsLocked() -> [String: DailyNutritionSnapshot] {
        guard let data = defaults.data(forKey: Self.digestsKey),
              let decoded = try? JSONDecoder().decode([String: DailyNutritionSnapshot].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private func saveDigestsLocked(_ digests: [String: DailyNutritionSnapshot]) {
        if let data = try? JSONEncoder().encode(digests) {
            defaults.set(data, forKey: Self.digestsKey)
        }
    }
}

/// Pure mapper converting a DailyNutritionSnapshot into idempotent HKQuantitySample payloads.
enum NutritionSyncPayloadBuilder {
    static func buildSamples(
        for snapshot: DailyNutritionSnapshot,
        versionStore: NutritionSyncVersionStore,
        calendar: Calendar = .current,
        force: Bool = false
    ) -> [HKQuantitySample] {
        guard !versionStore.belongsToPreviousSource(snapshot.dateString) else { return [] }
        let previous = versionStore.lastSyncedSnapshot(for: snapshot.dateString)
        if !force, previous == snapshot {
            return []
        }

        let startOfDay = Date.fromISODateString(snapshot.dateString, calendar: calendar)
            ?? calendar.startOfDay(for: .now)

        var entries: [(DietaryNutrientKind, Double)] = [
            (.energy, snapshot.estimatedCalories),
            (.protein, snapshot.estimatedProteinGrams),
            (.carbohydrates, snapshot.estimatedCarbGrams),
            (.fatTotal, snapshot.estimatedFatGrams)
        ]

        if let fiber = snapshot.fiberGrams, fiber > 0 {
            entries.append((.fiber, fiber))
        } else if let priorFiber = previous?.fiberGrams, priorFiber > 0 {
            // Overwrite previously synced fiber back to 0g without needing deleteObjects.
            entries.append((.fiber, 0))
        }

        if let water = snapshot.waterMilliliters, water > 0 {
            entries.append((.water, water))
        } else if let priorWater = previous?.waterMilliliters, priorWater > 0 {
            // Overwrite previously synced water back to 0mL without needing deleteObjects.
            entries.append((.water, 0))
        }

        return entries.map { kind, value in
            let syncID = kind.syncIdentifier(for: snapshot.dateString)
            let version = versionStore.nextVersion(for: syncID)
            let metadata: [String: Any] = [
                HKMetadataKeySyncIdentifier: syncID,
                HKMetadataKeySyncVersion: NSNumber(value: version),
                HKMetadataKeyWasUserEntered: false
            ]
            return HKQuantitySample(
                type: kind.quantityType,
                quantity: HKQuantity(unit: kind.unit, doubleValue: max(0, value)),
                start: startOfDay,
                end: startOfDay,
                metadata: metadata
            )
        }
    }
}
