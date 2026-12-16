// RippleSnapshot — A granted, successful Health read for the paired Mac.
// INVARIANT: The iPhone filters before encoding. The Mac checks each caller's current grant again.
// WHY: Calendar requests and permissions can use iCloud while Health records stay on paired devices.

import Foundation

enum RippleSnapshotError: Error {
    case unavailable, invalid, stale, wrongPairing
}

struct RippleRecords: Codable, Sendable {
    let version: Int
    let exportedAt: Date
    let status: SyncStatusRecord?
    let workouts: [WorkoutDeltaRecord]
    let days: [DailyHealthSummary]
    let body: BodyTrendSnapshot?
    let medications: MedicationsSnapshot?

    static let empty = Self(version: 1, exportedAt: .distantPast, status: nil,
                            workouts: [], days: [], body: nil, medications: nil)
}

public struct RippleSnapshot: Sendable {
    public let lastSuccessAt: Date
    private let records: RippleRecords
    var exportedAt: Date { records.exportedAt }
    static let maximumBytes = 32 * 1024 * 1024
    static let lifetime: TimeInterval = 7 * 86_400

    public func store(root: URL) -> CoordinatedContainerFileStore {
        CoordinatedContainerFileStore(rootURL: root, records: records)
    }

    /// Before the first sync and after expiry, keep the calendar available without reading legacy mirrors.
    public static func emptyStore(root: URL) -> CoordinatedContainerFileStore {
        CoordinatedContainerFileStore(rootURL: root, records: .empty)
    }

    private static func success(_ status: SyncStatusRecord?, now: Date) throws -> Date {
        guard let status, let stamp = status.lastSuccessAt, status.lastError == nil,
              !status.wasDatabaseInaccessible, status.deviceName != "Sample Dataset",
              (status.lastSyncStartedAt ?? stamp) <= stamp, (status.lastSyncCompletedAt ?? stamp) <= stamp,
              stamp.timeIntervalSince(now) <= 300 else { throw RippleSnapshotError.invalid }
        guard now.timeIntervalSince(stamp) < lifetime else { throw RippleSnapshotError.stale }
        return stamp
    }

    private static func permissions(_ store: CoordinatedContainerFileStore) throws -> Set<AgentCapability> {
        guard store.hasSeparateHealthCache, let config = try store.loadConfig(),
              config.scopes.ballastMCP, config.scopes.macHealthBridge, config.features == .bridge else {
            throw RippleSnapshotError.unavailable
        }
        let calendar = try BallastCommandRouter(store: store).trainingCalendar()
        var capabilities = Set<AgentCapability>()
        for id in (calendar.agentGrants ?? [:]).keys {
            if let grant = calendar.effectiveAgentGrant(id, config: config) {
                capabilities.formUnion(grant.capabilities)
            }
        }
        return capabilities
    }

    public static func export(from store: CoordinatedContainerFileStore) throws -> Data {
        let permissions = try permissions(store)
        let status = try store.loadSyncStatus()
        let stamp = try success(status, now: .now)
        let scope = AgentGrant(agentID: "ripple", capabilities: permissions)
        let includeDaily = !permissions.isDisjoint(with: [.bodyRead, .nutritionRead, .recoveryRead])
        let records = RippleRecords(
            version: 1, exportedAt: .now,
            status: SyncStatusRecord(
                lastSyncStartedAt: status?.lastSyncStartedAt,
                lastSyncCompletedAt: status?.lastSyncCompletedAt, lastSuccessAt: stamp,
                limitedAccessTruncatedDays: scope.allows(.recoveryRead) ? status?.limitedAccessTruncatedDays : nil
            ),
            workouts: scope.allows(.workoutsRead) ? try store.loadWorkouts() : [],
            days: includeDaily ? try store.loadDailySummaries().map(scope.summary) : [],
            body: scope.allows(.bodyRead) ? try store.loadBodyTrends() : nil,
            medications: scope.allows(.medicationsRead) ? try store.loadMedicationsSnapshot() : nil
        )
        let data = try JSONEncoder().encode(records)
        // A grant can expire while loading a large local history.
        guard data.count <= maximumBytes, try Self.permissions(store) == permissions,
              try store.loadSyncStatus() == status else { throw RippleSnapshotError.unavailable }
        return data
    }

    init(data: Data, now: Date) throws {
        guard data.count <= Self.maximumBytes else { throw RippleSnapshotError.invalid }
        let records = try JSONDecoder().decode(RippleRecords.self, from: data)
        guard records.version == 1, records.exportedAt.timeIntervalSince(now) <= 300,
              !records.workouts.contains(where: CoordinatedContainerFileStore.isSample),
              !records.days.contains(where: CoordinatedContainerFileStore.isSample),
              records.days.allSatisfy({ CoordinatedContainerFileStore.isValidDayString($0.day[...]) }),
              zip(records.days, records.days.dropFirst()).allSatisfy({ $0.day >= $1.day }),
              zip(records.workouts, records.workouts.dropFirst()).allSatisfy({ $0.start >= $1.start }),
              records.body.map({ $0.schemaVersion == BodyTrendSnapshot.currentSchema &&
                  $0.algorithmVersion == BodyTrendSnapshot.currentAlgorithm }) ?? true else {
            throw RippleSnapshotError.invalid
        }
        self.lastSuccessAt = try Self.success(records.status, now: now)
        self.records = records
    }
}
