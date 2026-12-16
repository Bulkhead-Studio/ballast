// GramInboxIngestor — Commit App Group widget taps and Shortcut meals to the food log.
// INVARIANT: Save before acknowledging events and use stable IDs to deduplicate retries.
// WHY: Extensions can finish logging while the app is suspended or locked.

import Foundation
import SwiftData

@MainActor
enum GramInboxIngestor {
    /// The event UUID travels with the row so a crash after save can safely replay a tap.
    static func reconcileWidgetTaps(
        in context: ModelContext, defaults: UserDefaults = GramConfig.sharedDefaults
    ) throws -> [DailyLog] {
        let pending = try GramSharedStore.loadPendingDeltas(from: defaults)
        guard !pending.isEmpty else { return [] }
        let history = try context.fetch(FetchDescriptor<DailyLog>())
        var touched: [String: DailyLog] = [:]
        for event in pending {
            guard let category = PointCategory(rawValue: event.categoryRaw) else { continue }
            let log: DailyLog
            if let existing = touched[event.dateString] ?? history.first(where: { $0.dateString == event.dateString }) {
                log = existing
            } else {
                log = DailyLog(dateString: event.dateString)
                context.insert(log)
            }
            touched[event.dateString] = log
            guard !log.entries.contains(where: { $0.id == event.id }) else { continue }
            let entry = PointEntry(category: category, delta: event.delta, timestamp: event.timestamp)
            entry.id = event.id
            entry.label = "Widget"
            log.entries.append(entry)
            log.apply(delta: event.delta, to: category)
        }
        try context.save()
        try GramSharedStore.acknowledgeTaps(Set(pending.map(\.id)), in: defaults)
        return Array(touched.values)
    }

    /// Drains App Group `PendingExternalMeal` records queued by `LogGramMealIntent` into SwiftData.
    static func reconcilePendingExternalMeals(
        in context: ModelContext,
        defaults: UserDefaults = GramConfig.sharedDefaults
    ) throws -> [DailyLog] {
        let pending = try GramSharedStore.loadPendingExternalMeals(from: defaults)
        guard !pending.isEmpty else { return [] }

        let existingLogs = try context.fetch(FetchDescriptor<DailyLog>())
        var logsByDate: [String: DailyLog] = [:]
        for log in existingLogs {
            logsByDate[log.dateString] = log
        }

        var touchedDates = Set<String>()

        for meal in pending {
            let log: DailyLog
            if let existing = logsByDate[meal.dateString] {
                log = existing
            } else {
                let created = DailyLog(dateString: meal.dateString)
                context.insert(created)
                logsByDate[meal.dateString] = created
                log = created
            }

            guard log.shortcutMealIDs?.contains(meal.id) != true,
                  !log.entries.contains(where: { $0.mealGroupId == meal.id }) else { continue }
            log.shortcutMealIDs = (log.shortcutMealIDs ?? []) + [meal.id]

            let trimmedLabel = meal.label.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayLabel = trimmedLabel.isEmpty ? "Meal" : trimmedLabel
            let normalizedEmoji = meal.emoji?.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedNote = meal.note?.trimmingCharacters(in: .whitespacesAndNewlines)

            let pairs: [(PointCategory, Double)] = [
                (.protein, meal.proteinPoints),
                (.carb, meal.carbPoints),
                (.fat, meal.fatPoints),
                (.alcohol, meal.alcoholPoints),
                (.cheat, meal.cheatPoints)
            ].filter { $0.1 > 0 }

            for (category, delta) in pairs {
                let entry = PointEntry(category: category, delta: delta, timestamp: meal.timestamp)
                entry.label = displayLabel
                entry.emoji = (normalizedEmoji?.isEmpty == false) ? normalizedEmoji : nil
                entry.note = (normalizedNote?.isEmpty == false) ? normalizedNote : nil
                entry.mealGroupId = meal.id
                entry.log = log
                log.entries.append(entry)
            }

            if let fiber = meal.fiberGrams, fiber > 0 {
                log.fiberGrams = max(0, log.fiberGrams + fiber)
            }
            if let water = meal.waterMilliliters, water > 0 {
                log.waterMilliliters = max(0, log.waterMilliliters + water)
            }

            log.recalculateTotals()
            touchedDates.insert(meal.dateString)
        }

        try context.save()
        try GramSharedStore.acknowledgeMeals(Set(pending.map(\.id)), in: defaults)
        return touchedDates.sorted().compactMap { logsByDate[$0] }
    }
}
