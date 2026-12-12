// BallastCommandRouter — Single typed Command & Context Contract shared across Ballast UI,
// telegraph-mcp, AppIntents, and optional Apple FoundationModels tools.
// INVARIANT: Every read, score computation, journal update, config mutation, and inbox write
// passes through one Sendable Swift interface backed by HealthContainerStore (zero duplicated logic).
// WHY: Enables agentic-led control across every rail with zero custom LLM agent harness overhead.

import Foundation
import BulkheadCore

public enum BallastCommandError: Error, LocalizedError, Equatable, Sendable {
    case invalidDay(String)
    case emptyTags
    case journalDisabled

    public var errorDescription: String? {
        switch self {
        case .invalidDay(let raw):
            "Invalid calendar day '\(raw)' (expected YYYY-MM-DD)"
        case .journalDisabled:
            "Enable Journal in Ballast Settings."
        case .emptyTags:
            "At least one non-empty journal tag is required"
        }
    }
}

public struct BallastSyncStatusEnvelope: Codable, Equatable, Sendable {
    public let containerPath: String
    public let workoutsOnDisk: Int
    public let dailyDaysOnDisk: Int
    public let plannedWorkoutsOnDisk: Int
    public let pendingGramMealsOnDisk: Int
    public let pendingDietaryEntriesOnDisk: Int
    public let journalDaysOnDisk: Int
    public let config: BallastConfig
    public let status: SyncStatusRecord?

    public init(
        containerPath: String,
        workoutsOnDisk: Int,
        dailyDaysOnDisk: Int,
        plannedWorkoutsOnDisk: Int,
        pendingGramMealsOnDisk: Int,
        pendingDietaryEntriesOnDisk: Int,
        journalDaysOnDisk: Int,
        config: BallastConfig,
        status: SyncStatusRecord?
    ) {
        self.containerPath = containerPath
        self.workoutsOnDisk = workoutsOnDisk
        self.dailyDaysOnDisk = dailyDaysOnDisk
        self.plannedWorkoutsOnDisk = plannedWorkoutsOnDisk
        self.pendingGramMealsOnDisk = pendingGramMealsOnDisk
        self.pendingDietaryEntriesOnDisk = pendingDietaryEntriesOnDisk
        self.journalDaysOnDisk = journalDaysOnDisk
        self.config = config
        self.status = status
    }
}

public struct LogGramMealResult: Codable, Equatable, Sendable {
    public let enqueued: Bool
    public let inboxPath: String
    public let estimatedCalories: Double
    public let meal: PlannedGramMeal

    public init(enqueued: Bool, inboxPath: String, estimatedCalories: Double, meal: PlannedGramMeal) {
        self.enqueued = enqueued
        self.inboxPath = inboxPath
        self.estimatedCalories = estimatedCalories
        self.meal = meal
    }
}

public struct LogDietaryEntryResult: Codable, Equatable, Sendable {
    public let enqueued: Bool
    public let inboxPath: String
    public let rawMacroWriteScopeEnabled: Bool
    public let entry: PlannedDietaryEntry

    public init(
        enqueued: Bool,
        inboxPath: String,
        rawMacroWriteScopeEnabled: Bool,
        entry: PlannedDietaryEntry
    ) {
        self.enqueued = enqueued
        self.inboxPath = inboxPath
        self.rawMacroWriteScopeEnabled = rawMacroWriteScopeEnabled
        self.entry = entry
    }
}

public struct CancelItemResult: Codable, Equatable, Sendable {
    public let id: UUID
    public let action: String
    public let status: String?

    public init(id: UUID, action: String, status: String?) {
        self.id = id
        self.action = action
        self.status = status
    }
}

public struct BallastCommandRouter: Sendable {
    public let store: any HealthContainerStore
    let cloudKitNudge: (any CloudKitPushCoordinating)?
    private let timeZone: TimeZone

