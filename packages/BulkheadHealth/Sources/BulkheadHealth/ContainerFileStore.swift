// ContainerFileStore — Coordinated atomic JSON storage for Ballast's semantic container and local Health cache.
// INVARIANT: All reads and writes go through NSFileCoordinator + atomic replacement so iPhone Ballast
// and Mac ballast-mcp never observe partial writes. HealthKit mirrors stay device-local unless explicitly bridged.
// WHY: Keeps Apple Health as source of truth while syncing only Ballast-owned training semantics via iCloud.

import Foundation
import BulkheadCore
#if canImport(HealthKit)
import HealthKit
#endif

public enum ContainerStoreError: Error, LocalizedError, Sendable {
    case coordinationFailed(String)
    case invalidWorkoutID(String)
    case workoutNotFound(UUID)
    case mealNotFound(UUID)

    public var errorDescription: String? {
        switch self {
        case .coordinationFailed(let reason): return "File coordination failed: \(reason)"
        case .invalidWorkoutID(let raw): return "Invalid workout UUID: \(raw)"
        case .workoutNotFound(let id): return "Planned workout not found: \(id.uuidString)"
        case .mealNotFound(let id): return "Planned meal not found: \(id.uuidString)"
        }
    }
}

public protocol HealthContainerStore: Sendable {
    var rootURL: URL { get }
    var healthCacheURL: URL { get }
    func saveWorkout(_ workout: WorkoutDeltaRecord) throws
    func loadWorkouts(since: Date?, activityType: String?, limit: Int?) throws -> [WorkoutDeltaRecord]
    func loadWorkouts(
        since: Date?,
        until: Date?,
        activityType: String?,
        limit: Int?,
        matching predicate: (@Sendable (WorkoutDeltaRecord) -> Bool)?
    ) throws -> [WorkoutDeltaRecord]
    func loadWorkout(matchingID id: UUID) throws -> WorkoutDeltaRecord?
    func countWorkouts() throws -> Int
    @discardableResult
    func deleteWorkouts(matchingIDs ids: Set<UUID>) throws -> [UUID]
    func saveDailySummary(_ summary: DailyHealthSummary) throws
    func loadDailySummaries(days: Int?, exactDay: String?) throws -> [DailyHealthSummary]
    func loadDailySummaries(days: Int?, throughDay: String?) throws -> [DailyHealthSummary]
    func countDailySummaries() throws -> Int
    func saveBodyTrends(_ snapshot: BodyTrendSnapshot) throws
    func loadBodyTrends() throws -> BodyTrendSnapshot?
    func saveSyncStatus(_ status: SyncStatusRecord) throws
    func loadSyncStatus() throws -> SyncStatusRecord?
    func loadPlannedWorkouts(status: PlannedWorkoutStatus?) throws -> [PlannedWatchWorkout]
    func deletePlannedWorkout(id: UUID) throws
    func saveGramMeal(_ meal: PlannedGramMeal) throws
    func loadGramMeals(status: PlannedGramMealStatus?) throws -> [PlannedGramMeal]
    func loadGramMeal(id: UUID) throws -> PlannedGramMeal?
    func deleteGramMeal(id: UUID) throws
    func saveConfig(_ config: BallastConfig) throws
    func loadConfig() throws -> BallastConfig?
    func saveJournalEntry(_ entry: JournalEntry) throws
    func loadJournalEntries(days: Int?, exactDay: String?) throws -> [JournalEntry]
    func countJournalEntries() throws -> Int
    func saveGramSiblingContext(_ context: GramSiblingDailyContext) throws
    func loadGramSiblingContexts(days: Int?, exactDay: String?) throws -> [GramSiblingDailyContext]
    func saveMedicationsSnapshot(_ snapshot: MedicationsSnapshot) throws
    func loadMedicationsSnapshot() throws -> MedicationsSnapshot?
    func saveHealthConditions(_ snapshot: HealthConditionsSnapshot) throws
    func saveHealthConditions(_ snapshot: HealthConditionsSnapshot, replacing previous: HealthConditionsSnapshot?) throws
    func loadHealthConditions() throws -> HealthConditionsSnapshot?
    func saveWorkoutSupplement(_ supplement: WorkoutSupplement) throws
    func saveWorkoutSupplement(_ supplement: WorkoutSupplement, replacing previous: WorkoutSupplement?) throws
    func loadWorkoutSupplement(workoutID: UUID) throws -> WorkoutSupplement?
    func loadWorkoutSupplements() throws -> [WorkoutSupplement]
    func deleteWorkoutSupplement(workoutID: UUID) throws
    func saveHevyState(_ state: HevySyncState) throws
    func loadHevyState() throws -> HevySyncState?
    func saveHevyWorkout(_ workout: HevyWorkoutRecord) throws
    func loadHevyWorkouts(since: Date?, limit: Int?) throws -> [HevyWorkoutRecord]
    func loadHevyWorkout(id: String) throws -> HevyWorkoutRecord?
    func loadHevyWorkout(linkedHealthWorkoutID: UUID) throws -> HevyWorkoutRecord?
    func deleteHevyWorkout(id: String) throws
    func clearHevyData() throws
    func purgeMirroredHealthCache() throws
    func mirrorHealthCacheToContainer() throws
    func migrateLegacyHealthCacheIfNeeded() throws
    func clearLocalHealthCache() throws
}

public extension HealthContainerStore {
    var healthCacheURL: URL { rootURL }
    func loadWorkouts(
        since: Date?,
        until: Date?,
        activityType: String?,
        limit: Int?,
        matching predicate: (@Sendable (WorkoutDeltaRecord) -> Bool)?
    ) throws -> [WorkoutDeltaRecord] {
        let records = try loadWorkouts(since: since, activityType: activityType, limit: nil)
        let filtered = records.filter { record in
            if let until, record.start >= until { return false }
            if let predicate, !predicate(record) { return false }
            return true
        }
        if let limit, limit > 0, filtered.count > limit {
            return Array(filtered.prefix(limit))
        }
        return filtered
    }
    func loadWorkout(matchingID id: UUID) throws -> WorkoutDeltaRecord? {
        try loadWorkouts(since: nil, activityType: nil, limit: nil).first { $0.externalUUID == id }
    }
    func loadDailySummaries(days: Int?, throughDay: String?) throws -> [DailyHealthSummary] {
        guard let throughDay, !throughDay.isEmpty else {
            return try loadDailySummaries(days: days, exactDay: nil)
        }
        let filtered = try loadDailySummaries(days: nil, exactDay: nil).filter { $0.day <= throughDay }
        return days.flatMap { $0 > 0 ? Array(filtered.prefix($0)) : nil } ?? filtered
    }
    func countWorkouts() throws -> Int {
        try loadWorkouts(since: nil, activityType: nil, limit: nil).count
    }
    func countDailySummaries() throws -> Int {
        try loadDailySummaries(days: nil, exactDay: nil).count
    }
    func countJournalEntries() throws -> Int {
        try loadJournalEntries(days: nil, exactDay: nil).count
    }
    @discardableResult
    func deleteWorkouts(matchingIDs ids: Set<UUID>) throws -> [UUID] { [] }
    func saveBodyTrends(_ snapshot: BodyTrendSnapshot) throws {}
    func loadBodyTrends() throws -> BodyTrendSnapshot? { nil }
    func saveMedicationsSnapshot(_ snapshot: MedicationsSnapshot) throws {}
    func loadMedicationsSnapshot() throws -> MedicationsSnapshot? { nil }
    func saveHealthConditions(_ snapshot: HealthConditionsSnapshot) throws {}
    func saveHealthConditions(_ snapshot: HealthConditionsSnapshot, replacing previous: HealthConditionsSnapshot?) throws {
        try saveHealthConditions(snapshot)
    }
    func loadHealthConditions() throws -> HealthConditionsSnapshot? { nil }
    func saveWorkoutSupplement(_ supplement: WorkoutSupplement) throws {}
    func saveWorkoutSupplement(_ supplement: WorkoutSupplement, replacing previous: WorkoutSupplement?) throws {
        try saveWorkoutSupplement(supplement)
    }
    func loadWorkoutSupplement(workoutID: UUID) throws -> WorkoutSupplement? { nil }
    func loadWorkoutSupplements() throws -> [WorkoutSupplement] { [] }
    func deleteWorkoutSupplement(workoutID: UUID) throws {}
    func saveHevyState(_ state: HevySyncState) throws {}
    func loadHevyState() throws -> HevySyncState? { nil }
    func saveHevyWorkout(_ workout: HevyWorkoutRecord) throws {}
    func loadHevyWorkouts(since: Date?, limit: Int?) throws -> [HevyWorkoutRecord] { [] }
    func loadHevyWorkout(id: String) throws -> HevyWorkoutRecord? { nil }
    func loadHevyWorkout(linkedHealthWorkoutID: UUID) throws -> HevyWorkoutRecord? { nil }
    func deleteHevyWorkout(id: String) throws {}
    func clearHevyData() throws {}
    func purgeMirroredHealthCache() throws {}
    func mirrorHealthCacheToContainer() throws {}
    func migrateLegacyHealthCacheIfNeeded() throws {}
    func clearLocalHealthCache() throws {}
}

