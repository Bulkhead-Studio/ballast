// NutritionSharedStore — App Group snapshot & pending widget-tap queue shared by Nutrition and NutritionWidget.
// INVARIANT: UserDefaults suite stays accessible under completeUntilFirstUserAuthentication;
// midnight rollovers zero out stale day counts, and widget taps never drop before SwiftData sync.
// WHY: Guarantees WidgetKit buttons update instantly and reconcile losslessly into Apple Health.

import Foundation

struct NutritionWidgetSnapshot: Codable, Equatable, Sendable {
    var proteinCurrent: Double = 0
    var carbCurrent: Double = 0
    var fatCurrent: Double = 0
    var alcoholCurrent: Double = 0
    var cheatCurrent: Double = 0
    var totalCalories: Double = 0

    var proteinTarget: Double = 7.0
    var carbTarget: Double = 3.5
    var fatTarget: Double = 3.5
    var targetCalories: Double = 2520

    var dateString: String = ""

    func progress(for letter: String) -> Double {
        switch letter {
        case "P": proteinTarget > 0 ? proteinCurrent / proteinTarget : 0
        case "C": carbTarget > 0 ? carbCurrent / carbTarget : 0
        case "F": fatTarget > 0 ? fatCurrent / fatTarget : 0
        default: 0
        }
    }

    var calorieProgress: Double {
        targetCalories > 0 ? totalCalories / targetCalories : 0
    }

    func normalized(for todayDateString: String) -> NutritionWidgetSnapshot {
        guard dateString == todayDateString else {
            return NutritionWidgetSnapshot(
                proteinCurrent: 0,
                carbCurrent: 0,
                fatCurrent: 0,
                alcoholCurrent: 0,
                cheatCurrent: 0,
                totalCalories: 0,
                proteinTarget: proteinTarget,
                carbTarget: carbTarget,
                fatTarget: fatTarget,
                targetCalories: targetCalories,
                dateString: todayDateString
            )
        }
        return self
    }
}

struct PendingWidgetDelta: Codable, Equatable, Sendable {
    let id: UUID
    let dateString: String
    let categoryRaw: String
    let delta: Double
    let timestamp: Date

    init(
        id: UUID = UUID(),
        dateString: String,
        categoryRaw: String,
        delta: Double,
        timestamp: Date = .now
    ) {
        self.id = id
        self.dateString = dateString
        self.categoryRaw = categoryRaw
        self.delta = delta
        self.timestamp = timestamp
    }
}

struct PendingExternalMeal: Codable, Equatable, Sendable {
    let id: UUID
    let dateString: String
    let proteinPoints: Double
    let carbPoints: Double
    let fatPoints: Double
    let alcoholPoints: Double
    let cheatPoints: Double
    let fiberGrams: Double?
    let waterMilliliters: Double?
    let label: String
    let emoji: String?
    let note: String?
    let timestamp: Date

    init(
        id: UUID = UUID(),
        dateString: String,
        proteinPoints: Double = 0,
        carbPoints: Double = 0,
        fatPoints: Double = 0,
        alcoholPoints: Double = 0,
        cheatPoints: Double = 0,
        fiberGrams: Double? = nil,
        waterMilliliters: Double? = nil,
        label: String,
        emoji: String? = nil,
        note: String? = nil,
        timestamp: Date = .now
    ) {
        self.id = id
        self.dateString = dateString
        self.proteinPoints = max(0, proteinPoints)
        self.carbPoints = max(0, carbPoints)
        self.fatPoints = max(0, fatPoints)
        self.alcoholPoints = max(0, alcoholPoints)
        self.cheatPoints = max(0, cheatPoints)
        self.fiberGrams = fiberGrams.flatMap { $0 > 0 ? $0 : nil }
        self.waterMilliliters = waterMilliliters.flatMap { $0 > 0 ? $0 : nil }
        self.label = label
        self.emoji = emoji
        self.note = note
        self.timestamp = timestamp
    }

    var estimatedCalories: Double {
        (proteinPoints * 200) +
        (carbPoints * 200) +
        (fatPoints * 120) +
        (alcoholPoints * 200) +
        (cheatPoints * 200)
    }
}

enum NutritionSharedStore {
    private static let snapshotKey = "gram.widget.snapshot.v1"
    private static let pendingDeltasKey = "gram.widget.pendingDeltas.v1"
    private static let pendingMealsKey = "gram.widget.pendingMeals.v1"

    static func widgetSnapshot(from defaults: UserDefaults = NutritionConfig.sharedDefaults) -> NutritionWidgetSnapshot? {
        guard NutritionConfig.isEnabled(in: defaults) else { return nil }
        return loadSnapshot(from: defaults)
    }

    static func loadSnapshot(
        from defaults: UserDefaults = NutritionConfig.sharedDefaults,
        today: Date = .now,
        calendar: Calendar = .current
    ) -> NutritionWidgetSnapshot {
        let todayKey = today.isoDateString(calendar: calendar)
        guard let data = defaults.data(forKey: snapshotKey),
              let decoded = try? JSONDecoder().decode(NutritionWidgetSnapshot.self, from: data) else {
            return NutritionWidgetSnapshot(dateString: todayKey)
        }
        return decoded.normalized(for: todayKey)
    }