    public init(
        store: any HealthContainerStore,
        cloudKitNudge: (any CloudKitPushCoordinating)? = nil,
        timeZone: TimeZone = .current
    ) {
        self.store = store
        self.cloudKitNudge = cloudKitNudge
        self.timeZone = timeZone
    }

    // MARK: - Config & Scopes

    public func getConfig() throws -> BallastConfig {
        try store.loadConfig() ?? BallastConfig()
    }

    public func updateConfig(_ patch: BallastConfigPatch, now: Date = Date()) throws -> BallastConfig {
        let current = try getConfig()
        let updated = current.applying(patch, now: now)
        try store.saveConfig(updated)
        return updated
    }

    // MARK: - Physiology Cockpit, Explanations & Trends

    public func cockpitSnapshot(day: String? = nil, referenceDate: Date = Date()) throws -> BallastCockpitSnapshot {
        let config = try getConfig()
        let (targetDay, dailies) = try history(through: day, referenceDate: referenceDate)

        let workouts = try store.loadWorkouts(since: nil, activityType: nil, limit: nil)
        let journal = config.scopes.journal ? try mergedJournalEntries(days: nil, exactDay: targetDay) : []
        let status = try? store.loadSyncStatus()
        let limitedWarning: String? = {
            guard let truncated = status?.limitedAccessTruncatedDays, truncated < 30 else { return nil }
            return "Apple Health limited access exposes only \(truncated)d of history — grant full history in Health Settings for 60d baselines."
        }()
        let engine = makeEngine(config: config, syncStatus: status)
        var result = engine.evaluateCockpit(
            targetDay: targetDay,
            dailySummaries: dailies,
            workouts: workouts,
            journalEntries: journal,
            includeHealthspan: config.scopes.healthspan,
            limitedAccessWarning: limitedWarning,
            generatedAt: referenceDate
        )
        result.bodyTrends = try? store.loadBodyTrends()?.selecting(
            enabled: config.bodyOutlierDiscovery, through: targetDay, latestOnly: true
        )
        return result
    }

    // Limit after selecting the target. A newer day must never evict an old calibration night.
    private func history(through day: String?, referenceDate: Date) throws -> (String, [DailyHealthSummary]) {
        if let day, !day.isEmpty {
            guard GramMealValidator.isValidDayString(day) else { throw BallastCommandError.invalidDay(day) }
            let history = try store.loadDailySummaries(days: nil, exactDay: nil)
            return (day, Array(history.lazy.filter { $0.day <= day }.prefix(90)))
        }
        let latest = try store.loadDailySummaries(days: 90, exactDay: nil)
        return (latest.first?.day ?? BulkheadHealthCodec.dayString(from: referenceDate, timeZone: timeZone), latest)
    }

    public func explainRecovery(day: String? = nil, referenceDate: Date = Date()) throws -> RecoveryExplanation {
        let config = try getConfig()
        let (targetDay, dailies) = try history(through: day, referenceDate: referenceDate)
        let workouts = try store.loadWorkouts(since: nil, activityType: nil, limit: nil)
        let engine = makeEngine(config: config, syncStatus: try? store.loadSyncStatus())
        return engine.explainRecovery(targetDay: targetDay, dailySummaries: dailies, workouts: workouts)
    }

    public func trends(days: Int = 30) throws -> BallastTrendsReport {
        let config = try getConfig()
        let days = min(365, max(1, days))
        let fetchCount = max(120, days + 81)
        let dailies = try store.loadDailySummaries(days: fetchCount, exactDay: nil)
        let workouts = try store.loadWorkouts(since: nil, activityType: nil, limit: nil)
        let engine = makeEngine(config: config, syncStatus: try? store.loadSyncStatus())
        var report = engine.evaluateTrends(days: days, dailySummaries: dailies, workouts: workouts,
                                           includeHealthspan: config.scopes.healthspan)
        report.bodyTrends = try? store.loadBodyTrends()?.selecting(
            enabled: config.bodyOutlierDiscovery, days: days, through: dailies.first?.day
        )
        return report
    }

