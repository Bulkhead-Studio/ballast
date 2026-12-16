// GramSharedStore — App Group snapshot & pending widget-tap queue shared by Gram and GramWidget.
// INVARIANT: UserDefaults suite stays accessible under completeUntilFirstUserAuthentication;
// midnight rollovers zero out stale day counts, and widget taps never drop before SwiftData sync.
// WHY: Guarantees WidgetKit buttons update instantly and reconcile losslessly into Apple Health.

import Foundation

struct GramWidgetSnapshot: Codable, Equatable, Sendable {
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

    func normalized(for todayDateString: String) -> GramWidgetSnapshot {
        guard dateString == todayDateString else {
            return GramWidgetSnapshot(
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

enum GramSharedStore {
    private static let snapshotKey = "gram.widget.snapshot.v1"
    private static let pendingDeltasKey = "gram.widget.pendingDeltas.v1"
    private static let pendingMealsKey = "gram.widget.pendingMeals.v1"

    static func widgetSnapshot(from defaults: UserDefaults = GramConfig.sharedDefaults) -> GramWidgetSnapshot? {
        guard GramConfig.storeReady(in: defaults) else { return nil }
        return loadSnapshot(from: defaults)
    }

    static func loadSnapshot(
        from defaults: UserDefaults = GramConfig.sharedDefaults,
        today: Date = .now,
        calendar: Calendar = .current
    ) -> GramWidgetSnapshot {
        let todayKey = today.isoDateString(calendar: calendar)
        guard let data = defaults.data(forKey: snapshotKey),
              let decoded = try? JSONDecoder().decode(GramWidgetSnapshot.self, from: data) else {
            return GramWidgetSnapshot(dateString: todayKey)
        }
        return decoded.normalized(for: todayKey)
    }

    // The app and its extension are separate processes. Coordinate on one App Group URL,
    // refreshing and committing the shared defaults inside the same exclusive operation.
    private static func transaction<T>(_ defaults: UserDefaults, _ body: () throws -> T) throws -> T {
        let group = GramConfig.appGroupID
        let directory = group.isEmpty ? FileManager.default.temporaryDirectory
            : FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
        guard let directory else { throw CocoaError(.fileWriteNoPermission) }
        let lock = directory.appending(path: "GramInbox.lock")
        var failure: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator().coordinate(writingItemAt: lock, error: &failure) { _ in
            result = Result {
                guard defaults.synchronize() else { throw CocoaError(.fileReadUnknown) }
                let value = try body()
                guard defaults.synchronize() else { throw CocoaError(.fileWriteUnknown) }
                return value
            }
        }
        if let failure { throw failure }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        return try result.get()
    }

    private static func queue<T: Decodable>(_ key: String, in defaults: UserDefaults) throws -> [T] {
        guard let stored = defaults.object(forKey: key) else { return [] }
        guard let data = stored as? Data else { throw CocoaError(.fileReadCorruptFile) }
        return try JSONDecoder().decode([T].self, from: data)
    }

    static func saveSnapshot(
        _ snapshot: GramWidgetSnapshot,
        to defaults: UserDefaults = GramConfig.sharedDefaults
    ) throws {
        try transaction(defaults) {
            // A new event may have arrived between the SwiftData save and this refresh.
            let taps: [PendingWidgetDelta] = try queue(pendingDeltasKey, in: defaults)
            let meals: [PendingExternalMeal] = try queue(pendingMealsKey, in: defaults)
            guard !taps.contains(where: { $0.dateString == snapshot.dateString }),
                  !meals.contains(where: { $0.dateString == snapshot.dateString }) else { return }
            defaults.set(try JSONEncoder().encode(snapshot), forKey: snapshotKey)
        }
    }

    private static func enqueue<T: Codable>(
        _ event: T, key: String, defaults: UserDefaults, now: Date, calendar: Calendar,
        update: (inout GramWidgetSnapshot) -> Void
    ) -> GramWidgetSnapshot? {
        try? transaction(defaults) {
            guard GramConfig.storeReady(in: defaults) else { throw CocoaError(.fileWriteNoPermission) }
            var pending: [T] = try queue(key, in: defaults)
            pending.append(event)
            var snapshot = loadSnapshot(from: defaults, today: now, calendar: calendar)
            update(&snapshot)
            let encoded = try JSONEncoder().encode(snapshot)
            defaults.set(try JSONEncoder().encode(pending), forKey: key)
            defaults.set(encoded, forKey: snapshotKey)
            return snapshot
        }
    }

    @discardableResult
    static func recordWidgetTap(
        categoryRaw: String,
        delta: Double = 1.0,
        now: Date = .now,
        calendar: Calendar = .current,
        defaults: UserDefaults = GramConfig.sharedDefaults
    ) -> GramWidgetSnapshot? {
        let field: WritableKeyPath<GramWidgetSnapshot, Double>
        switch categoryRaw {
        case "protein": field = \.proteinCurrent
        case "carb": field = \.carbCurrent
        case "fat": field = \.fatCurrent
        case "alcohol": field = \.alcoholCurrent
        case "cheat": field = \.cheatCurrent
        default: return nil
        }
        let event = PendingWidgetDelta(dateString: now.isoDateString(calendar: calendar),
                                       categoryRaw: categoryRaw, delta: delta, timestamp: now)
        return enqueue(event, key: pendingDeltasKey, defaults: defaults, now: now, calendar: calendar) { snapshot in
            snapshot[keyPath: field] = max(0, snapshot[keyPath: field] + delta)
            snapshot.recalculateCalories()
        }
    }

    static func loadPendingDeltas(
        from defaults: UserDefaults = GramConfig.sharedDefaults
    ) throws -> [PendingWidgetDelta] {
        try transaction(defaults) { try queue(pendingDeltasKey, in: defaults) }
    }

    static func acknowledgeTaps(_ ids: Set<UUID>, in defaults: UserDefaults) throws {
        try transaction(defaults) {
            let events: [PendingWidgetDelta] = try queue(pendingDeltasKey, in: defaults)
            defaults.set(try JSONEncoder().encode(events.filter { !ids.contains($0.id) }), forKey: pendingDeltasKey)
        }
    }

    @discardableResult
    static func recordExternalMeal(
        _ meal: PendingExternalMeal,
        now: Date = .now,
        calendar: Calendar = .current,
        defaults: UserDefaults = GramConfig.sharedDefaults
    ) -> GramWidgetSnapshot? {
        enqueue(meal, key: pendingMealsKey, defaults: defaults, now: now, calendar: calendar) { snapshot in
            guard meal.dateString == snapshot.dateString else { return }
            snapshot.proteinCurrent = max(0, snapshot.proteinCurrent + meal.proteinPoints)
            snapshot.carbCurrent = max(0, snapshot.carbCurrent + meal.carbPoints)
            snapshot.fatCurrent = max(0, snapshot.fatCurrent + meal.fatPoints)
            snapshot.alcoholCurrent = max(0, snapshot.alcoholCurrent + meal.alcoholPoints)
            snapshot.cheatCurrent = max(0, snapshot.cheatCurrent + meal.cheatPoints)
            snapshot.recalculateCalories()
        }
    }

    static func loadPendingExternalMeals(
        from defaults: UserDefaults = GramConfig.sharedDefaults
    ) throws -> [PendingExternalMeal] {
        try transaction(defaults) { try queue(pendingMealsKey, in: defaults) }
    }

    static func acknowledgeMeals(_ ids: Set<UUID>, in defaults: UserDefaults) throws {
        try transaction(defaults) {
            let meals: [PendingExternalMeal] = try queue(pendingMealsKey, in: defaults)
            defaults.set(try JSONEncoder().encode(meals.filter { !ids.contains($0.id) }), forKey: pendingMealsKey)
        }
    }
}

private extension GramWidgetSnapshot {
    mutating func recalculateCalories() {
        totalCalories = (proteinCurrent + carbCurrent + alcoholCurrent + cheatCurrent) * 200 + fatCurrent * 120
    }
}
