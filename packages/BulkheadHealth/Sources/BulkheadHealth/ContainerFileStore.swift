// ContainerFileStore — Coordinated atomic JSON storage for the Bulkhead iCloud Ubiquity Container.
// INVARIANT: All reads and writes go through NSFileCoordinator + atomic replacement so iPhone
// Ballast, Gram, and Mac telegraph-mcp never observe partial writes or clobber concurrent files.
// WHY: Single zero-server persistence seam bridging iOS HealthKit deltas, config, journal, and MCP agents.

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
    case dietaryEntryNotFound(UUID)

    public var errorDescription: String? {
        switch self {
        case .coordinationFailed(let reason): return "File coordination failed: \(reason)"
        case .invalidWorkoutID(let raw): return "Invalid workout UUID: \(raw)"
        case .workoutNotFound(let id): return "Planned workout not found: \(id.uuidString)"
        case .mealNotFound(let id): return "Planned Gram meal not found: \(id.uuidString)"
        case .dietaryEntryNotFound(let id): return "Planned dietary entry not found: \(id.uuidString)"
        }
    }
}

public protocol HealthContainerStore: Sendable {
    var rootURL: URL { get }
    func saveWorkout(_ workout: WorkoutDeltaRecord) throws
    func loadWorkouts(since: Date?, activityType: String?, limit: Int?) throws -> [WorkoutDeltaRecord]
    func saveDailySummary(_ summary: DailyHealthSummary) throws
    func loadDailySummaries(days: Int?, exactDay: String?) throws -> [DailyHealthSummary]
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
    func saveDietaryEntry(_ entry: PlannedDietaryEntry) throws
    func loadDietaryEntries(status: PlannedDietaryEntryStatus?) throws -> [PlannedDietaryEntry]
    func loadDietaryEntry(id: UUID) throws -> PlannedDietaryEntry?
    func deleteDietaryEntry(id: UUID) throws
    func saveConfig(_ config: BallastConfig) throws
    func loadConfig() throws -> BallastConfig?
    func saveJournalEntry(_ entry: JournalEntry) throws
    func loadJournalEntries(days: Int?, exactDay: String?) throws -> [JournalEntry]
    func saveGramSiblingContext(_ context: GramSiblingDailyContext) throws
    func loadGramSiblingContexts(days: Int?, exactDay: String?) throws -> [GramSiblingDailyContext]
    func saveMedicationsSnapshot(_ snapshot: MedicationsSnapshot) throws
    func loadMedicationsSnapshot() throws -> MedicationsSnapshot?
}

public extension HealthContainerStore {
    func saveBodyTrends(_ snapshot: BodyTrendSnapshot) throws {}
    func loadBodyTrends() throws -> BodyTrendSnapshot? { nil }
    func saveMedicationsSnapshot(_ snapshot: MedicationsSnapshot) throws {}
    func loadMedicationsSnapshot() throws -> MedicationsSnapshot? { nil }
}

public final class CoordinatedContainerFileStore: HealthContainerStore, @unchecked Sendable {
    public let rootURL: URL
    private let fileManager: FileManager