    public func medications(
        includeArchived: Bool = false,
        doseDays: Int = 30,
        now: Date = Date()
    ) throws -> MedicationsSnapshot {
        guard let snapshot = try store.loadMedicationsSnapshot() else {
            return MedicationsSnapshot(updatedAt: now, medications: [], recentDoses: [])
        }
        let filteredMeds = includeArchived
            ? snapshot.medications
            : snapshot.medications.filter { !$0.isArchived }
        let cutoff = Calendar.current.date(byAdding: .day, value: -max(1, doseDays), to: now)
            ?? now.addingTimeInterval(-Double(max(1, doseDays)) * 86400)
        let filteredDoses = snapshot.recentDoses.filter { $0.loggedAt >= cutoff }
        return MedicationsSnapshot(
            schemaVersion: snapshot.schemaVersion,
            updatedAt: snapshot.updatedAt,
            medications: filteredMeds,
            recentDoses: filteredDoses
        )
    }

    // MARK: - Raw HealthKit Deltas & Sync Status

    public func workouts(
        days: Int? = nil,
        activityType: String? = nil,
        limit: Int? = 25,
        includeSegments: Bool = true,
        now: Date = Date()
    ) throws -> [WorkoutDeltaRecord] {
        let since: Date?
        if let days, days > 0 {
            since = Calendar.current.date(byAdding: .day, value: -days, to: now)
        } else {
            since = nil
        }

        var items = try store.loadWorkouts(since: since, activityType: activityType, limit: limit)
        if !includeSegments {
            items = items.map { w in
                WorkoutDeltaRecord(
                    schemaVersion: w.schemaVersion,
                    externalUUID: w.externalUUID,
                    activityType: w.activityType,
                    brandName: w.brandName,
                    isIndoor: w.isIndoor,
                    isCoached: w.isCoached,
                    syncIdentifier: w.syncIdentifier,
                    syncVersion: w.syncVersion,
                    start: w.start,
                    end: w.end,
                    durationSeconds: w.durationSeconds,
                    distanceMeters: w.distanceMeters,
                    activeEnergyKcal: w.activeEnergyKcal,
                    averageHeartRateBPM: w.averageHeartRateBPM,
                    effortScore: w.effortScore,
                    effortSource: w.effortSource,
                    heartRateZones: w.heartRateZones,
                    runningPowerAvgWatts: w.runningPowerAvgWatts,
                    runningSpeedAvgMetersPerSecond: w.runningSpeedAvgMetersPerSecond,
                    runningStrideLengthMeters: w.runningStrideLengthMeters,
                    runningGroundContactTimeMs: w.runningGroundContactTimeMs,
                    runningVerticalOscillationCm: w.runningVerticalOscillationCm,
                    sourceName: w.sourceName,
                    segments: [],
                    events: w.events,
                    trainingPlanID: w.trainingPlanID
                )
            }
        }
        return items
    }

    public func dailySummaries(days: Int? = 7, exactDay: String? = nil) throws -> [DailyHealthSummary] {
        if let exactDay, !exactDay.isEmpty {
            guard GramMealValidator.isValidDayString(exactDay) else {
                throw BallastCommandError.invalidDay(exactDay)
            }
            return try store.loadDailySummaries(days: nil, exactDay: exactDay)
        }
        return try store.loadDailySummaries(days: days, exactDay: nil)
    }

    public func syncStatus() throws -> BallastSyncStatusEnvelope {
        let status = try store.loadSyncStatus()
        let config = try getConfig()
        return BallastSyncStatusEnvelope(
            containerPath: store.rootURL.path,
            workoutsOnDisk: try store.loadWorkouts(since: nil, activityType: nil, limit: nil).count,
            dailyDaysOnDisk: try store.loadDailySummaries(days: nil, exactDay: nil).count,
            plannedWorkoutsOnDisk: try trainingCalendar().entries.filter { $0.status == .planned }.count,
            pendingGramMealsOnDisk: try store.loadGramMeals(status: .pending).count,
            pendingDietaryEntriesOnDisk: try store.loadDietaryEntries(status: .pending).count,
            journalDaysOnDisk: config.scopes.journal ? try store.loadJournalEntries(days: nil, exactDay: nil).count : 0,
            config: config,
            status: status
        )
    }