public final class CoordinatedContainerFileStore: HealthContainerStore, @unchecked Sendable {
    public let rootURL: URL
    public let healthCacheURL: URL
    private let mirrorHealthToContainer: @Sendable () -> Bool
    private let healthMirrorLock = NSRecursiveLock()
    private let fileManager: FileManager
    private let onCoordinatedRead: (@Sendable (URL) -> Void)?

    public var hasSeparateHealthCache: Bool {
        rootURL.standardizedFileURL != healthCacheURL.standardizedFileURL
    }

    public init(
        rootURL: URL,
        healthCacheURL: URL? = nil,
        mirrorHealthToContainer: @escaping @Sendable () -> Bool = { false },
        fileManager: FileManager = .default
    ) {
        self.rootURL = rootURL
        self.healthCacheURL = healthCacheURL ?? rootURL
        self.mirrorHealthToContainer = mirrorHealthToContainer
        self.fileManager = fileManager
        self.onCoordinatedRead = nil
    }

    internal init(
        rootURL: URL,
        healthCacheURL: URL? = nil,
        mirrorHealthToContainer: @escaping @Sendable () -> Bool = { false },
        fileManager: FileManager = .default,
        onCoordinatedRead: (@Sendable (URL) -> Void)?
    ) {
        self.rootURL = rootURL
        self.healthCacheURL = healthCacheURL ?? rootURL
        self.mirrorHealthToContainer = mirrorHealthToContainer
        self.fileManager = fileManager
        self.onCoordinatedRead = onCoordinatedRead
    }

    private var shouldMirrorHealth: Bool {
        hasSeparateHealthCache && mirrorHealthToContainer()
    }

