// GramInboxIngestor — Reconciles delegated targets, Telegraph meals and App Group external meals into SwiftData.
// INVARIANT: Idempotent by mealGroupId == meal.id; coach upserts replace prior entries/extras without duplication,
// and cancelled meals remove ingested rows and return every touched DailyLog for Apple Health Dietary* resync.
// WHY: Bridges Mac AI coaches and silent Siri/Shortcuts intents into Gram's zero-network Apple Health kernel.

import BulkheadCore
import BulkheadHealth
import Foundation
import SwiftData

struct GramInboxReconcileResult {
    let touchedLogs: [DailyLog]
    let ingestedIDs: [UUID]
    let cancelledIDs: [UUID]
}

@MainActor
final class GramInboxIngestor {
    private static let appliedExtrasKey = "gram.inbox.appliedExtras.v1"

    private struct AppliedExtras: Codable, Equatable {
        let dateString: String
        let fiberGrams: Double
        let waterMilliliters: Double
    }

    private let store: any HealthContainerStore
    private let defaults: UserDefaults

    init(
        store: any HealthContainerStore,
        defaults: UserDefaults = GramConfig.sharedDefaults
    ) {
        self.store = store
        self.defaults = defaults
    }

    static func makeDefault() -> GramInboxIngestor {
        let resolved = CoordinatedContainerFileStore.resolveDefaultContainerURL(
            ubiquityContainerIdentifier: GramConfig.iCloudContainerID,
            fallbackAppFolderName: "BulkheadGram"
        )
        let store = CoordinatedContainerFileStore(rootURL: resolved.url)
        return GramInboxIngestor(store: store, defaults: GramConfig.sharedDefaults)
    }

    @discardableResult
    func reconcileTargets(in context: ModelContext) throws -> Bool {
        guard let goals = try context.fetch(FetchDescriptor<UserGoals>()).first else { return false }
        let current = GramTargets(
            revision: goals.targetsRevision ?? UUID(), base: goals.baseTargets,
            weekly: goals.useWeeklyDistribution, assignments: goals.dayTypeAssignments, profiles: goals.dayTypeTargets
        )
        return try GramTargetsInbox(store: store).reconcile(current) { next in
            let oldRevision = goals.targetsRevision
            let oldDate = goals.updatedAt
            let oldAssignments = goals.dayTypeAssignmentsData
            let oldProfiles = goals.dayTypeTargetsData
            goals.targetsRevision = next.revision
            if next.base != current.base {
                goals.proteinTarget = next.base.protein
                goals.carbTarget = next.base.carb
                goals.fatTarget = next.base.fat
            }
            goals.useWeeklyDistribution = next.weekly
            if next.assignments != current.assignments { goals.dayTypeAssignments = next.assignments }
            if next.profiles != current.profiles {
                goals.dayTypeTargets = Dictionary(uniqueKeysWithValues: next.profiles.compactMap { key, points in
                    DayType(rawValue: key).map { ($0, points) }
                })
            }
            if next != current { goals.updatedAt = .now }
            do {
                try context.save()
            } catch {
                // Leave unrelated pending entries in this context intact.
                goals.targetsRevision = oldRevision
                goals.proteinTarget = current.base.protein
                goals.carbTarget = current.base.carb
                goals.fatTarget = current.base.fat
                goals.useWeeklyDistribution = current.weekly
                goals.dayTypeAssignmentsData = oldAssignments
                goals.dayTypeTargetsData = oldProfiles
                goals.updatedAt = oldDate
                throw error
            }
        }
    }