    // MARK: - Journal & Paired Impact Matrix

    public func logJournalEntry(
        day: String? = nil,
        tags: [JournalTagEntry],
        note: String? = nil,
        mergeExisting: Bool = true,
        now: Date = Date()
    ) throws -> JournalEntry {
        guard try getConfig().scopes.journal else { throw BallastCommandError.journalDisabled }
        let resolvedDay: String
        if let day, !day.isEmpty {
            guard GramMealValidator.isValidDayString(day) else {
                throw BallastCommandError.invalidDay(day)
            }
            resolvedDay = day
        } else {
            resolvedDay = BulkheadHealthCodec.dayString(from: now, timeZone: timeZone)
        }

        let cleanTags = tags.filter { !$0.tag.isEmpty }
        guard !cleanTags.isEmpty else {
            throw BallastCommandError.emptyTags
        }

        var mergedTags: [String: JournalTagEntry] = [:]
        var mergedNote = note
        if mergeExisting, let existing = try store.loadJournalEntries(days: nil, exactDay: resolvedDay).first {
            for t in existing.tags {
                mergedTags[t.tag] = t
            }
            if mergedNote == nil {
                mergedNote = existing.note
            }
        }
        for t in cleanTags {
            mergedTags[t.tag] = t
        }

        let entry = JournalEntry(
            day: resolvedDay,
            tags: mergedTags.values.sorted { $0.tag < $1.tag },
            note: mergedNote,
            updatedAt: now
        )
        try store.saveJournalEntry(entry)
        return entry
    }

    public func toggleJournalTag(_ tag: String, now: Date = Date()) throws {
        guard try getConfig().scopes.journal else { throw BallastCommandError.journalDisabled }
        let canonical = JournalTagEntry.canonicalTag(tag)
        guard !canonical.isEmpty else { throw BallastCommandError.emptyTags }
        let day = BulkheadHealthCodec.dayString(from: now, timeZone: timeZone)
        let existing = try store.loadJournalEntries(days: nil, exactDay: day).first
        var currentTags = existing?.tags ?? []
        if currentTags.contains(where: { $0.tag == canonical }) {
            currentTags.removeAll { $0.tag == canonical }
        } else {
            currentTags.append(JournalTagEntry(tag: canonical, source: "manual"))
        }
        try store.saveJournalEntry(JournalEntry(
            day: day,
            tags: currentTags.sorted { $0.tag < $1.tag },
            note: existing?.note, updatedAt: now
        ))
    }

    public func journalEntries(days: Int? = 30, exactDay: String? = nil) throws -> [JournalEntry] {
        guard try getConfig().scopes.journal else { return [] }
        if let exactDay, !exactDay.isEmpty {
            guard GramMealValidator.isValidDayString(exactDay) else {
                throw BallastCommandError.invalidDay(exactDay)
            }
            return try mergedJournalEntries(days: nil, exactDay: exactDay)
        }
        return try mergedJournalEntries(days: days)
    }

    public func journalImpacts(days: Int = 90, minSamplesPerGroup: Int = 3) throws -> [JournalTagImpact] {
        let config = try getConfig()
        guard config.scopes.journal else { return [] }
        let days = min(365, max(1, days))
        let entries = try mergedJournalEntries(days: days + 1)
        guard !entries.isEmpty else { return [] }
        let dailies = try store.loadDailySummaries(days: days + 81, exactDay: nil)
        let workouts = try store.loadWorkouts(since: nil, activityType: nil, limit: nil)
        let engine = makeEngine(config: config)
        return JournalImpactCalculator.computeImpacts(
            entries: entries,
            dailySummaries: dailies,
            workouts: workouts,
            engine: engine,
            minSamplesPerGroup: minSamplesPerGroup,
            days: days
        )
    }

