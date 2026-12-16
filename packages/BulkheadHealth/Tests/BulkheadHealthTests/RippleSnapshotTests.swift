// RippleSnapshotTests — Synthetic phone, cloud, local Mac folder and in-memory keychain.
// INVARIANT: Only grants broaden the export. Expiry, corrupted data or missing pairing never do.
// WHY: The same read API must work offline without falling back to an old iCloud mirror.

import BulkheadCore
import Foundation
import Testing
@testable import BulkheadHealth

private struct SnapshotFixture {
    let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let keys = InMemoryKeychainStore()
    let pairing = UUID()
    var root: URL { folder.appendingPathComponent("cloud") }
    var destination: URL { folder.appendingPathComponent("mac") }
    var phone: CoordinatedContainerFileStore {
        CoordinatedContainerFileStore(rootURL: root, healthCacheURL: folder.appendingPathComponent("phone"))
    }
    var cache: RippleSnapshotCache { RippleSnapshotCache(directory: destination, keychain: keys) }

    func prepare(_ capabilities: Set<AgentCapability>, enabled: Bool = true) throws {
        var config = BallastConfig(scopes: .init(ballastMCP: true, macHealthBridge: enabled))
        config.features = .bridge
        try phone.saveConfig(config)
        var calendar = TrainingCalendar()
        calendar.ownerID = UUID()
        var active = AgentGrant(agentID: "active", capabilities: capabilities)
        active.bridgePrepared = true
        var expired = AgentGrant(agentID: "expired", capabilities: AgentCapability.bridge, expiresAt: now)
        expired.bridgePrepared = true
        let old = AgentGrant(agentID: "old", capabilities: AgentCapability.bridge)
        calendar.agentGrants = ["active": active, "expired": expired, "old": old]
        try BallastCommandRouter(store: phone).persist(calendar)
        try phone.saveSyncStatus(.init(lastSuccessAt: now))
    }

    func cleanup() { try? FileManager.default.removeItem(at: folder) }
}

@Test func rippleSnapshotUsesOnlyGrantedCategoriesAndLocalStatus() throws {
    let fixture = SnapshotFixture()
    defer { fixture.cleanup() }
    let phone = fixture.phone
    try fixture.prepare([.recoveryRead])
    let workout = WorkoutDeltaRecord(externalUUID: UUID(), activityType: "walking", start: fixture.now,
                                     end: fixture.now, durationSeconds: 60)
    try phone.saveWorkout(workout)
    try phone.saveDailySummary(.init(day: "2026-12-15", sleep: .init(totalHours: 7),
                                    bodyComposition: .init(weightKg: 63), nutrition: .init(proteinGrams: 30)))
    try phone.saveMedicationsSnapshot(.init(medications: [.init(displayName: "Private")]))
    try phone.saveBodyTrends(.analyze(weights: []))

    // A legacy reader must see none of these files, including the timestamp.
    let cloud = CoordinatedContainerFileStore(rootURL: fixture.root)
    #expect(try cloud.loadSyncStatus() == nil)
    #expect(try cloud.loadWorkouts().isEmpty)
    let limited = try RippleSnapshot(data: RippleSnapshot.export(from: phone), now: fixture.now).store(root: fixture.root)
    #expect(try limited.loadDailySummaries().first?.sleep?.totalHours == 7)
    #expect(try limited.loadDailySummaries().first?.bodyComposition == nil)
    #expect(try limited.loadDailySummaries().first?.nutrition == nil)
    #expect(try limited.loadWorkouts().isEmpty)
    #expect(try limited.loadMedicationsSnapshot() == nil)
    #expect(try limited.loadBodyTrends() == nil)

    try fixture.prepare([.medicationsRead, .bodyRead, .nutritionRead])
    let actual = try RippleSnapshot(data: RippleSnapshot.export(from: phone), now: fixture.now).store(root: fixture.root)
    #expect(try actual.loadDailySummaries().first?.sleep == nil)
    #expect(try actual.loadDailySummaries().first?.bodyComposition?.weightKg == 63)
    #expect(try actual.loadDailySummaries().first?.nutrition?.proteinGrams == 30)
    #expect(try actual.loadMedicationsSnapshot()?.medications.first?.displayName == "Private")
    #expect(try actual.loadBodyTrends() != nil)
    #expect(throws: (any Error).self) { try actual.saveWorkout(workout) }
    #expect(throws: (any Error).self) { try actual.saveSyncStatus(.init()) }
    #expect(throws: (any Error).self) { try actual.clearLocalHealthCache() }
    #expect(throws: (any Error).self) { try actual.deleteWorkouts(matchingIDs: [workout.id]) }

    try fixture.prepare([])
    let empty = try RippleSnapshot(data: RippleSnapshot.export(from: phone), now: fixture.now).store(root: fixture.root)
    #expect(try empty.loadSyncStatus()?.lastSuccessAt == fixture.now)
    #expect(try empty.countWorkouts() == 0 && empty.countDailySummaries() == 0)
    try fixture.prepare(AgentCapability.bridge, enabled: false)
    #expect(throws: RippleSnapshotError.unavailable) { try RippleSnapshot.export(from: phone) }
    #expect(throws: RippleSnapshotError.unavailable) { try RippleSnapshot.export(from: cloud) }
}