    public init(rootURL: URL, fileManager: FileManager = .default) {
        self.rootURL = rootURL
        self.fileManager = fileManager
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

    // MARK: - Workouts

    public func saveWorkout(_ workout: WorkoutDeltaRecord) throws {
        let dir = directoryURL(BulkheadContainerLayout.workoutsDirectory)
        let day = BulkheadHealthCodec.dayString(from: workout.start)
        let fileURL = dir.appendingPathComponent("\(day)_\(workout.externalUUID.uuidString.lowercased()).json")
        try writeJSON(workout, to: fileURL)
    }

    public func loadWorkouts(since: Date? = nil, activityType: String? = nil, limit: Int? = nil) throws -> [WorkoutDeltaRecord] {
        let dir = directoryURL(BulkheadContainerLayout.workoutsDirectory)
        let files = try listJSONFiles(in: dir)
        let decoder = BulkheadHealthCodec.makeDecoder()
        let normalizedActivity = activityType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        var records: [WorkoutDeltaRecord] = []
        records.reserveCapacity(files.count)
        for file in files {
            if let data = try readData(from: file),
               let record = try? decoder.decode(WorkoutDeltaRecord.self, from: data), !Self.isSample(record) {
                if let since, record.start < since { continue }
                if let normalizedActivity, !normalizedActivity.isEmpty,
                   record.activityType.lowercased() != normalizedActivity {
                    continue
                }
                records.append(record)
            }
        }

        records.sort { $0.start > $1.start }
        if let limit, limit > 0, records.count > limit {
            return Array(records.prefix(limit))
        }
        return records
    }

    // MARK: - Daily Summaries

    public func saveDailySummary(_ summary: DailyHealthSummary) throws {
        let dir = directoryURL(BulkheadContainerLayout.dailyMetricsDirectory)
        let fileURL = dir.appendingPathComponent("\(summary.day).json")
        try writeJSON(summary, to: fileURL)
    }

    public func loadDailySummaries(days: Int? = nil, exactDay: String? = nil) throws -> [DailyHealthSummary] {
        try loadDays(in: BulkheadContainerLayout.dailyMetricsDirectory, days: days, exactDay: exactDay, excluding: Self.isSample)
    }

    private func loadDays<Row: Decodable & Identifiable>(
        in directory: String, days: Int?, exactDay: String?, excluding isSample: (Row) -> Bool
    ) throws -> [Row] where Row.ID == String {
        let dir = directoryURL(directory)
        let decoder = BulkheadHealthCodec.makeDecoder()
        if let exactDay, !exactDay.isEmpty {
            guard let data = try readData(from: dir.appendingPathComponent("\(exactDay).json")) else { return [] }
            let row = try decoder.decode(Row.self, from: data)
            return isSample(row) ? [] : [row]
        }

        var rows: [Row] = []
        for file in try listJSONFiles(in: dir) {
            if let data = try readData(from: file),
               let row = try? decoder.decode(Row.self, from: data), !isSample(row) {
                rows.append(row)
            }
        }
        rows.sort { $0.id > $1.id }
        return days.flatMap { $0 > 0 ? Array(rows.prefix($0)) : nil } ?? rows
    }

    // MARK: - Derived body trends (separate from daily summaries and webhook payloads)

    private var bodyTrendsFile: URL { directoryURL("derived").appendingPathComponent("body-trends.json") }

    public func saveBodyTrends(_ snapshot: BodyTrendSnapshot) throws {
        try writeJSON(snapshot, to: bodyTrendsFile)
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

    // MARK: - Option B Raw-Macro Dietary Entries Inbox

    public func saveDietaryEntry(_ entry: PlannedDietaryEntry) throws {
        let dir = directoryURL(BulkheadContainerLayout.dietaryEntriesInboxDirectory)
        let fileURL = dir.appendingPathComponent("\(entry.id.uuidString.lowercased()).json")
        try writeJSON(entry, to: fileURL)
    }

    public func loadDietaryEntries(status: PlannedDietaryEntryStatus? = nil) throws -> [PlannedDietaryEntry] {
        let dir = directoryURL(BulkheadContainerLayout.dietaryEntriesInboxDirectory)
        let files = try listJSONFiles(in: dir)
        let decoder = BulkheadHealthCodec.makeDecoder()

        var entries: [PlannedDietaryEntry] = []
        entries.reserveCapacity(files.count)
        for file in files {
            if let data = try readData(from: file),
               let entry = try? decoder.decode(PlannedDietaryEntry.self, from: data) {
                if let status, entry.status != status { continue }
                entries.append(entry)
            }
        }
        entries.sort { lhs, rhs in
            if lhs.dateString != rhs.dateString { return lhs.dateString < rhs.dateString }
            let lDate = lhs.createdAt ?? lhs.updatedAt ?? .distantPast
            let rDate = rhs.createdAt ?? rhs.updatedAt ?? .distantPast
            if lDate != rDate { return lDate < rDate }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        return entries
    }

    public func loadDietaryEntry(id: UUID) throws -> PlannedDietaryEntry? {
        let fileURL = directoryURL(BulkheadContainerLayout.dietaryEntriesInboxDirectory)
            .appendingPathComponent("\(id.uuidString.lowercased()).json")
        guard let data = try readData(from: fileURL) else { return nil }
        return try BulkheadHealthCodec.makeDecoder().decode(PlannedDietaryEntry.self, from: data)
    }

    public func deleteDietaryEntry(id: UUID) throws {
        let fileURL = directoryURL(BulkheadContainerLayout.dietaryEntriesInboxDirectory)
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
        try loadDays(in: BulkheadContainerLayout.journalDirectory, days: days, exactDay: exactDay, excluding: isSample)
    }

    // MARK: - Read-Only Gram Sibling Context

    public func saveGramSiblingContext(_ context: GramSiblingDailyContext) throws {
        let dir = directoryURL(BulkheadContainerLayout.gramContextDirectory)
        let fileURL = dir.appendingPathComponent("\(context.day).json")
        try writeJSON(context, to: fileURL)
    }

    public func loadGramSiblingContexts(days: Int? = nil, exactDay: String? = nil) throws -> [GramSiblingDailyContext] {
        try loadDays(in: BulkheadContainerLayout.gramContextDirectory, days: days, exactDay: exactDay, excluding: isSample)
    }

    // MARK: - Read-Only Medications Snapshot (iOS 26+ Apple Health)

    public func saveMedicationsSnapshot(_ snapshot: MedicationsSnapshot) throws {
        let dir = directoryURL(BulkheadContainerLayout.medicationsDirectory)
        let fileURL = dir.appendingPathComponent(BulkheadContainerLayout.medicationsSnapshotFilename)
        try writeJSON(snapshot, to: fileURL)
    }

    public func loadMedicationsSnapshot() throws -> MedicationsSnapshot? {
        let fileURL = directoryURL(BulkheadContainerLayout.medicationsDirectory)
            .appendingPathComponent(BulkheadContainerLayout.medicationsSnapshotFilename)
        guard let data = try readData(from: fileURL) else { return nil }
        return try BulkheadHealthCodec.makeDecoder().decode(MedicationsSnapshot.self, from: data)
    }

    // MARK: - Coordinated Primitives

    func deleteFile(at fileURL: URL) throws {
        guard fileManager.fileExists(atPath: fileURL.path) else { return }

        var coordinatorError: NSError?
        var deleteError: Error?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(writingItemAt: fileURL, options: .forDeleting, error: &coordinatorError) { coordinatedURL in
            do {
                try fileManager.removeItem(at: coordinatedURL)
            } catch {
                deleteError = error
            }
        }
        if let coordinatorError { throw ContainerStoreError.coordinationFailed(coordinatorError.localizedDescription) }
        if let deleteError { throw deleteError }
    }

    private func directoryURL(_ relativePath: String) -> URL {
        rootURL.appendingPathComponent(relativePath, isDirectory: true)
    }

    func listJSONFiles(in directory: URL) throws -> [URL] {
        guard fileManager.fileExists(atPath: directory.path) else { return [] }
        let items = try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )
        return items.filter { $0.pathExtension.lowercased() == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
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
        let parent = fileURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)

        var coordinatorError: NSError?
        var writeError: Error?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(writingItemAt: fileURL, options: .forReplacing, error: &coordinatorError) { coordinatedURL in
            do {
                if immutable, fileManager.fileExists(atPath: coordinatedURL.path) {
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

    func readData(from fileURL: URL) throws -> Data? {
        guard fileManager.fileExists(atPath: fileURL.path) else { return nil }
        var coordinatorError: NSError?
        var readError: Error?
        var result: Data?
        let coordinator = NSFileCoordinator()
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