    public func weightTagImpacts(days: Int = 90, minSamplesPerGroup: Int = 3) throws -> [WeightTagImpact] {
        let config = try getConfig()
        guard config.scopes.journal, config.bodyOutlierDiscovery,
              let snapshot = try store.loadBodyTrends()?.selecting(enabled: true),
              let weight = snapshot.weight, let end = weight.latest?.day,
              let date = BulkheadHealthCodec.date(fromDayString: end, timeZone: .gmt) else { return [] }
        let window = min(365, max(1, days))
        let start = BulkheadHealthCodec.dayString(from: date.addingTimeInterval(-Double(window - 1) * 86400), timeZone: .gmt)
        let entries = try mergedJournalEntries(days: nil, includeMealDays: true, timeZone: snapshot.calendar.timeZone)
        return JournalImpactCalculator.weightImpacts(
            entries: entries, points: weight.points.filter { $0.day >= start }, minSamplesPerGroup: minSamplesPerGroup
        )
    }

    // MARK: - Gram Meal Inbox (Gram-Exclusive)

    public func logGramMeal(_ meal: PlannedGramMeal) throws -> LogGramMealResult {
        try GramMealValidator.validate(meal)
        try store.saveGramMeal(meal)
        let inboxFile = store.rootURL
            .appendingPathComponent(BulkheadContainerLayout.gramMealsInboxDirectory, isDirectory: true)
            .appendingPathComponent("\(meal.id.uuidString.lowercased()).json")
        return LogGramMealResult(
            enqueued: true,
            inboxPath: inboxFile.path,
            estimatedCalories: meal.estimatedCalories,
            meal: meal
        )
    }

    public func listGramMeals(status: PlannedGramMealStatus? = nil, date: String? = nil) throws -> [PlannedGramMeal] {
        var meals = try store.loadGramMeals(status: status)
        if let date, !date.isEmpty {
            guard GramMealValidator.isValidDayString(date) else {
                throw BallastCommandError.invalidDay(date)
            }
            meals = meals.filter { $0.dateString == date }
        }
        return meals
    }

    public func cancelGramMeal(id: UUID, hardDelete: Bool = false) throws -> CancelItemResult {
        guard let existing = try store.loadGramMeal(id: id) else {
            throw ContainerStoreError.mealNotFound(id)
        }
        if hardDelete {
            try store.deleteGramMeal(id: id)
            return CancelItemResult(id: id, action: "deleted", status: nil)
        }
        let cancelled = existing.withStatus(.cancelled)
        try store.saveGramMeal(cancelled)
        return CancelItemResult(id: id, action: "marked_cancelled_for_gram_removal", status: PlannedGramMealStatus.cancelled.rawValue)
    }

    // MARK: - Option B: Ballast Raw-Macro Dietary Entries Inbox

    public func logDietaryEntry(_ entry: PlannedDietaryEntry) throws -> LogDietaryEntryResult {
        try DietaryEntryValidator.validate(entry)
        try store.saveDietaryEntry(entry)
        let config = try getConfig()
        let inboxFile = store.rootURL
            .appendingPathComponent(BulkheadContainerLayout.dietaryEntriesInboxDirectory, isDirectory: true)
            .appendingPathComponent("\(entry.id.uuidString.lowercased()).json")
        return LogDietaryEntryResult(
            enqueued: true,
            inboxPath: inboxFile.path,
            rawMacroWriteScopeEnabled: config.scopes.rawMacroMCPWrite,
            entry: entry
        )
    }

    public func listDietaryEntries(status: PlannedDietaryEntryStatus? = nil, date: String? = nil) throws -> [PlannedDietaryEntry] {
        var entries = try store.loadDietaryEntries(status: status)
        if let date, !date.isEmpty {
            guard GramMealValidator.isValidDayString(date) else {
                throw BallastCommandError.invalidDay(date)
            }
            entries = entries.filter { $0.dateString == date }
        }
        return entries
    }

