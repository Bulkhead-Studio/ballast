// BallastCommandRouter — Single typed Command & Context Contract shared across Ballast UI,
// ballast-mcp, AppIntents, and optional Apple FoundationModels tools.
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
    public let journalDaysOnDisk: Int
    public let config: BallastConfig
    public let status: SyncStatusRecord?

    public init(
        containerPath: String,
        workoutsOnDisk: Int,
        dailyDaysOnDisk: Int,
        plannedWorkoutsOnDisk: Int,
        pendingGramMealsOnDisk: Int,
        journalDaysOnDisk: Int,
        config: BallastConfig,
        status: SyncStatusRecord?
    ) {
        self.containerPath = containerPath
        self.workoutsOnDisk = workoutsOnDisk
        self.dailyDaysOnDisk = dailyDaysOnDisk
        self.plannedWorkoutsOnDisk = plannedWorkoutsOnDisk
        self.pendingGramMealsOnDisk = pendingGramMealsOnDisk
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
        let stamped = Self.wholeSeconds(now)
        guard store is CoordinatedContainerFileStore else {
            let updated = try getConfig().applying(patch, now: stamped)
            try store.saveConfig(updated)
            return updated
        }
        let file = store.rootURL
            .appendingPathComponent(BulkheadContainerLayout.configDirectory, isDirectory: true)
            .appendingPathComponent(BulkheadContainerLayout.configFilename)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var coordinatorError: NSError?
        var writeError: Error?
        var result = BallastConfig()
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(writingItemAt: file, options: [], error: &coordinatorError) { coordinatedURL in
            do {
                let current: BallastConfig
                if FileManager.default.fileExists(atPath: coordinatedURL.path) {
                    let data = try Data(contentsOf: coordinatedURL)
                    current = try BulkheadHealthCodec.makeDecoder().decode(BallastConfig.self, from: data)
                } else {
                    let stub = CoordinatedContainerFileStore.placeholderURL(for: coordinatedURL)
                    if FileManager.default.fileExists(atPath: stub.path) {
                        do { try FileManager.default.startDownloadingUbiquitousItem(at: stub) }
                        catch { try? FileManager.default.startDownloadingUbiquitousItem(at: file) }
                        throw TrainingError.conflict("config", "Waiting for configuration to download from iCloud.")
                    }
                    current = BallastConfig()
                }
                let updated = current.applying(patch, now: stamped)
                let encoded = try BulkheadHealthCodec.makeEncoder().encode(updated)
                try encoded.write(to: coordinatedURL, options: [.atomic])
                result = updated
            } catch {
                writeError = error
            }
        }
        if let coordinatorError { throw ContainerStoreError.coordinationFailed(coordinatorError.localizedDescription) }
        if let writeError { throw writeError }
        return result
    }

    /// An agent can only change calibration. Never recreate, enable or overwrite a missing or stale permission.
    public func updatePreferences(_ patch: BallastConfigPatch, grant: AgentGrant) throws -> BallastConfig {
        guard let previous = try store.loadConfig(), previous.permitsAgent(grant.agentID),
              let current = agentGrant(agentID: grant.agentID), current.id == grant.id,
              current.allows(.settingsRead), current.allows(.settingsWrite),
              patch.journalScope == nil, patch.strengthScope == nil, patch.ballastMCPScope == nil,
              patch.macHealthBridgeScope == nil, patch.privateWebhooksScope == nil, patch.healthspanScope == nil,
              patch.requireAgentApprovalScope == nil, patch.openMCPAccessScope == nil,
              patch.features == nil, patch.aiMode == nil else {
            throw TrainingError.invalid("preferences", "Only the managing phone can change permissions.")
        }
        let file = store.rootURL.appendingPathComponent(BulkheadContainerLayout.configDirectory)
            .appendingPathComponent(BulkheadContainerLayout.configFilename)
        let next = previous.applying(patch)
        try trainingFiles.replaceJSON(next, at: file, replacing: previous)
        return next
    }

    // MARK: - Physiology Cockpit, Explanations & Trends

    public func cockpitSnapshot(day: String? = nil, referenceDate: Date = Date(), includeGram: Bool = true) throws -> BallastCockpitSnapshot {
        try todayData(day: day, referenceDate: referenceDate, includeGram: includeGram).cockpit
    }

    /// One coordinated history scan supplies both Today and the recent workouts in Train.
    // WHY: Bound workout reads to the loaded 90-day physiology window (topping up to 25 recent workouts
    // when day == nil) so multi-year iCloud archives never stall Today; cardio PRs reflect that loaded window.
    public func todayData(day: String? = nil, referenceDate: Date = Date(), includeGram: Bool = true) throws
        -> (cockpit: BallastCockpitSnapshot, recent: [WorkoutDeltaRecord], hrv: [Double?], resting: [Double?]) {
        let config = try getConfig()
        let (targetDay, dailies) = try history(through: day, referenceDate: referenceDate)

        let hasExplicitDay = day.map { !$0.isEmpty } ?? false
        let windowSince = Self.workoutWindowStart(for: dailies, fallbackDay: targetDay, fallbackLookbackDays: 90)
        let windowUntil = hasExplicitDay ? Self.workoutWindowEnd(throughDay: targetDay) : nil
        var workouts = try store.loadWorkouts(
            since: windowSince,
            until: windowUntil,
            activityType: nil,
            limit: nil,
            matching: nil
        )
        if !hasExplicitDay && workouts.count < 25 {
            workouts = try store.loadWorkouts(since: nil, activityType: nil, limit: 25)
        }
        let journal = config.scopes.journal ? try mergedJournalEntries(days: nil, exactDay: targetDay, includeGram: includeGram) : []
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
        let nights = dailies.prefix(14).reversed()
        let source = NightlyVital.hrvSource(dailies.first?.recovery)
        return (result, Array(workouts.prefix(25)),
                nights.map { source?.value($0.recovery) }, nights.map { $0.recovery?.restingHeartRateBPM })
    }

    // Limit after selecting the target. A newer day must never evict an old calibration night.
    private func history(through day: String?, referenceDate: Date) throws -> (String, [DailyHealthSummary]) {
        if let day, !day.isEmpty {
            guard GramMealValidator.isValidDayString(day) else { throw BallastCommandError.invalidDay(day) }
            return (day, try store.loadDailySummaries(days: 90, throughDay: day))
        }
        let latest = try store.loadDailySummaries(days: 90, exactDay: nil)
        return (latest.first?.day ?? BulkheadHealthCodec.dayString(from: referenceDate, timeZone: timeZone), latest)
    }

    public func explainRecovery(day: String? = nil, referenceDate: Date = Date()) throws -> RecoveryExplanation {
        let config = try getConfig()
        let (targetDay, dailies) = try history(through: day, referenceDate: referenceDate)
        let windowSince = Self.workoutWindowStart(for: dailies, fallbackDay: targetDay, fallbackLookbackDays: 90)
        let windowUntil = Self.workoutWindowEnd(throughDay: targetDay)
        let workouts = try store.loadWorkouts(
            since: windowSince,
            until: windowUntil,
            activityType: nil,
            limit: nil,
            matching: nil
        )
        let engine = makeEngine(config: config, syncStatus: try? store.loadSyncStatus())
        return engine.explainRecovery(targetDay: targetDay, dailySummaries: dailies, workouts: workouts)
    }

    // WHY: Bound workout reads to the loaded daily trend window (120..446d) so trends and ACWR stay exact
    // without decoding multi-year archives; cardio PRs reflect that loaded window.
    public func trends(days: Int = 30) throws -> BallastTrendsReport {
        let config = try getConfig()
        let days = min(365, max(1, days))
        let fetchCount = max(120, days + 81)
        let dailies = try store.loadDailySummaries(days: fetchCount, exactDay: nil)
        let fallbackDay = dailies.first?.day ?? BulkheadHealthCodec.dayString(from: Date(), timeZone: timeZone)
        let windowSince = Self.workoutWindowStart(for: dailies, fallbackDay: fallbackDay, fallbackLookbackDays: fetchCount)
        let workouts = try store.loadWorkouts(since: windowSince, activityType: nil, limit: nil)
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

    // MARK: - Medical Conditions & Active Episodes

    private static let maxConditionsCount = 64
    private static let maxEpisodesPerCondition = 256
    private static let maxConditionNotesLength = 2000

    private static func wholeSeconds(_ date: Date) -> Date {
        Date(timeIntervalSince1970: floor(date.timeIntervalSince1970))
    }

    public func healthConditions() throws -> HealthConditionsSnapshot {
        try store.loadHealthConditions() ?? .empty
    }

    @discardableResult
    public func saveHealthConditions(
        _ snapshot: HealthConditionsSnapshot,
        replacing previous: HealthConditionsSnapshot? = nil,
        now: Date = Date()
    ) throws -> HealthConditionsSnapshot {
        var next = snapshot
        next.updatedAt = Self.wholeSeconds(now)
        if let previous {
            try store.saveHealthConditions(next, replacing: previous)
        } else {
            try store.saveHealthConditions(next)
        }
        return next
    }

    @discardableResult
    public func upsertHealthCondition(
        id: UUID = UUID(),
        name: String,
        kind: HealthConditionKind = .chronic,
        notes: String? = nil,
        now: Date = Date()
    ) throws -> HealthConditionsSnapshot {
        let stamped = Self.wholeSeconds(now)
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 120 else {
            throw TrainingError.invalid("name", "Condition name must be 1–120 characters.")
        }
        let cleanNotes = notes?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cleanNotes, cleanNotes.count > Self.maxConditionNotesLength {
            throw TrainingError.invalid("notes", "Condition notes must be at most \(Self.maxConditionNotesLength) characters.")
        }
        let previous = try store.loadHealthConditions()
        var snapshot = previous ?? .empty
        let resolvedNotes = (cleanNotes?.isEmpty == false) ? cleanNotes : nil
        if let index = snapshot.conditions.firstIndex(where: { $0.id == id || $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            snapshot.conditions[index].name = trimmed
            snapshot.conditions[index].kind = kind
            if notes != nil { snapshot.conditions[index].notes = resolvedNotes }
            snapshot.conditions[index].updatedAt = stamped
        } else {
            guard snapshot.conditions.count < Self.maxConditionsCount else {
                throw TrainingError.invalid("conditions", "Track up to \(Self.maxConditionsCount) conditions.")
            }
            snapshot.conditions.append(HealthCondition(id: id, name: trimmed, kind: kind, notes: resolvedNotes, updatedAt: stamped))
        }
        snapshot.updatedAt = stamped
        try store.saveHealthConditions(snapshot, replacing: previous)
        return snapshot
    }

    @discardableResult
    public func deleteHealthCondition(id: UUID, now: Date = Date()) throws -> HealthConditionsSnapshot {
        let stamped = Self.wholeSeconds(now)
        let previous = try store.loadHealthConditions()
        var snapshot = previous ?? .empty
        snapshot.conditions.removeAll { $0.id == id }
        snapshot.updatedAt = stamped
        try store.saveHealthConditions(snapshot, replacing: previous)
        return snapshot
    }

    @discardableResult
    public func setConditionEpisode(
        conditionID: UUID? = nil,
        conditionName: String? = nil,
        kind: HealthConditionKind = .chronic,
        active: Bool,
        severity: EpisodeSeverity = .moderate,
        notes: String? = nil,
        now: Date = Date()
    ) throws -> HealthConditionsSnapshot {
        let stamped = Self.wholeSeconds(now)
        let cleanNotes = notes?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cleanNotes, cleanNotes.count > Self.maxConditionNotesLength {
            throw TrainingError.invalid("notes", "Episode notes must be at most \(Self.maxConditionNotesLength) characters.")
        }
        let previous = try store.loadHealthConditions()
        var snapshot = previous ?? .empty
        let idx: Int
        if let conditionID, let found = snapshot.conditions.firstIndex(where: { $0.id == conditionID }) {
            idx = found
        } else if let conditionName {
            let trimmed = conditionName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 120 else {
                throw TrainingError.invalid("condition", "Supply a condition name or ID.")
            }
            if let found = snapshot.conditions.firstIndex(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                idx = found
            } else {
                guard snapshot.conditions.count < Self.maxConditionsCount else {
                    throw TrainingError.invalid("conditions", "Track up to \(Self.maxConditionsCount) conditions.")
                }
                snapshot.conditions.append(HealthCondition(name: trimmed, kind: kind, updatedAt: stamped))
                idx = snapshot.conditions.count - 1
            }
        } else {
            throw TrainingError.invalid("condition", "Supply a condition ID or name.")
        }

        let resolvedNotes = (cleanNotes?.isEmpty == false) ? cleanNotes : nil

        if active {
            if let activeIdx = snapshot.conditions[idx].episodes.firstIndex(where: { $0.isActive }) {
                snapshot.conditions[idx].episodes[activeIdx].severity = severity
                if notes != nil { snapshot.conditions[idx].episodes[activeIdx].notes = resolvedNotes }
            } else {
                snapshot.conditions[idx].episodes.insert(
                    ConditionEpisode(startedAt: stamped, endedAt: nil, severity: severity, notes: resolvedNotes),
                    at: 0
                )
                if snapshot.conditions[idx].episodes.count > Self.maxEpisodesPerCondition {
                    snapshot.conditions[idx].episodes = Array(snapshot.conditions[idx].episodes.prefix(Self.maxEpisodesPerCondition))
                }
            }
        } else {
            for eIdx in snapshot.conditions[idx].episodes.indices where snapshot.conditions[idx].episodes[eIdx].isActive {
                snapshot.conditions[idx].episodes[eIdx].endedAt = stamped
                if let resolvedNotes { snapshot.conditions[idx].episodes[eIdx].notes = resolvedNotes }
            }
        }
        snapshot.conditions[idx].updatedAt = stamped
        snapshot.updatedAt = stamped
        try store.saveHealthConditions(snapshot, replacing: previous)
        return snapshot
    }

    // MARK: - Raw HealthKit Deltas & Sync Status

    public func workouts(
        days: Int? = nil,
        activityType: String? = nil,
        limit: Int? = 25,
        includeSegments: Bool = true,
        matching predicate: (@Sendable (WorkoutDeltaRecord) -> Bool)? = nil,
        now: Date = Date()
    ) throws -> [WorkoutDeltaRecord] {
        let since: Date?
        if let days, days > 0 {
            since = Calendar.current.date(byAdding: .day, value: -days, to: now)
        } else {
            since = nil
        }

        var items = try store.loadWorkouts(
            since: since,
            until: nil,
            activityType: activityType,
            limit: limit,
            matching: predicate
        )
        if !includeSegments {
            items = items.map(Self.strippingSegments)
        }
        return items
    }

    public func workout(id: UUID, includeSegments: Bool = true) throws -> WorkoutDeltaRecord? {
        guard let item = try store.loadWorkout(matchingID: id) else { return nil }
        return includeSegments ? item : Self.strippingSegments(item)
    }

    private static func strippingSegments(_ w: WorkoutDeltaRecord) -> WorkoutDeltaRecord {
        WorkoutDeltaRecord(
            schemaVersion: w.schemaVersion,
            externalUUID: w.externalUUID,
            healthKitUUID: w.healthKitUUID,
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
            cyclingPowerAvgWatts: w.cyclingPowerAvgWatts,
            cyclingSpeedAvgMetersPerSecond: w.cyclingSpeedAvgMetersPerSecond,
            cyclingCadenceRPM: w.cyclingCadenceRPM,
            swimmingStrokeCount: w.swimmingStrokeCount,
            elevationAscendedMeters: w.elevationAscendedMeters,
            sourceName: w.sourceName,
            segments: [],
            events: w.events,
            trainingPlanID: w.trainingPlanID
        )
    }

    // MARK: - Generic Workout Supplements, Unified View & Muscle Volume

    public func workoutSupplements() throws -> [UUID: WorkoutSupplement] {
        let items = try store.loadWorkoutSupplements()
        return Dictionary(uniqueKeysWithValues: items.map { ($0.workoutID, $0) })
    }

    public func workoutSupplement(for workoutID: UUID) throws -> WorkoutSupplement? {
        try store.loadWorkoutSupplement(workoutID: workoutID)
    }

    @discardableResult
    public func saveWorkoutSupplement(_ supplement: WorkoutSupplement, replacing previous: WorkoutSupplement? = nil) throws -> WorkoutSupplement? {
        let clean = try supplement.validated()
        if previous != nil {
            try store.saveWorkoutSupplement(clean, replacing: previous)
        } else {
            try store.saveWorkoutSupplement(clean)
        }
        return clean.isEmpty ? nil : clean
    }

    public func unifiedWorkout(for health: WorkoutDeltaRecord, calendar: TrainingCalendar? = nil) throws -> UnifiedWorkout {
        let resolvedCalendar = try calendar ?? trainingCalendar()
        let entry = resolvedCalendar.entries.first { $0.workoutID == health.externalUUID || $0.lift?.id == health.externalUUID }
            ?? health.trainingPlanID.flatMap { planID in resolvedCalendar.entries.first { $0.id == planID } }
        let supplement = try store.loadWorkoutSupplement(workoutID: health.externalUUID)
        return UnifiedWorkout(health: health, entry: entry, supplement: supplement, library: resolvedCalendar.strengthLibrary)
    }

    public func hevyState() throws -> HevySyncState? {
        try store.loadHevyState()
    }

    public func hevyWorkouts(since: Date? = nil, limit: Int? = nil) throws -> [HevyWorkoutRecord] {
        try store.loadHevyWorkouts(since: since, limit: limit)
    }

    public func hevyWorkout(id: String) throws -> HevyWorkoutRecord? {
        try store.loadHevyWorkout(id: id)
    }

    public func hevyWorkout(linkedHealthWorkoutID: UUID) throws -> HevyWorkoutRecord? {
        try store.loadHevyWorkout(linkedHealthWorkoutID: linkedHealthWorkoutID)
    }

    public func weeklyMuscleVolume(
        fromDay: String,
        throughDay: String,
        programID: UUID? = nil
    ) throws -> WeeklyMuscleVolumeReport {
        let calendar = try trainingCalendar()
        let hevyWorkouts = (try? store.loadHevyWorkouts(since: nil, limit: nil)) ?? []
        let hevyTemplates = (try? store.loadHevyState())?.templatesByID ?? [:]
        return MuscleVolumeEngine.weeklyVolume(
            calendar: calendar,
            hevyWorkouts: hevyWorkouts,
            hevyTemplates: hevyTemplates,
            fromDay: fromDay,
            throughDay: throughDay,
            programID: programID
        )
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
            workoutsOnDisk: try store.countWorkouts(),
            dailyDaysOnDisk: try store.countDailySummaries(),
            plannedWorkoutsOnDisk: try trainingCalendar().entries.filter { $0.status == .planned }.count,
            pendingGramMealsOnDisk: try store.loadGramMeals(status: .pending).count,
            journalDaysOnDisk: config.scopes.journal ? try store.countJournalEntries() : 0,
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
        appendOnly: Bool = false,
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
        let prior = try store.loadJournalEntries(days: nil, exactDay: resolvedDay).first
        var mergedNote = appendOnly ? nil : note
        if mergeExisting || appendOnly, let existing = prior {
            for t in existing.tags {
                mergedTags[t.tag] = t
            }
            if mergedNote == nil {
                mergedNote = existing.note
            }
        }
        for t in cleanTags where !appendOnly || mergedTags[t.tag] == nil {
            mergedTags[t.tag] = t
        }

        let entry = JournalEntry(
            day: resolvedDay,
            tags: mergedTags.values.sorted { $0.tag < $1.tag },
            note: mergedNote,
            updatedAt: now
        )
        if let prior, prior.tags == entry.tags, prior.note == entry.note { return prior }
        try saveJournal(entry, replacing: prior)
        return entry
    }

    private func saveJournal(_ entry: JournalEntry, replacing previous: JournalEntry?) throws {
        let file = store.rootURL.appendingPathComponent(BulkheadContainerLayout.journalDirectory)
            .appendingPathComponent("\(entry.day).json")
        try trainingFiles.replaceJSON(entry, at: file, replacing: previous)
    }

    /// Explicit removal is safe to retry. Toggling twice would restore the original tag.
    public func removeJournalTags(day: String, tags: [String], clearNote: Bool, now: Date = Date()) throws -> JournalEntry? {
        guard try getConfig().scopes.journal else { throw BallastCommandError.journalDisabled }
        guard GramMealValidator.isValidDayString(day) else { throw BallastCommandError.invalidDay(day) }
        let removing = Set(tags.map(JournalTagEntry.canonicalTag)).subtracting([""])
        guard clearNote || !removing.isEmpty else { throw BallastCommandError.emptyTags }
        guard let original = try store.loadJournalEntries(days: nil, exactDay: day).first else { return nil }
        let remaining = original.tags.filter { !removing.contains($0.tag) }
        let note = clearNote ? nil : original.note
        guard remaining != original.tags || note != original.note else { return original }
        let updated = JournalEntry(day: day, tags: remaining, note: note, updatedAt: now)
        try saveJournal(updated, replacing: original)
        return updated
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

    public func journalEntries(days: Int? = 30, exactDay: String? = nil, includeGram: Bool = true) throws -> [JournalEntry] {
        guard try getConfig().scopes.journal else { return [] }
        if let exactDay, !exactDay.isEmpty {
            guard GramMealValidator.isValidDayString(exactDay) else {
                throw BallastCommandError.invalidDay(exactDay)
            }
            return try mergedJournalEntries(days: nil, exactDay: exactDay, includeGram: includeGram)
        }
        return try mergedJournalEntries(days: days, includeGram: includeGram)
    }

    public func journalImpacts(days: Int = 90, minSamplesPerGroup: Int = 3, includeGram: Bool = true) throws -> [JournalTagImpact] {
        let config = try getConfig()
        guard config.scopes.journal else { return [] }
        let days = min(365, max(1, days))
        let entries = try mergedJournalEntries(days: days + 1, includeGram: includeGram)
        guard !entries.isEmpty else { return [] }
        let dailies = try store.loadDailySummaries(days: days + 81, exactDay: nil)
        guard !dailies.isEmpty else { return [] }
        let fallbackDay = dailies.first?.day ?? BulkheadHealthCodec.dayString(from: Date(), timeZone: timeZone)
        let windowSince = Self.workoutWindowStart(for: dailies, fallbackDay: fallbackDay, fallbackLookbackDays: days + 81)
        let workouts = try store.loadWorkouts(since: windowSince, activityType: nil, limit: nil)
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

    public func weightTagImpacts(days: Int = 90, minSamplesPerGroup: Int = 3, includeGram: Bool = true) throws -> [WeightTagImpact] {
        let config = try getConfig()
        guard config.scopes.journal, config.bodyOutlierDiscovery,
              let snapshot = try store.loadBodyTrends()?.selecting(enabled: true),
              let weight = snapshot.weight, let end = weight.latest?.day,
              let date = BulkheadHealthCodec.date(fromDayString: end, timeZone: .gmt) else { return [] }
        let window = min(365, max(1, days))
        let start = BulkheadHealthCodec.dayString(from: date.addingTimeInterval(-Double(window - 1) * 86400), timeZone: .gmt)
        let entries = try mergedJournalEntries(days: nil, includeMealDays: true, timeZone: snapshot.calendar.timeZone, includeGram: includeGram)
        return JournalImpactCalculator.weightImpacts(
            entries: entries, points: weight.points.filter { $0.day >= start }, minSamplesPerGroup: minSamplesPerGroup
        )
    }

    // MARK: - Points meal inbox

    public func logGramMeal(_ meal: PlannedGramMeal, replacing prior: PlannedGramMeal? = nil) throws -> LogGramMealResult {
        try GramMealValidator.validate(meal)
        let inboxFile = store.rootURL
            .appendingPathComponent(BulkheadContainerLayout.gramMealsInboxDirectory, isDirectory: true)
            .appendingPathComponent("\(meal.id.uuidString.lowercased()).json")
        if let caller = meal.delegation {
            guard caller.isCurrent(in: store, for: .nutritionWrite), prior == nil || prior?.delegation == caller else {
                throw TrainingError.conflict("id", "Item unavailable.")
            }
            try trainingFiles.replaceJSON(meal, at: inboxFile, replacing: prior)
        } else {
            try store.saveGramMeal(meal)
        }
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

    public func cancelGramMeal(id: UUID, hardDelete: Bool = false, delegation: AgentDelegation? = nil) throws -> CancelItemResult {
        guard let existing = try store.loadGramMeal(id: id) else {
            throw ContainerStoreError.mealNotFound(id)
        }
        if let delegation {
            guard !hardDelete, delegation == existing.delegation, delegation.isCurrent(in: store, for: .nutritionWrite) else {
                throw TrainingError.conflict("id", "Item unavailable.")
            }
        }
        if hardDelete {
            try store.deleteGramMeal(id: id)
            return CancelItemResult(id: id, action: "deleted", status: nil)
        }
        if existing.status == .removed || existing.status == .cancelled {
            return CancelItemResult(id: id, action: "cancelled", status: existing.status.rawValue)
        }
        let cancelled = existing.withStatus(.cancelled)
        if delegation != nil {
            let path = store.rootURL.appendingPathComponent(BulkheadContainerLayout.gramMealsInboxDirectory)
                .appendingPathComponent("\(id.uuidString.lowercased()).json")
            try trainingFiles.replaceJSON(cancelled, at: path, replacing: existing)
        } else {
            try store.saveGramMeal(cancelled)
        }
        return CancelItemResult(id: id, action: "marked_cancelled_for_gram_removal", status: PlannedGramMealStatus.cancelled.rawValue)
    }

    // MARK: - Private Helpers

    // 48h UTC margin before the earlier of the loaded daily span or fallbackLookbackDays covers
    // every timezone (UTC-12..UTC+14), DST, and sparse daily histories without scanning multi-year archives.
    private static func workoutWindowStart(
        for dailies: [DailyHealthSummary],
        fallbackDay: String,
        fallbackLookbackDays: Int
    ) -> Date? {
        let earliestDailyBound = dailies.map(\.day).min()
            .flatMap { BulkheadHealthCodec.date(fromDayString: $0, timeZone: .gmt) }
            .map { $0.addingTimeInterval(-48 * 3600) }
        let fallbackBound = BulkheadHealthCodec.date(fromDayString: fallbackDay, timeZone: .gmt)
            .map { $0.addingTimeInterval(-Double(fallbackLookbackDays + 2) * 86_400) }
        switch (earliestDailyBound, fallbackBound) {
        case let (a?, b?): return min(a, b)
        case let (a?, nil): return a
        case let (nil, b?): return b
        case (nil, nil): return nil
        }
    }

    private static func workoutWindowEnd(throughDay day: String) -> Date? {
        BulkheadHealthCodec.date(fromDayString: day, timeZone: .gmt)?.addingTimeInterval(48 * 3600)
    }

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
        days: Int?, exactDay: String? = nil, includeMealDays: Bool = false, timeZone: TimeZone? = nil, includeGram: Bool = true
    ) throws -> [JournalEntry] {
        let manual = try store.loadJournalEntries(days: days, exactDay: exactDay).filter {
            !$0.tags.isEmpty || !($0.note ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard includeGram else { return manual }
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