@Test func rippleSnapshotMatchesLocalHistoryBoundsAndIgnoresOldMirrors() throws {
    let fixture = SnapshotFixture()
    defer { fixture.cleanup() }
    try fixture.prepare([.recoveryRead, .workoutsRead])
    let phone = fixture.phone
    let cloud = CoordinatedContainerFileStore(rootURL: fixture.root)
    for n in 0..<6 {
        let day = "2026-12-1\(n)"
        let time = fixture.now.addingTimeInterval(Double(n - 6) * 7200)
        let id = UUID()
        let workout = WorkoutDeltaRecord(externalUUID: id, activityType: n.isMultiple(of: 2) ? "cycling" : "running",
                                         start: time, end: time.addingTimeInterval(200), durationSeconds: 200)
        try phone.saveWorkout(workout)
        try phone.saveDailySummary(.init(day: day, recovery: .init(hrvSDNNMs: 52)))
    }
    let stale = WorkoutDeltaRecord(externalUUID: UUID(), activityType: "old", start: fixture.now,
                                  end: fixture.now, durationSeconds: 60)
    try cloud.saveWorkout(stale)
    try cloud.saveDailySummary(.init(day: "2026-12-22"))
    try cloud.saveSyncStatus(.init(lastSuccessAt: .distantPast))
    try cloud.saveBodyTrends(.analyze(weights: []))
    try cloud.saveMedicationsSnapshot(.init(medications: [.init(displayName: "Old data")]))
    let result = try RippleSnapshot(data: RippleSnapshot.export(from: phone), now: fixture.now).store(root: fixture.root)
    #expect(try result.countWorkouts() == 6 && result.countDailySummaries() == 6)
    #expect(try result.loadSyncStatus()?.lastSuccessAt == fixture.now)
    let workout = try #require(try phone.loadWorkouts().last)
    #expect(try result.loadWorkout(matchingID: workout.id) == workout)
    #expect(try result.loadDailySummaries(days: 2, throughDay: "2026-12-13").map(\.day) == ["2026-12-13", "2026-12-12"])
    #expect(try result.loadDailySummaries(exactDay: "2026-12-10").count == 1)
    func selected(_ store: CoordinatedContainerFileStore) throws -> [WorkoutDeltaRecord] {
        try store.loadWorkouts(since: fixture.now.addingTimeInterval(-40_000), until: fixture.now.addingTimeInterval(-7200),
                               activityType: " Running ", limit: 1) { $0.durationSeconds > 150 }
    }
    #expect(try selected(result) == selected(phone))
    let empty = RippleSnapshot.emptyStore(root: fixture.root)
    #expect(try empty.loadSyncStatus() == nil)
    #expect(try empty.loadDailySummaries().isEmpty && empty.loadWorkouts().isEmpty)
    for store in [empty, result] {
        #expect(try store.loadWorkout(matchingID: stale.id) == nil)
        #expect(try store.loadMedicationsSnapshot() == nil)
        #expect(try store.loadBodyTrends() == nil)
        #expect(try store.loadDailySummaries(exactDay: "2026-12-22").isEmpty)
        #expect(BallastCommandRouter(store: store).agentGrant(agentID: "active")?.allows(.workoutsRead) == true)
    }
}

@Test func rippleSnapshotFailsClosedForLockedFailedFutureAndSimulatedReads() throws {
    let fixture = SnapshotFixture()
    defer { fixture.cleanup() }
    try fixture.prepare([.workoutsRead])
    let now = fixture.now
    let statuses: [SyncStatusRecord] = [
        .init(), .init(lastSuccessAt: now, wasDatabaseInaccessible: true),
        .init(lastSuccessAt: now, lastError: "unavailable"),
        .init(lastSyncStartedAt: now, lastSuccessAt: now.addingTimeInterval(-1500)),
        .init(lastSuccessAt: now.addingTimeInterval(3600)),
        .init(lastSuccessAt: now.addingTimeInterval(-7 * 86_400)),
        .init(lastSuccessAt: now, deviceName: "Sample Dataset")
    ]
    for status in statuses {
        try fixture.phone.saveSyncStatus(status)
        #expect(throws: RippleSnapshotError.self) { try RippleSnapshot.export(from: fixture.phone) }
    }
}