    public func cancelDietaryEntry(id: UUID, hardDelete: Bool = false) throws -> CancelItemResult {
        guard let existing = try store.loadDietaryEntry(id: id) else {
            throw ContainerStoreError.dietaryEntryNotFound(id)
        }
        if hardDelete {
            try store.deleteDietaryEntry(id: id)
            return CancelItemResult(id: id, action: "deleted", status: nil)
        }
        let cancelled = existing.withStatus(.cancelled)
        try store.saveDietaryEntry(cancelled)
        return CancelItemResult(id: id, action: "marked_cancelled_for_ballast_removal", status: PlannedDietaryEntryStatus.cancelled.rawValue)
    }

    // MARK: - Private Helpers

    private func makeEngine(config: BallastConfig, syncStatus: SyncStatusRecord? = nil) -> BallastPhysiologyEngine {
        BallastPhysiologyEngine(
            sleepGoalHours: config.sleepGoalHours,
            maxHeartRateBPM: config.maxHeartRateBPM ?? syncStatus?.watchConfiguredMaxHeartRateBPM ?? 190.0,
            timeZone: timeZone,
            vitalsOutlierDiscovery: config.vitalsOutlierDiscovery
        )
    }

    /// Merges manual journal entries with optional read-only `GramSiblingDailyContext` auto-tags
    /// (`alcohol`, `late_meal`) so sibling nutrition context enriches Journal impacts without dual writers.
    private func mergedJournalEntries(
        days: Int?, exactDay: String? = nil, includeMealDays: Bool = false, timeZone: TimeZone? = nil
    ) throws -> [JournalEntry] {
        let manual = try store.loadJournalEntries(days: days, exactDay: exactDay).filter {
            !$0.tags.isEmpty || !($0.note ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let gramContexts = (try? store.loadGramSiblingContexts(days: days, exactDay: exactDay)) ?? []
        if gramContexts.isEmpty {
            return manual
        }

        var byDay: [String: JournalEntry] = Dictionary(uniqueKeysWithValues: manual.map { ($0.day, $0) })
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone ?? self.timeZone

        for ctx in gramContexts {
            var autoTags: [JournalTagEntry] = []
            if ctx.alcoholPoints > 0 {
                autoTags.append(JournalTagEntry(tag: "alcohol", value: ctx.alcoholPoints, unit: "pts", source: "gram"))
            }
            if ctx.cheatPoints > 0 {
                autoTags.append(JournalTagEntry(tag: "indulgent_meal", value: ctx.cheatPoints, unit: "pts", source: "gram"))
            }
            if let lastMeal = ctx.lastMealTimestamp {
                let hour = calendar.component(.hour, from: lastMeal)
                if hour >= 21 || hour < 3 {
                    autoTags.append(JournalTagEntry(tag: "late_meal", value: Double(hour), unit: "hour", source: "gram"))
                }
            }
            guard !autoTags.isEmpty || (includeMealDays && ctx.mealCount > 0) else { continue }

            if let existing = byDay[ctx.day] {
                var map = Dictionary(uniqueKeysWithValues: existing.tags.map { ($0.tag, $0) })
                for auto in autoTags where map[auto.tag] == nil {
                    map[auto.tag] = auto
                }
                byDay[ctx.day] = JournalEntry(
                    day: existing.day,
                    tags: map.values.sorted { $0.tag < $1.tag },
                    note: existing.note,
                    updatedAt: max(existing.updatedAt, ctx.updatedAt)
                )
            } else {
                byDay[ctx.day] = JournalEntry(
                    day: ctx.day,
                    tags: autoTags.sorted { $0.tag < $1.tag },
                    note: nil,
                    updatedAt: ctx.updatedAt
                )
            }
        }

        var merged = byDay.values.sorted { $0.day > $1.day }
        if let days, days > 0, merged.count > days {
            merged = Array(merged.prefix(days))
        }
        return merged
    }
}