    /// Resolves the iCloud Ubiquity Container's Documents directory when available, falling back
    /// cleanly to a local Application Support directory when iCloud is unavailable (e.g. Simulator).
    public static func resolveDefaultContainerURL(
        ubiquityContainerIdentifier: String? = nil,
        fallbackAppFolderName: String = "BulkheadBallast"
    ) -> (url: URL, isICloudBacked: Bool) {
        if let ubiquityURL = FileManager.default.url(forUbiquityContainerIdentifier: ubiquityContainerIdentifier) {
            return (ubiquityURL.appendingPathComponent("Documents", isDirectory: true), true)
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return (appSupport.appendingPathComponent(fallbackAppFolderName, isDirectory: true), false)
    }

    #if os(macOS)
    /// Discovers an existing Ballast iCloud Ubiquity Container on macOS under `~/Library/Mobile Documents/`.
    public static func discoverMacOSUbiquityContainerURL(
        preferredContainerID: String? = nil,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL? {
        let mobileDocs = homeDirectory
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Mobile Documents", isDirectory: true)
        let fm = FileManager.default

        if let preferredContainerID {
            let folderName = preferredContainerID.replacingOccurrences(of: ".", with: "~")
            let candidate = mobileDocs
                .appendingPathComponent(folderName, isDirectory: true)
                .appendingPathComponent("Documents", isDirectory: true)
            if fm.fileExists(atPath: candidate.path) {
                return candidate
            }
        }

        if let entries = try? fm.contentsOfDirectory(atPath: mobileDocs.path) {
            let ballastFolders = entries
                .filter { $0.hasPrefix("iCloud~") && $0.lowercased().hasSuffix("~ballast") }
                .sorted()
            if let match = ballastFolders.first {
                return mobileDocs
                    .appendingPathComponent(match, isDirectory: true)
                    .appendingPathComponent("Documents", isDirectory: true)
            }
        }

        return nil
    }
    #endif

    // MARK: - Workouts (Rebuildable Local Health Cache + Optional Opt-In Mac Mirror)

    public static func workoutFilename(for workout: WorkoutDeltaRecord, timeZone: TimeZone = .current) -> String {
        let day = BulkheadHealthCodec.dayString(from: workout.start, timeZone: timeZone)
        return "\(day)_\(workout.externalUUID.uuidString.lowercased()).json"
    }

    public func saveWorkout(_ workout: WorkoutDeltaRecord) throws {
        let filename = Self.workoutFilename(for: workout)
        try writeJSON(workout, to: healthDirectoryURL(BulkheadContainerLayout.workoutsDirectory).appendingPathComponent(filename))
        try mirrorWriteIfEnabled(workout, relativeDirectory: BulkheadContainerLayout.workoutsDirectory, filename: filename)
    }

    public func loadWorkouts(since: Date? = nil, activityType: String? = nil, limit: Int? = nil) throws -> [WorkoutDeltaRecord] {
        try loadWorkouts(since: since, until: nil, activityType: activityType, limit: limit, matching: nil)
    }

    public func loadWorkouts(
        since: Date?,
        until: Date?,
        activityType: String?,
        limit: Int?,
        matching predicate: (@Sendable (WorkoutDeltaRecord) -> Bool)?
    ) throws -> [WorkoutDeltaRecord] {
        let dir = healthDirectoryURL(BulkheadContainerLayout.workoutsDirectory)
        let files = try listJSONFiles(in: dir)
        guard !files.isEmpty else { return [] }

        let ordered = Self.orderedNewestFirst(files, dayPrefix: Self.workoutDayPrefix)
        let filterActivity = activityType
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .flatMap { $0.isEmpty ? nil : $0 }
        let boundedLimit = limit.flatMap { $0 > 0 ? $0 : nil }

        // WHY: 48h UTC margin absorbs any writer/reader timezone offset across UTC-12..UTC+14 and DST,
        // while skipping multi-year historical workout files without coordinating them over iCloud Drive.
        // Guard against Date.distantPast wrapping below year 1 CE into BCE.
        let sinceCutoffDay: String? = since.flatMap { date in
            guard date.timeIntervalSince1970 > -62_000_000_000 else { return nil }
            return BulkheadHealthCodec.dayString(from: date.addingTimeInterval(-48 * 3600), timeZone: .gmt)
        }
        let untilCutoffDay = until.map {
            BulkheadHealthCodec.dayString(from: $0.addingTimeInterval(48 * 3600), timeZone: .gmt)
        }

        let coordinator = NSFileCoordinator()
        let decoder = BulkheadHealthCodec.makeDecoder()
        var coordinatorError: NSError?
        var readError: Error?
        var records: [WorkoutDeltaRecord] = []
        var topStarts: [Date] = []
        if let boundedLimit { topStarts.reserveCapacity(min(boundedLimit, files.count)) }
        var limitStopDay: String?

        coordinator.prepare(forReadingItemsAt: [dir], options: [], writingItemsAt: [], options: [],
                            error: &coordinatorError) { finish in
            defer { finish() }
            do {
                for entry in ordered {
                    if let fileDay = entry.day {
                        if let untilCutoffDay, fileDay > untilCutoffDay { continue }
                        if let sinceCutoffDay, fileDay < sinceCutoffDay { break }
                        if let limitStopDay, fileDay < limitStopDay { break }
                    }
                    guard let data = try readData(from: entry.url, coordinator: coordinator),
                          let record = try? decoder.decode(WorkoutDeltaRecord.self, from: data) else { continue }
                    if let since, record.start < since { continue }
                    if let until, record.start >= until { continue }
                    if let filterActivity, record.activityType.lowercased() != filterActivity { continue }
                    guard !Self.isSample(record) else { continue }
                    if let predicate, !predicate(record) { continue }

                    records.append(record)
                    if let boundedLimit {
                        Self.insertTopDescending(record.start, into: &topStarts, maxCount: boundedLimit)
                        if topStarts.count == boundedLimit, let kthStart = topStarts.last {
                            limitStopDay = BulkheadHealthCodec.dayString(
                                from: kthStart.addingTimeInterval(-48 * 3600),
                                timeZone: .gmt
                            )
                        }
                    }
                }
            } catch {
                readError = error
            }
        }
        if let coordinatorError { throw ContainerStoreError.coordinationFailed(coordinatorError.localizedDescription) }
        if let readError { throw readError }

        records.sort { $0.start > $1.start }
        if let boundedLimit, records.count > boundedLimit {
            return Array(records.prefix(boundedLimit))
        }
        return records
    }

    public func loadWorkout(matchingID id: UUID) throws -> WorkoutDeltaRecord? {
        let dir = healthDirectoryURL(BulkheadContainerLayout.workoutsDirectory)
        let files = try listJSONFiles(in: dir)
        guard !files.isEmpty else { return nil }

        let targetLower = id.uuidString.lowercased()
        var exactCandidates: [URL] = []
        var nonStandardFiles: [URL] = []
        for file in files {
            let stem = file.deletingPathExtension().lastPathComponent
            if let fileID = Self.workoutUUID(for: file) {
                if fileID == id { exactCandidates.append(file) }
            } else if stem.lowercased() == targetLower {
                exactCandidates.append(file)
            } else {
                nonStandardFiles.append(file)
            }
        }

        let candidates = Self.orderedNewestFirst(exactCandidates, dayPrefix: Self.workoutDayPrefix).map(\.url) + nonStandardFiles
        guard !candidates.isEmpty else { return nil }

        let coordinator = NSFileCoordinator()
        let decoder = BulkheadHealthCodec.makeDecoder()
        var coordinatorError: NSError?
        var readError: Error?
        var matched: WorkoutDeltaRecord?

        coordinator.prepare(forReadingItemsAt: [dir], options: [], writingItemsAt: [], options: [],
                            error: &coordinatorError) { finish in
            defer { finish() }
            do {
                for file in candidates {
                    guard let data = try readData(from: file, coordinator: coordinator),
                          let record = try? decoder.decode(WorkoutDeltaRecord.self, from: data) else { continue }
                    if record.externalUUID == id, !Self.isSample(record) {
                        matched = record
                        break
                    }
                }
            } catch {
                readError = error
            }
        }
        if let coordinatorError { throw ContainerStoreError.coordinationFailed(coordinatorError.localizedDescription) }
        if let readError { throw readError }
        return matched
    }

    public func countWorkouts() throws -> Int {
        let dir = healthDirectoryURL(BulkheadContainerLayout.workoutsDirectory)
        let files = try listJSONFiles(in: dir)
        guard !files.isEmpty else { return 0 }

        var fastCount = 0
        var toInspect: [URL] = []
        for file in files {
            if Self.isFastCountCandidate(file),
               Self.workoutDayPrefix(for: file) != nil,
               let id = Self.workoutUUID(for: file),
               !Self.isSampleCandidateWorkoutID(id) {
                fastCount += 1
            } else {
                toInspect.append(file)
            }
        }
        guard !toInspect.isEmpty else { return fastCount }
        let inspected: [WorkoutDeltaRecord] = try readHistory(in: dir, files: toInspect) { !Self.isSample($0) }
        return fastCount + inspected.count
    }

    @discardableResult
    public func deleteWorkouts(matchingIDs ids: Set<UUID>) throws -> [UUID] {
        guard !ids.isEmpty else { return [] }
        var removed = Set<UUID>()
        try deleteMatchingWorkouts(ids, in: healthDirectoryURL(BulkheadContainerLayout.workoutsDirectory), removed: &removed)
        if hasSeparateHealthCache {
            try deleteMatchingWorkouts(ids, in: directoryURL(BulkheadContainerLayout.workoutsDirectory), removed: &removed)
        }
        return removed.sorted { $0.uuidString < $1.uuidString }
    }

    private func deleteMatchingWorkouts(_ ids: Set<UUID>, in directory: URL, removed: inout Set<UUID>) throws {
        let files = try listJSONFiles(in: directory)
        guard !files.isEmpty else { return }
        let decoder = BulkheadHealthCodec.makeDecoder()
        for file in files {
            let filenameLower = file.deletingPathExtension().lastPathComponent.lowercased()
            let suffixMatch = ids.first { filenameLower.hasSuffix("_\($0.uuidString.lowercased())") }
            if let data = try readData(from: file),
               let record = try? decoder.decode(WorkoutDeltaRecord.self, from: data) {
                if record.matchesDeletionIDs(ids) {
                    try deleteFile(at: file)
                    removed.insert(record.externalUUID)
                }
            } else if let suffixMatch {
                try deleteFile(at: file)
                removed.insert(suffixMatch)
            }
        }
    }

    // MARK: - Daily Summaries

    public func saveDailySummary(_ summary: DailyHealthSummary) throws {
        let filename = "\(summary.day).json"
        try writeJSON(summary, to: healthDirectoryURL(BulkheadContainerLayout.dailyMetricsDirectory).appendingPathComponent(filename))
        try mirrorWriteIfEnabled(summary, relativeDirectory: BulkheadContainerLayout.dailyMetricsDirectory, filename: filename)
    }

    public func loadDailySummaries(days: Int? = nil, exactDay: String? = nil) throws -> [DailyHealthSummary] {
        try loadDays(in: healthDirectoryURL(BulkheadContainerLayout.dailyMetricsDirectory), days: days, exactDay: exactDay, excluding: Self.isSample)
    }

    public func loadDailySummaries(days: Int?, throughDay: String?) throws -> [DailyHealthSummary] {
        try loadDays(in: healthDirectoryURL(BulkheadContainerLayout.dailyMetricsDirectory), days: days, exactDay: nil, throughDay: throughDay, excluding: Self.isSample)
    }

    public func countDailySummaries() throws -> Int {
        let dir = healthDirectoryURL(BulkheadContainerLayout.dailyMetricsDirectory)
        let files = try listJSONFiles(in: dir)
        guard !files.isEmpty else { return 0 }

        var candidateSampleDays = Set<String>()
        for markerDay in sampleMarkerWorkoutDays() {
            if let anchor = BulkheadHealthCodec.date(fromDayString: markerDay, timeZone: .gmt) {
                for offset in -40...5 {
                    let day = BulkheadHealthCodec.dayString(from: anchor.addingTimeInterval(Double(offset) * 86_400), timeZone: .gmt)
                    candidateSampleDays.insert(day)
                }
            }
        }

        var fastCount = 0
        var toInspect: [URL] = []
        for file in files {
            if Self.isFastCountCandidate(file),
               let day = Self.exactDayStem(for: file),
               !candidateSampleDays.contains(day) {
                fastCount += 1
            } else {
                toInspect.append(file)
            }
        }
        guard !toInspect.isEmpty else { return fastCount }
        let inspected: [DailyHealthSummary] = try readHistory(in: dir, files: toInspect) { !Self.isSample($0) }
        return fastCount + inspected.count
    }

    private func loadDays<Row: Decodable & Identifiable>(
        in dir: URL,
        days: Int?,
        exactDay: String?,
        throughDay: String? = nil,
        excluding isSample: (Row) -> Bool
    ) throws -> [Row] where Row.ID == String {
        if let exactDay, !exactDay.isEmpty {
            guard let data = try readData(from: dir.appendingPathComponent("\(exactDay).json")) else { return [] }
            let row = try BulkheadHealthCodec.makeDecoder().decode(Row.self, from: data)
            return isSample(row) ? [] : [row]
        }

        let files = try listJSONFiles(in: dir)
        guard !files.isEmpty else { return [] }

        let ordered = Self.orderedNewestFirst(files, dayPrefix: Self.exactDayStem)
        let boundedDays = days.flatMap { $0 > 0 ? $0 : nil }
        let upperDay = throughDay.flatMap { $0.isEmpty ? nil : $0 }

        let coordinator = NSFileCoordinator()
        let decoder = BulkheadHealthCodec.makeDecoder()
        var coordinatorError: NSError?
        var readError: Error?
        var rows: [Row] = []
        var topDays: [String] = []
        if let boundedDays { topDays.reserveCapacity(min(boundedDays, files.count)) }

        coordinator.prepare(forReadingItemsAt: [dir], options: [], writingItemsAt: [], options: [],
                            error: &coordinatorError) { finish in
            defer { finish() }
            do {
                for entry in ordered {
                    if let fileDay = entry.day {
                        if let upperDay, fileDay > upperDay { continue }
                        if let boundedDays, topDays.count == boundedDays,
                           let kthDay = topDays.last, fileDay < kthDay {
                            break
                        }
                    }
                    guard let data = try readData(from: entry.url, coordinator: coordinator),
                          let row = try? decoder.decode(Row.self, from: data) else { continue }
                    if let upperDay, row.id > upperDay { continue }
                    guard !isSample(row) else { continue }
                    rows.append(row)
                    if let boundedDays {
                        Self.insertTopDescending(row.id, into: &topDays, maxCount: boundedDays)
                    }
                }
            } catch {
                readError = error
            }
        }
        if let coordinatorError { throw ContainerStoreError.coordinationFailed(coordinatorError.localizedDescription) }
        if let readError { throw readError }

        rows.sort { $0.id > $1.id }
        return boundedDays.map { Array(rows.prefix($0)) } ?? rows
    }

    // MARK: - Derived body trends (separate from daily summaries and webhook payloads)

    private var bodyTrendsFile: URL { healthDirectoryURL(BulkheadContainerLayout.derivedDirectory).appendingPathComponent("body-trends.json") }
    private var mirroredBodyTrendsFile: URL { directoryURL(BulkheadContainerLayout.derivedDirectory).appendingPathComponent("body-trends.json") }

    public func saveBodyTrends(_ snapshot: BodyTrendSnapshot) throws {
        try writeJSON(snapshot, to: bodyTrendsFile)
        try mirrorWriteIfEnabled(snapshot, relativeDirectory: BulkheadContainerLayout.derivedDirectory, filename: "body-trends.json")
    }

    public func loadBodyTrends() throws -> BodyTrendSnapshot? {
        guard let data = try readData(from: bodyTrendsFile) else { return nil }
        let snapshot = try BulkheadHealthCodec.makeDecoder().decode(BodyTrendSnapshot.self, from: data)
        guard snapshot.schemaVersion == BodyTrendSnapshot.currentSchema,
              snapshot.algorithmVersion == BodyTrendSnapshot.currentAlgorithm else { return nil }
        // Never present an old cache as a successful refresh after a failed or locked read.
        if let status = try loadSyncStatus(), status.lastError != nil,
           let started = status.lastSyncStartedAt, started >= snapshot.generatedAt { return nil }
        return snapshot
    }

    // MARK: - Sync Status

    public func saveSyncStatus(_ status: SyncStatusRecord) throws {
        let dir = directoryURL(BulkheadContainerLayout.syncStateDirectory)
        let fileURL = dir.appendingPathComponent(BulkheadContainerLayout.syncStatusFilename)
        try writeJSON(status, to: fileURL)
    }

    public func loadSyncStatus() throws -> SyncStatusRecord? {
        let fileURL = directoryURL(BulkheadContainerLayout.syncStateDirectory)
            .appendingPathComponent(BulkheadContainerLayout.syncStatusFilename)
        guard let data = try readData(from: fileURL) else { return nil }
        let status = try BulkheadHealthCodec.makeDecoder().decode(SyncStatusRecord.self, from: data)
        if status.deviceName == "Sample Dataset", status.workoutsSyncedCount == 2,
           status.dailyDaysSyncedCount == 35, status.lastSyncStartedAt == status.lastSuccessAt { return nil }
        return status
    }

    // MARK: - One-way import of pre-programme plans

    public func loadPlannedWorkouts(status: PlannedWorkoutStatus? = nil) throws -> [PlannedWatchWorkout] {
        let dir = directoryURL(BulkheadContainerLayout.plannedWorkoutsDirectory)
        let files = try listJSONFiles(in: dir)
        let decoder = BulkheadHealthCodec.makeDecoder()

        var plans: [PlannedWatchWorkout] = []
        plans.reserveCapacity(files.count)
        for file in files {
            if let data = try readData(from: file),
               let plan = try? decoder.decode(PlannedWatchWorkout.self, from: data) {
                if let status, plan.status != status { continue }
                plans.append(plan)
            }
        }
        plans.sort { $0.scheduledFor < $1.scheduledFor }
        return plans
    }

    public func deletePlannedWorkout(id: UUID) throws {
        let fileURL = directoryURL(BulkheadContainerLayout.plannedWorkoutsDirectory)
            .appendingPathComponent("\(id.uuidString.lowercased()).json")
        try deleteFile(at: fileURL)
    }

    // MARK: - Gram Meals Inbox

    public func saveGramMeal(_ meal: PlannedGramMeal) throws {
        let dir = directoryURL(BulkheadContainerLayout.gramMealsInboxDirectory)
        let fileURL = dir.appendingPathComponent("\(meal.id.uuidString.lowercased()).json")
        try writeJSON(meal, to: fileURL)
    }

    public func loadGramMeals(status: PlannedGramMealStatus? = nil) throws -> [PlannedGramMeal] {
        let dir = directoryURL(BulkheadContainerLayout.gramMealsInboxDirectory)
        let files = try listJSONFiles(in: dir)
        let decoder = BulkheadHealthCodec.makeDecoder()

        var meals: [PlannedGramMeal] = []
        meals.reserveCapacity(files.count)
        for file in files {
            if let data = try readData(from: file),
               let meal = try? decoder.decode(PlannedGramMeal.self, from: data) {
                if let status, meal.status != status { continue }
                meals.append(meal)
            }
        }
        meals.sort { lhs, rhs in
            if lhs.dateString != rhs.dateString {
                return lhs.dateString < rhs.dateString
            }
            let lDate = lhs.createdAt ?? lhs.updatedAt ?? .distantPast
            let rDate = rhs.createdAt ?? rhs.updatedAt ?? .distantPast
            if lDate != rDate {
                return lDate < rDate
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        return meals
    }

    public func loadGramMeal(id: UUID) throws -> PlannedGramMeal? {
        let fileURL = directoryURL(BulkheadContainerLayout.gramMealsInboxDirectory)
            .appendingPathComponent("\(id.uuidString.lowercased()).json")
        guard let data = try readData(from: fileURL) else { return nil }
        return try BulkheadHealthCodec.makeDecoder().decode(PlannedGramMeal.self, from: data)
    }

    public func deleteGramMeal(id: UUID) throws {
        let fileURL = directoryURL(BulkheadContainerLayout.gramMealsInboxDirectory)
            .appendingPathComponent("\(id.uuidString.lowercased()).json")
        try deleteFile(at: fileURL)
    }

    // MARK: - Synced Ballast Config

    public func saveConfig(_ config: BallastConfig) throws {
        let dir = directoryURL(BulkheadContainerLayout.configDirectory)
        let fileURL = dir.appendingPathComponent(BulkheadContainerLayout.configFilename)
        try writeJSON(config, to: fileURL)
    }

    public func loadConfig() throws -> BallastConfig? {
        let fileURL = directoryURL(BulkheadContainerLayout.configDirectory)
            .appendingPathComponent(BulkheadContainerLayout.configFilename)
        guard let data = try readData(from: fileURL) else { return nil }
        return try BulkheadHealthCodec.makeDecoder().decode(BallastConfig.self, from: data)
    }

    // MARK: - Journal Entries

    public func saveJournalEntry(_ entry: JournalEntry) throws {
        let dir = directoryURL(BulkheadContainerLayout.journalDirectory)
        let fileURL = dir.appendingPathComponent("\(entry.day).json")
        try writeJSON(entry, to: fileURL)
    }

    public func loadJournalEntries(days: Int? = nil, exactDay: String? = nil) throws -> [JournalEntry] {
        try loadDays(in: directoryURL(BulkheadContainerLayout.journalDirectory), days: days, exactDay: exactDay, excluding: isSample)
    }

    public func countJournalEntries() throws -> Int {
        let dir = directoryURL(BulkheadContainerLayout.journalDirectory)
        let files = try listJSONFiles(in: dir)
        guard !files.isEmpty else { return 0 }

        var candidateSampleDays = Set<String>()
        for markerDay in sampleMarkerWorkoutDays() {
            if let anchor = BulkheadHealthCodec.date(fromDayString: markerDay, timeZone: .gmt) {
                for offset in Self.sampleJournalOffsets {
                    let day = BulkheadHealthCodec.dayString(from: anchor.addingTimeInterval(-Double(offset) * 86_400), timeZone: .gmt)
                    candidateSampleDays.insert(day)
                }
            }
        }

        var fastCount = 0
        var toInspect: [URL] = []
        for file in files {
            if Self.isFastCountCandidate(file),
               let day = Self.exactDayStem(for: file),
               !candidateSampleDays.contains(day) {
                fastCount += 1
            } else {
                toInspect.append(file)
            }
        }
        guard !toInspect.isEmpty else { return fastCount }
        let inspected: [JournalEntry] = try readHistory(in: dir, files: toInspect) { !isSample($0) }
        return fastCount + inspected.count
    }

    // MARK: - Read-Only Gram Sibling Context

    public func saveGramSiblingContext(_ context: GramSiblingDailyContext) throws {
        let dir = directoryURL(BulkheadContainerLayout.gramContextDirectory)
        let fileURL = dir.appendingPathComponent("\(context.day).json")
        try writeJSON(context, to: fileURL)
    }

    public func loadGramSiblingContexts(days: Int? = nil, exactDay: String? = nil) throws -> [GramSiblingDailyContext] {
        try loadDays(in: directoryURL(BulkheadContainerLayout.gramContextDirectory), days: days, exactDay: exactDay, excluding: isSample)
    }

    // MARK: - Read-Only Medications Snapshot (iOS 26+ Apple Health)

    public func saveMedicationsSnapshot(_ snapshot: MedicationsSnapshot) throws {
        let filename = BulkheadContainerLayout.medicationsSnapshotFilename
        try writeJSON(snapshot, to: healthDirectoryURL(BulkheadContainerLayout.medicationsDirectory).appendingPathComponent(filename))
        try mirrorWriteIfEnabled(snapshot, relativeDirectory: BulkheadContainerLayout.medicationsDirectory, filename: filename)
    }

    public func loadMedicationsSnapshot() throws -> MedicationsSnapshot? {
        let fileURL = healthDirectoryURL(BulkheadContainerLayout.medicationsDirectory)
            .appendingPathComponent(BulkheadContainerLayout.medicationsSnapshotFilename)
        guard let data = try readData(from: fileURL) else { return nil }
        return try BulkheadHealthCodec.makeDecoder().decode(MedicationsSnapshot.self, from: data)
    }

    // MARK: - Medical Conditions & Active Episodes (Ballast-Owned iCloud Semantic Container)

    public func saveHealthConditions(_ snapshot: HealthConditionsSnapshot) throws {
        let fileURL = directoryURL(BulkheadContainerLayout.conditionsDirectory)
            .appendingPathComponent(BulkheadContainerLayout.conditionsFilename)
        try writeJSON(snapshot, to: fileURL)
    }

    public func saveHealthConditions(_ snapshot: HealthConditionsSnapshot, replacing previous: HealthConditionsSnapshot?) throws {
        let fileURL = directoryURL(BulkheadContainerLayout.conditionsDirectory)
            .appendingPathComponent(BulkheadContainerLayout.conditionsFilename)
        try writeJSON(snapshot, to: fileURL, immutable: previous == nil) { path in
            guard let previous else { return }
            let stub = Self.placeholderURL(for: path)
            if !self.fileManager.fileExists(atPath: path.path) {
                if self.fileManager.fileExists(atPath: stub.path) {
                    try? self.fileManager.startDownloadingUbiquitousItem(at: stub)
                    throw TrainingError.conflict("id", "Waiting for conditions to download from iCloud.")
                }
                guard previous == .empty else {
                    throw TrainingError.conflict("id", "This item changed. Refresh before editing.")
                }
                return
            }
            let current = try BulkheadHealthCodec.makeDecoder().decode(HealthConditionsSnapshot.self, from: Data(contentsOf: path))
            guard current == previous else {
                throw TrainingError.conflict("id", "This item changed. Refresh before editing.")
            }
        }
    }

    public func loadHealthConditions() throws -> HealthConditionsSnapshot? {
        let fileURL = directoryURL(BulkheadContainerLayout.conditionsDirectory)
            .appendingPathComponent(BulkheadContainerLayout.conditionsFilename)
        guard let data = try readData(from: fileURL) else { return nil }
        return try BulkheadHealthCodec.makeDecoder().decode(HealthConditionsSnapshot.self, from: data)
    }

    // MARK: - Workout Supplements (Ballast-Owned Non-HealthKit Semantics in Semantic Container)

    public func saveWorkoutSupplement(_ supplement: WorkoutSupplement) throws {
        let clean = try supplement.validated()
        let fileURL = supplementFileURL(workoutID: clean.workoutID)
        if clean.isEmpty {
            try deleteFile(at: fileURL)
            return
        }
        try writeJSON(clean, to: fileURL)
    }

    public func saveWorkoutSupplement(_ supplement: WorkoutSupplement, replacing previous: WorkoutSupplement?) throws {
        let clean = try supplement.validated()
        let fileURL = supplementFileURL(workoutID: clean.workoutID)
        if clean.isEmpty {
            if let previous {
                // Confirm the supplement wasn't concurrently modified before deleting.
                if let data = try readData(from: fileURL) {
                    let current = try BulkheadHealthCodec.makeDecoder().decode(WorkoutSupplement.self, from: data)
                    guard current == previous else {
                        throw TrainingError.conflict("id", "This workout note changed. Refresh before editing.")
                    }
                }
            }
            try deleteFile(at: fileURL)
            return
        }
        try replaceJSON(clean, at: fileURL, replacing: previous)
    }

    public func loadWorkoutSupplement(workoutID: UUID) throws -> WorkoutSupplement? {
        guard let data = try readData(from: supplementFileURL(workoutID: workoutID)) else { return nil }
        return try BulkheadHealthCodec.makeDecoder().decode(WorkoutSupplement.self, from: data)
    }

    public func loadWorkoutSupplements() throws -> [WorkoutSupplement] {
        let dir = directoryURL(BulkheadContainerLayout.workoutSupplementsDirectory)
        var items: [WorkoutSupplement] = try readHistory(in: dir) { _ in true }
        items.sort { $0.updatedAt > $1.updatedAt }
        return items
    }

    public func deleteWorkoutSupplement(workoutID: UUID) throws {
        try deleteFile(at: supplementFileURL(workoutID: workoutID))
    }

    private func supplementFileURL(workoutID: UUID) -> URL {
        directoryURL(BulkheadContainerLayout.workoutSupplementsDirectory)
            .appendingPathComponent("\(workoutID.uuidString.lowercased()).json")
    }

    // MARK: - Hevy Sync State & Logged Strength Workouts (Ballast-Owned iCloud Semantic Container)

    public func saveHevyState(_ state: HevySyncState) throws {
        let fileURL = directoryURL(BulkheadContainerLayout.hevyDirectory)
            .appendingPathComponent(BulkheadContainerLayout.hevyStateFilename)
        try writeJSON(state, to: fileURL)
    }

    public func loadHevyState() throws -> HevySyncState? {
        let fileURL = directoryURL(BulkheadContainerLayout.hevyDirectory)
            .appendingPathComponent(BulkheadContainerLayout.hevyStateFilename)
        guard let data = try readData(from: fileURL) else { return nil }
        return try BulkheadHealthCodec.makeDecoder().decode(HevySyncState.self, from: data)
    }

    public static func hevyWorkoutFilename(for workout: HevyWorkoutRecord, timeZone: TimeZone = .gmt) -> String {
        let day = BulkheadHealthCodec.dayString(from: workout.startTime, timeZone: timeZone)
        let safeID = sanitizeHevyID(workout.id)
        return "\(day)_\(safeID).json"
    }

    private static func sanitizeHevyID(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let value = String(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        return value.isEmpty ? "workout" : value
    }

    private static func filenameMatchesHevyID(_ file: URL, safeID: String) -> Bool {
        let stem = file.deletingPathExtension().lastPathComponent
        guard stem.count > 11, let underscore = stem.firstIndex(of: "_") else { return false }
        let suffix = stem[stem.index(after: underscore)...]
        return suffix == safeID
    }

    public func saveHevyWorkout(_ workout: HevyWorkoutRecord) throws {
        let dir = directoryURL(BulkheadContainerLayout.hevyWorkoutsDirectory)
        let targetName = Self.hevyWorkoutFilename(for: workout)
        let targetURL = dir.appendingPathComponent(targetName)
        let safeID = Self.sanitizeHevyID(workout.id)
        let decoder = BulkheadHealthCodec.makeDecoder()
        if let existing = try? listJSONFiles(in: dir) {
            for file in existing where file.lastPathComponent != targetName && Self.filenameMatchesHevyID(file, safeID: safeID) {
                if let data = try? readData(from: file),
                   let record = try? decoder.decode(HevyWorkoutRecord.self, from: data),
                   record.id == workout.id {
                    try? deleteFile(at: file)
                }
            }
        }
        try writeJSON(workout, to: targetURL)
    }

    public func loadHevyWorkouts(since: Date? = nil, limit: Int? = nil) throws -> [HevyWorkoutRecord] {
        let dir = directoryURL(BulkheadContainerLayout.hevyWorkoutsDirectory)
        var records: [HevyWorkoutRecord] = try readHistory(in: dir) { record in
            if let since, record.startTime < since { return false }
            return true
        }
        records.sort { ($0.startTime, $0.id) > ($1.startTime, $1.id) }
        if let limit, limit > 0, records.count > limit {
            return Array(records.prefix(limit))
        }
        return records
    }

    public func loadHevyWorkout(id: String) throws -> HevyWorkoutRecord? {
        let dir = directoryURL(BulkheadContainerLayout.hevyWorkoutsDirectory)
        let safeID = Self.sanitizeHevyID(id)
        let files = try listJSONFiles(in: dir)
        let decoder = BulkheadHealthCodec.makeDecoder()
        for file in files where Self.filenameMatchesHevyID(file, safeID: safeID) {
            if let data = try readData(from: file),
               let record = try? decoder.decode(HevyWorkoutRecord.self, from: data),
               record.id == id {
                return record
            }
        }
        return try loadHevyWorkouts(since: nil, limit: nil).first { $0.id == id }
    }

    public func loadHevyWorkout(linkedHealthWorkoutID: UUID) throws -> HevyWorkoutRecord? {
        try loadHevyWorkouts(since: nil, limit: nil).first { $0.linkedHealthWorkoutID == linkedHealthWorkoutID }
    }

    public func deleteHevyWorkout(id: String) throws {
        let dir = directoryURL(BulkheadContainerLayout.hevyWorkoutsDirectory)
        let safeID = Self.sanitizeHevyID(id)
        let decoder = BulkheadHealthCodec.makeDecoder()
        for file in try listJSONFiles(in: dir) {
            let candidate = Self.filenameMatchesHevyID(file, safeID: safeID)
            if let data = try readData(from: file),
               let record = try? decoder.decode(HevyWorkoutRecord.self, from: data) {
                if record.id == id {
                    try deleteFile(at: file)
                }
            } else if candidate {
                try deleteFile(at: file)
            }
        }
    }

    public func clearHevyData() throws {
        let stateURL = directoryURL(BulkheadContainerLayout.hevyDirectory)
            .appendingPathComponent(BulkheadContainerLayout.hevyStateFilename)
        try deleteFile(at: stateURL)
        for file in try listJSONFiles(in: directoryURL(BulkheadContainerLayout.hevyWorkoutsDirectory)) {
            try deleteFile(at: file)
        }
    }

    // MARK: - Rebuildable Health Cache Lifecycle & Mac Mirror

    private static let healthCacheDirectories = [
        BulkheadContainerLayout.workoutsDirectory,
        BulkheadContainerLayout.dailyMetricsDirectory,
        BulkheadContainerLayout.derivedDirectory,
        BulkheadContainerLayout.medicationsDirectory
    ]

    private func mirrorWriteIfEnabled<T: Encodable>(_ value: T, relativeDirectory: String, filename: String) throws {
        try healthMirrorLock.withLock {
            guard shouldMirrorHealth else { return }
            try writeJSON(value, to: directoryURL(relativeDirectory).appendingPathComponent(filename))
        }
    }

    public func purgeMirroredHealthCache() throws {
        guard hasSeparateHealthCache else { return }
        try healthMirrorLock.withLock {
            for relative in Self.healthCacheDirectories {
                for file in try listJSONFiles(in: directoryURL(relative)) {
                    try deleteFile(at: file)
                }
            }
        }
    }

    public func mirrorHealthCacheToContainer() throws {
        guard hasSeparateHealthCache else { return }
        try healthMirrorLock.withLock {
            guard shouldMirrorHealth else { return }
            for relative in Self.healthCacheDirectories {
                let sourceDir = healthDirectoryURL(relative)
                let destDir = directoryURL(relative)
                let sourceFiles = try listJSONFiles(in: sourceDir)
                let sourceNames = Set(sourceFiles.map(\.lastPathComponent))
                for file in sourceFiles {
                    guard shouldMirrorHealth else { return }
                    if let data = try readData(from: file) {
                        try writeData(data, to: destDir.appendingPathComponent(file.lastPathComponent))
                    }
                }
                for stale in try listJSONFiles(in: destDir) where !sourceNames.contains(stale.lastPathComponent) {
                    try deleteFile(at: stale)
                }
            }
        }
    }

    /// One-time v0.7→v0.8 upgrade migration: copies legacy iCloud Health cache into device-local storage,
    /// then purges iCloud Health files whenever the explicit Mac Health bridge is off.
    public func migrateLegacyHealthCacheIfNeeded() throws {
        guard hasSeparateHealthCache else { return }
        try healthMirrorLock.withLock {
            let localEmpty = try Self.healthCacheDirectories.allSatisfy {
                try listJSONFiles(in: healthDirectoryURL($0)).isEmpty
            }
            if localEmpty {
                for relative in Self.healthCacheDirectories {
                    let legacyFiles = try listJSONFiles(in: directoryURL(relative))
                    let localDir = healthDirectoryURL(relative)
                    for file in legacyFiles {
                        if let data = try readData(from: file) {
                            try writeData(data, to: localDir.appendingPathComponent(file.lastPathComponent))
                        }
                    }
                }
            }
            if !shouldMirrorHealth {
                try purgeMirroredHealthCache()
            }
        }
    }

    public func clearLocalHealthCache() throws {
        try healthMirrorLock.withLock {
            for relative in Self.healthCacheDirectories {
                for file in try listJSONFiles(in: healthDirectoryURL(relative)) {
                    try deleteFile(at: file)
                }
            }
            if hasSeparateHealthCache {
                try purgeMirroredHealthCache()
            }
        }
    }

    // MARK: - Coordinated Primitives

    static func placeholderURL(for fileURL: URL) -> URL {
        fileURL.deletingLastPathComponent().appendingPathComponent(".\(fileURL.lastPathComponent).icloud")
    }

    static func logicalJSONURL(from entryURL: URL, in directory: URL) -> URL? {
        let name = entryURL.lastPathComponent
        if name.hasPrefix(".") && name.hasSuffix(".json.icloud") {
            let trimmed = String(name.dropFirst().dropLast(".icloud".count))
            guard !trimmed.isEmpty, !trimmed.hasPrefix(".") else { return nil }
            return directory.appendingPathComponent(trimmed)
        }
        guard !name.hasPrefix("."), entryURL.pathExtension.lowercased() == "json" else { return nil }
        return entryURL
    }

    func deleteFile(at fileURL: URL) throws {
        let stubURL = Self.placeholderURL(for: fileURL)
        let targets = [fileURL, stubURL].filter { fileManager.fileExists(atPath: $0.path) }
        guard !targets.isEmpty else { return }

        for target in targets {
            var coordinatorError: NSError?
            var deleteError: Error?
            let coordinator = NSFileCoordinator()
            coordinator.coordinate(writingItemAt: target, options: .forDeleting, error: &coordinatorError) { coordinatedURL in
                do {
                    if fileManager.fileExists(atPath: coordinatedURL.path) {
                        try fileManager.removeItem(at: coordinatedURL)
                    }
                } catch {
                    deleteError = error
                }
            }
            if let coordinatorError { throw ContainerStoreError.coordinationFailed(coordinatorError.localizedDescription) }
            if let deleteError { throw deleteError }
        }
    }

    private func directoryURL(_ relativePath: String) -> URL {
        rootURL.appendingPathComponent(relativePath, isDirectory: true)
    }

    private func healthDirectoryURL(_ relativePath: String) -> URL {
        healthCacheURL.appendingPathComponent(relativePath, isDirectory: true)
    }

    func listJSONFiles(in directory: URL) throws -> [URL] {
        guard fileManager.fileExists(atPath: directory.path) else { return [] }
        let items = try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: []
        )
        var byName: [String: URL] = [:]
        for item in items {
            guard let logical = Self.logicalJSONURL(from: item, in: directory) else { continue }
            byName[logical.lastPathComponent] = logical
        }
        return byName.values.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Compare inside the same coordination block as the write. Separate agents run in separate processes.
    func replaceJSON<T: Codable & Equatable>(_ value: T, at url: URL, replacing previous: T?) throws {
        try writeJSON(value, to: url, immutable: previous == nil) { path in
            if let previous {
                let current = try BulkheadHealthCodec.makeDecoder().decode(T.self, from: Data(contentsOf: path))
                guard current == previous else {
                    throw TrainingError.conflict("id", "This item changed. Refresh before editing.")
                }
            }
        }
    }

    func writeJSON<T: Encodable>(_ value: T, to fileURL: URL, immutable: Bool = false,
                                 validate: ((URL) throws -> Void)? = nil) throws {
        let data = try BulkheadHealthCodec.makeEncoder().encode(value)
        try writeData(data, to: fileURL, immutable: immutable, validate: validate)
    }

    func writeData(_ data: Data, to fileURL: URL, immutable: Bool = false,
                   validate: ((URL) throws -> Void)? = nil) throws {
        let parent = fileURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)

        var coordinatorError: NSError?
        var writeError: Error?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(writingItemAt: fileURL, options: .forReplacing, error: &coordinatorError) { coordinatedURL in
            do {
                if immutable,
                   fileManager.fileExists(atPath: coordinatedURL.path) ||
                   fileManager.fileExists(atPath: Self.placeholderURL(for: coordinatedURL).path) {
                    throw TrainingError.conflict("id", "This change ID is already in use.")
                }
                try validate?(coordinatedURL)
                try data.write(to: coordinatedURL, options: [.atomic])
            } catch {
                writeError = error
            }
        }
        if let coordinatorError { throw ContainerStoreError.coordinationFailed(coordinatorError.localizedDescription) }
        if let writeError { throw writeError }
    }

    // MARK: - Filename Ordering & Bounded Scan Helpers

    static func isValidDayString(_ raw: Substring) -> Bool {
        guard raw.utf8.count == 10 else { return false }
        let bytes = Array(raw.utf8)
        guard bytes[4] == UInt8(ascii: "-"), bytes[7] == UInt8(ascii: "-") else { return false }
        func digit(_ b: UInt8) -> Int? {
            b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9") ? Int(b - UInt8(ascii: "0")) : nil
        }
        guard let y0 = digit(bytes[0]), let y1 = digit(bytes[1]), let y2 = digit(bytes[2]), let y3 = digit(bytes[3]),
              let m0 = digit(bytes[5]), let m1 = digit(bytes[6]),
              let d0 = digit(bytes[8]), let d1 = digit(bytes[9]) else { return false }
        let year = y0 * 1000 + y1 * 100 + y2 * 10 + y3
        let month = m0 * 10 + m1
        let day = d0 * 10 + d1
        guard year >= 1, (1...12).contains(month), day >= 1 else { return false }
        let maxDay: Int
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: maxDay = 31
        case 4, 6, 9, 11: maxDay = 30
        case 2:
            let leap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
            maxDay = leap ? 29 : 28
        default: return false
        }
        return day <= maxDay
    }

    static func workoutDayPrefix(for file: URL) -> String? {
        let stem = file.deletingPathExtension().lastPathComponent
        let head = stem.prefix(11)
        guard head.count == 11, head.last == "_" else { return nil }
        let prefix = head.dropLast()
        guard isValidDayString(prefix) else { return nil }
        return String(prefix)
    }

    static func workoutUUID(for file: URL) -> UUID? {
        let stem = file.deletingPathExtension().lastPathComponent
        guard let underscore = stem.lastIndex(of: "_") else { return nil }
        let suffix = stem[stem.index(after: underscore)...]
        guard suffix.utf8.count == 36 else { return nil }
        return UUID(uuidString: String(suffix))
    }

    static func exactDayStem(for file: URL) -> String? {
        let stem = file.deletingPathExtension().lastPathComponent
        guard isValidDayString(stem[...]) else { return nil }
        return stem
    }

    private static func isFastCountCandidate(_ file: URL) -> Bool {
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              (values.fileSize ?? 0) > 2 else {
            return false
        }
        return true
    }

    private static func orderedNewestFirst(
        _ files: [URL],
        dayPrefix: (URL) -> String?
    ) -> [(url: URL, day: String?)] {
        files.map { ($0, dayPrefix($0)) }.sorted { lhs, rhs in
            switch (lhs.day, rhs.day) {
            case (nil, nil):
                return lhs.url.lastPathComponent < rhs.url.lastPathComponent
            case (nil, .some):
                return true
            case (.some, nil):
                return false
            case let (l?, r?):
                if l != r { return l > r }
                return lhs.url.lastPathComponent > rhs.url.lastPathComponent
            }
        }
    }

    private static func insertTopDescending<T: Comparable>(_ value: T, into sortedDescending: inout [T], maxCount: Int) {
        if sortedDescending.count == maxCount, let smallest = sortedDescending.last, value <= smallest {
            return
        }
        var insertAt = sortedDescending.count
        while insertAt > 0 && sortedDescending[insertAt - 1] < value {
            insertAt -= 1
        }
        sortedDescending.insert(value, at: insertAt)
        if sortedDescending.count > maxCount {
            sortedDescending.removeLast()
        }
    }

    // WHY: Prepare the directory once to amortize file-presenter messaging. Preparation alone
    // does not grant access to children. Coordinate each actual read on the same coordinator.
    private func readHistory<Row: Decodable>(in directory: URL, including include: (Row) -> Bool) throws -> [Row] {
        let files = try listJSONFiles(in: directory)
        return try readHistory(in: directory, files: files, including: include)
    }

    private func readHistory<Row: Decodable>(
        in directory: URL,
        files: [URL],
        including include: (Row) -> Bool
    ) throws -> [Row] {
        guard !files.isEmpty else { return [] }
        let coordinator = NSFileCoordinator()
        let decoder = BulkheadHealthCodec.makeDecoder()
        var coordinatorError: NSError?
        var readError: Error?
        var rows: [Row] = []
        coordinator.prepare(forReadingItemsAt: [directory], options: [], writingItemsAt: [], options: [],
                            error: &coordinatorError) { finish in
            defer { finish() }
            do {
                for file in files {
                    guard let data = try readData(from: file, coordinator: coordinator),
                          let row = try? decoder.decode(Row.self, from: data), include(row) else { continue }
                    rows.append(row)
                }
            } catch {
                readError = error
            }
        }
        if let coordinatorError { throw ContainerStoreError.coordinationFailed(coordinatorError.localizedDescription) }
        if let readError { throw readError }
        return rows
    }

    func readData(from fileURL: URL, coordinator: NSFileCoordinator = NSFileCoordinator()) throws -> Data? {
        if !fileManager.fileExists(atPath: fileURL.path) {
            let stubURL = Self.placeholderURL(for: fileURL)
            if fileManager.fileExists(atPath: stubURL.path) {
                // Kick off asynchronous iCloud hydration without blocking offline callers;
                // calendarData() surfaces an explicit download-pending conflict if still evicted.
                do { try fileManager.startDownloadingUbiquitousItem(at: stubURL) }
                catch { try? fileManager.startDownloadingUbiquitousItem(at: fileURL) }
            }
            guard fileManager.fileExists(atPath: fileURL.path) else { return nil }
        }
        onCoordinatedRead?(fileURL)
        var coordinatorError: NSError?
        var readError: Error?
        var result: Data?
        coordinator.coordinate(readingItemAt: fileURL, options: [], error: &coordinatorError) { coordinatedURL in
            do {
                result = try Data(contentsOf: coordinatedURL)
            } catch {
                readError = error
            }
        }
        if let coordinatorError { throw ContainerStoreError.coordinationFailed(coordinatorError.localizedDescription) }
        if let readError { throw readError }
        return result
    }
}

// MARK: - Device-Local Query Anchor Persistence

/// Persists opaque anchor blobs per sample type locally on device (never synced to iCloud).
/// INVARIANT: Files use `.completeFileProtectionUntilFirstUserAuthentication` on iOS so background
/// HealthKit observer wakes can always load/save anchors after first device unlock.
public protocol AnchorStore: Sendable {
    func loadAnchorData(forKey key: String) throws -> Data?
    func saveAnchorData(_ data: Data, forKey key: String) throws
    func clearAnchor(forKey key: String) throws
}

public final class FileAnchorStore: AnchorStore, @unchecked Sendable {
    private let directoryURL: URL
    private let fileManager: FileManager

    public init(directoryURL: URL, fileManager: FileManager = .default) {
        self.directoryURL = directoryURL
        self.fileManager = fileManager
    }

    public func loadAnchorData(forKey key: String) throws -> Data? {
        let url = fileURL(forKey: key)
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url)
    }

    public func saveAnchorData(_ data: Data, forKey key: String) throws {
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let url = fileURL(forKey: key)
        #if os(iOS) || os(watchOS)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: [.atomic])
        #endif
    }

    public func clearAnchor(forKey key: String) throws {
        let url = fileURL(forKey: key)
        if fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }
    }

    private func fileURL(forKey key: String) -> URL {
        let safe = key.replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "_", options: .regularExpression)
        return directoryURL.appendingPathComponent("\(safe).anchor")
    }
}

public final class InMemoryAnchorStore: AnchorStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Data] = [:]

    public init() {}

    public func loadAnchorData(forKey key: String) throws -> Data? {
        lock.withLock { storage[key] }
    }

    public func saveAnchorData(_ data: Data, forKey key: String) throws {
        lock.withLock { storage[key] = data }
    }

    public func clearAnchor(forKey key: String) throws {
        lock.withLock { _ = storage.removeValue(forKey: key) }
    }
}

#if canImport(HealthKit)
public extension AnchorStore {
    func loadQueryAnchor(forKey key: String) throws -> HKQueryAnchor? {
        guard let data = try loadAnchorData(forKey: key) else { return nil }
        return try NSKeyedUnarchiver.unarchivedObject(ofClass: HKQueryAnchor.self, from: data)
    }

    func saveQueryAnchor(_ anchor: HKQueryAnchor, forKey key: String) throws {
        let data = try NSKeyedArchiver.archivedData(withRootObject: anchor, requiringSecureCoding: true)
        try saveAnchorData(data, forKey: key)
    }
}
#endif