@Test func rippleSnapshotCachePersistsOnlyCiphertextExpiresAndRotatesOnRePair() throws {
    let fixture = SnapshotFixture()
    defer { fixture.cleanup() }
    try fixture.prepare([.medicationsRead])
    let marker = "Synthetic-medicine-unique"
    try fixture.phone.saveMedicationsSnapshot(.init(medications: [.init(displayName: marker)]))
    let current = try RippleSnapshot.export(from: fixture.phone)
    let now = fixture.now
    let other = UUID()
    let first = fixture.cache
    let id = fixture.pairing
    _ = try first.receive(current, pairing: id, now: now)
    let folder = fixture.destination
    #expect(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    let items = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    #expect(items.count == 1)
    let path = try #require(items.first)
    let ciphertext = try Data(contentsOf: path)
    #expect(ciphertext.range(of: Data(marker.utf8)) == nil)
    #expect(try fixture.cache.lastSuccess(pairing: id) == now)
    #expect(try fixture.cache.lastSuccess(pairing: other) == nil)
    try FileManager.default.removeItem(at: path)
    #expect(try fixture.cache.lastSuccess(pairing: id) == nil)
    try ciphertext.write(to: path)
    #expect(try fixture.cache.load(pairing: other) == nil)
    #expect(throws: RippleSnapshotError.wrongPairing) { try first.receive(current, pairing: other) }
    try fixture.phone.saveSyncStatus(.init(lastSuccessAt: now.addingTimeInterval(-10)))
    let old = try RippleSnapshot.export(from: fixture.phone)
    #expect(throws: RippleSnapshotError.stale) { try first.receive(old, pairing: id) }
    #expect(throws: (any Error).self) { try first.receive(Data("bad".utf8), pairing: id) }
    let actual = try #require(try fixture.cache.load(pairing: id, now: now.addingTimeInterval(86_400)))
    let records = try actual.store(root: fixture.root).loadMedicationsSnapshot()
    #expect(records?.medications.first?.displayName == marker)

    var altered = ciphertext
    altered[0] ^= 1
    try altered.write(to: path)
    #expect(throws: (any Error).self) { try fixture.cache.load(pairing: id) }
    _ = try first.receive(current, pairing: id)
    let week = now.addingTimeInterval(7 * 86_400)
    #expect(try fixture.cache.lastSuccess(pairing: id, now: week) == nil)
    #expect(try fixture.cache.load(pairing: id, now: week) == nil)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    #expect(throws: RippleSnapshotError.stale) { try first.receive(current, pairing: id, now: week) }
    _ = try first.receive(current, pairing: other)
    try first.clear()
    try first.clear()
    #expect(try fixture.cache.load(pairing: other) == nil)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
}

@Test func rippleSnapshotMigratesLegacyStatusWithoutReplacingNewerLocalData() throws {
    let fixture = SnapshotFixture()
    defer { fixture.cleanup() }
    let cloud = CoordinatedContainerFileStore(rootURL: fixture.root)
    let phone = fixture.phone
    try phone.saveDailySummary(.init(day: "2026-12-12"))
    try cloud.saveSyncStatus(.init(lastSuccessAt: fixture.now))
    try phone.migrateLegacyHealthCacheIfNeeded()
    #expect(try phone.loadSyncStatus()?.lastSuccessAt == fixture.now)
    #expect(try cloud.loadSyncStatus() == nil)
    try cloud.saveSyncStatus(.init(lastSuccessAt: fixture.now.addingTimeInterval(-86_400)))
    try phone.migrateLegacyHealthCacheIfNeeded()
    #expect(try phone.loadSyncStatus()?.lastSuccessAt == fixture.now)
    #expect(try cloud.loadSyncStatus() == nil)
    try phone.clearLocalHealthCache()
    #expect(try phone.loadSyncStatus() == nil)
}

@Test func rippleSnapshotDoesNotRestoreAFilteredCategoryFromLateDeliveryOfTheSameRead() throws {
    let fixture = SnapshotFixture()
    defer { fixture.cleanup() }
    try fixture.prepare([.medicationsRead])
    try fixture.phone.saveMedicationsSnapshot(.init(medications: [.init(displayName: "No longer granted")]))
    let first = try RippleSnapshot.export(from: fixture.phone)
    try fixture.prepare([])
    let narrowed = try RippleSnapshot.export(from: fixture.phone)
    let cache = fixture.cache
    _ = try cache.receive(narrowed, pairing: fixture.pairing)
    #expect(throws: RippleSnapshotError.stale) { try cache.receive(first, pairing: fixture.pairing) }
    let current = try #require(try cache.load(pairing: fixture.pairing))
    #expect(try current.store(root: fixture.root).loadMedicationsSnapshot() == nil)
}