    static func saveSnapshot(
        _ snapshot: NutritionWidgetSnapshot,
        to defaults: UserDefaults = NutritionConfig.sharedDefaults
    ) {
        if let data = try? JSONEncoder().encode(snapshot) {
            defaults.set(data, forKey: snapshotKey)
        }
    }

    @discardableResult
    static func recordWidgetTap(
        categoryRaw: String,
        delta: Double = 1.0,
        now: Date = .now,
        calendar: Calendar = .current,
        defaults: UserDefaults = NutritionConfig.sharedDefaults
    ) -> NutritionWidgetSnapshot? {
        guard NutritionConfig.isEnabled(in: defaults) else { return nil }
        let todayKey = now.isoDateString(calendar: calendar)
        var snapshot = loadSnapshot(from: defaults, today: now, calendar: calendar)

        switch categoryRaw {
        case "protein":
            snapshot.proteinCurrent = max(0, snapshot.proteinCurrent + delta)
        case "carb":
            snapshot.carbCurrent = max(0, snapshot.carbCurrent + delta)
        case "fat":
            snapshot.fatCurrent = max(0, snapshot.fatCurrent + delta)
        case "alcohol":
            snapshot.alcoholCurrent = max(0, snapshot.alcoholCurrent + delta)
        case "cheat":
            snapshot.cheatCurrent = max(0, snapshot.cheatCurrent + delta)
        default:
            return nil
        }

        snapshot.dateString = todayKey
        snapshot.totalCalories =
            (snapshot.proteinCurrent * 200) +
            (snapshot.carbCurrent * 200) +
            (snapshot.fatCurrent * 120) +
            (snapshot.alcoholCurrent * 200) +
            (snapshot.cheatCurrent * 200)

        saveSnapshot(snapshot, to: defaults)

        var pending = loadPendingDeltas(from: defaults)
        pending.append(
            PendingWidgetDelta(
                dateString: todayKey,
                categoryRaw: categoryRaw,
                delta: delta,
                timestamp: now
            )
        )
        savePendingDeltas(pending, to: defaults)
        return snapshot
    }

    static func loadPendingDeltas(
        from defaults: UserDefaults = NutritionConfig.sharedDefaults
    ) -> [PendingWidgetDelta] {
        guard let data = defaults.data(forKey: pendingDeltasKey),
              let decoded = try? JSONDecoder().decode([PendingWidgetDelta].self, from: data) else {
            return []
        }
        return decoded
    }

    static func acknowledgeTaps(_ ids: Set<UUID>, in defaults: UserDefaults) {
        let remaining = loadPendingDeltas(from: defaults).filter { !ids.contains($0.id) }
        savePendingDeltas(remaining, to: defaults)
    }

    private static func savePendingDeltas(
        _ deltas: [PendingWidgetDelta],
        to defaults: UserDefaults
    ) {
        if let data = try? JSONEncoder().encode(deltas) {
            defaults.set(data, forKey: pendingDeltasKey)
        }
    }

    @discardableResult
    static func recordExternalMeal(
        _ meal: PendingExternalMeal,
        now: Date = .now,
        calendar: Calendar = .current,
        defaults: UserDefaults = NutritionConfig.sharedDefaults
    ) -> NutritionWidgetSnapshot? {
        guard NutritionConfig.isEnabled(in: defaults) else { return nil }
        let todayKey = now.isoDateString(calendar: calendar)
        var snapshot = loadSnapshot(from: defaults, today: now, calendar: calendar)

        if meal.dateString == todayKey {
            snapshot.proteinCurrent = max(0, snapshot.proteinCurrent + meal.proteinPoints)
            snapshot.carbCurrent = max(0, snapshot.carbCurrent + meal.carbPoints)
            snapshot.fatCurrent = max(0, snapshot.fatCurrent + meal.fatPoints)
            snapshot.alcoholCurrent = max(0, snapshot.alcoholCurrent + meal.alcoholPoints)
            snapshot.cheatCurrent = max(0, snapshot.cheatCurrent + meal.cheatPoints)
            snapshot.dateString = todayKey
            snapshot.totalCalories =
                (snapshot.proteinCurrent * 200) +
                (snapshot.carbCurrent * 200) +
                (snapshot.fatCurrent * 120) +
                (snapshot.alcoholCurrent * 200) +
                (snapshot.cheatCurrent * 200)
            saveSnapshot(snapshot, to: defaults)
        }

        var pending = loadPendingExternalMeals(from: defaults)
        pending.append(meal)
        savePendingExternalMeals(pending, to: defaults)
        return snapshot
    }

    static func loadPendingExternalMeals(
        from defaults: UserDefaults = NutritionConfig.sharedDefaults
    ) -> [PendingExternalMeal] {
        guard let data = defaults.data(forKey: pendingMealsKey),
              let decoded = try? JSONDecoder().decode([PendingExternalMeal].self, from: data) else {
            return []
        }
        return decoded
    }

    static func acknowledgeMeals(_ ids: Set<UUID>, in defaults: UserDefaults) {
        let remaining = loadPendingExternalMeals(from: defaults).filter { !ids.contains($0.id) }
        savePendingExternalMeals(remaining, to: defaults)
    }

    private static func savePendingExternalMeals(
        _ meals: [PendingExternalMeal],
        to defaults: UserDefaults
    ) {
        if let data = try? JSONEncoder().encode(meals) {
            defaults.set(data, forKey: pendingMealsKey)
        }
    }
}