    /// Reconciles `.pending` and `.cancelled` files in `inbox/gram-meals/` into SwiftData.
    func reconcile(in context: ModelContext) throws -> GramInboxReconcileResult {
        let meals = try store.loadGramMeals(status: nil)
        let actionable = meals.filter { $0.status == .pending || $0.status == .cancelled }
        guard !actionable.isEmpty else {
            return GramInboxReconcileResult(touchedLogs: [], ingestedIDs: [], cancelledIDs: [])
        }

        let existingLogs = try context.fetch(FetchDescriptor<DailyLog>())
        var logsByDate: [String: DailyLog] = [:]
        for log in existingLogs {
            logsByDate[log.dateString] = log
        }

        var touchedDates = Set<String>()
        var ingestedIDs: [UUID] = []
        var cancelledIDs: [UUID] = []
        var extrasLedger = loadAppliedExtras()

        func getOrCreateLog(for dateString: String) -> DailyLog {
            if let existing = logsByDate[dateString] {
                return existing
            }
            let created = DailyLog(dateString: dateString)
            context.insert(created)
            logsByDate[dateString] = created
            return created
        }

        func revertPreviouslyAppliedMeal(id: UUID) {
            if let prior = extrasLedger.removeValue(forKey: id.uuidString) {
                if let priorLog = logsByDate[prior.dateString] {
                    priorLog.fiberGrams = max(0, priorLog.fiberGrams - prior.fiberGrams)
                    priorLog.waterMilliliters = max(0, priorLog.waterMilliliters - prior.waterMilliliters)
                    touchedDates.insert(prior.dateString)
                }
            }

            for log in logsByDate.values {
                let matches = log.entries.filter { $0.mealGroupId == id }
                guard !matches.isEmpty else { continue }
                log.entries.removeAll { $0.mealGroupId == id }
                for entry in matches {
                    context.delete(entry)
                }
                log.recalculateTotals()
                touchedDates.insert(log.dateString)
            }
        }

        for meal in actionable {
            if let delegation = meal.delegation, !delegation.isCurrent(in: store, for: .nutritionWrite) {
                continue
            }
            switch meal.status {
            case .pending:
                guard (try? GramMealValidator.validate(meal)) != nil else {
                    continue
                }

                revertPreviouslyAppliedMeal(id: meal.id)

                let log = getOrCreateLog(for: meal.dateString)
                let timestamp = meal.updatedAt ?? meal.createdAt ?? Date()
                let trimmedLabel = meal.label.trimmingCharacters(in: .whitespacesAndNewlines)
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
                    let entry = PointEntry(category: category, delta: delta, timestamp: timestamp)
                    entry.label = trimmedLabel
                    entry.emoji = (normalizedEmoji?.isEmpty == false) ? normalizedEmoji : nil
                    entry.note = (normalizedNote?.isEmpty == false) ? normalizedNote : nil
                    entry.mealGroupId = meal.id
                    entry.log = log
                    log.entries.append(entry)
                }

                let addedFiber = max(0, meal.fiberGrams ?? 0)
                let addedWater = max(0, meal.waterMilliliters ?? 0)
                if addedFiber > 0 {
                    log.fiberGrams = max(0, log.fiberGrams + addedFiber)
                }
                if addedWater > 0 {
                    log.waterMilliliters = max(0, log.waterMilliliters + addedWater)
                }
                if addedFiber > 0 || addedWater > 0 {
                    extrasLedger[meal.id.uuidString] = AppliedExtras(
                        dateString: meal.dateString,
                        fiberGrams: addedFiber,
                        waterMilliliters: addedWater
                    )
                }

                log.recalculateTotals()
                touchedDates.insert(meal.dateString)

                try store.saveGramMeal(meal.withStatus(.ingested))
                ingestedIDs.append(meal.id)

            case .cancelled:
                revertPreviouslyAppliedMeal(id: meal.id)
                if meal.delegation != nil {
                    try store.saveGramMeal(meal.removalReceipt)
                } else {
                    try store.deleteGramMeal(id: meal.id)
                }
                cancelledIDs.append(meal.id)

            case .ingested, .removed:
                break
            }
        }

        saveAppliedExtras(extrasLedger)

        let touchedLogs = touchedDates.sorted().compactMap { logsByDate[$0] }
        return GramInboxReconcileResult(
            touchedLogs: touchedLogs,
            ingestedIDs: ingestedIDs,
            cancelledIDs: cancelledIDs
        )
    }

    /// Drains App Group `PendingExternalMeal` records queued by `LogGramMealIntent` into SwiftData.
    static func reconcilePendingExternalMeals(
        in context: ModelContext,
        defaults: UserDefaults = GramConfig.sharedDefaults
    ) throws -> [DailyLog] {
        let pending = GramSharedStore.drainPendingExternalMeals(from: defaults)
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

            // Idempotency guard in case the same meal UUID is ever replayed.
            let duplicates = log.entries.filter { $0.mealGroupId == meal.id }
            if !duplicates.isEmpty {
                log.entries.removeAll { $0.mealGroupId == meal.id }
                for entry in duplicates {
                    context.delete(entry)
                }
            }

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

        return touchedDates.sorted().compactMap { logsByDate[$0] }
    }

    private func loadAppliedExtras() -> [String: AppliedExtras] {
        guard let data = defaults.data(forKey: Self.appliedExtrasKey),
              let decoded = try? JSONDecoder().decode([String: AppliedExtras].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private func saveAppliedExtras(_ ledger: [String: AppliedExtras]) {
        var bounded = ledger
        if bounded.count > 500 {
            let overflow = bounded.count - 500
            for key in bounded.keys.sorted().prefix(overflow) {
                bounded.removeValue(forKey: key)
            }
        }
        if let data = try? JSONEncoder().encode(bounded) {
            defaults.set(data, forKey: Self.appliedExtrasKey)
        }
    }
}
