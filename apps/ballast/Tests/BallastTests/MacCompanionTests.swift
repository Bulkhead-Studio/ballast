// MacCompanionTests — Exercise transfer gates with temporary stores and a synthetic peer.
// INVARIANT: No local or deferred read can acknowledge another Mac's request.
// WHY: Background deliveries and menu refreshes can race with access changes.
import Foundation
import Testing
import BulkheadHealth
@testable import Ballast

private struct TestMac {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let id = UUID(), owner = UUID()
    let success = Date(timeIntervalSince1970: floor(Date.now.timeIntervalSince1970))
    var root: URL { directory.appending(path: "shared") }
    var local: URL { directory.appending(path: "phone") }

    func prepare() async throws -> CoordinatedContainerFileStore {
        let store = CoordinatedContainerFileStore(rootURL: root, healthCacheURL: local)
        let router = BallastCommandRouter(store: store)
        _ = try router.updateConfig(.init(ballastMCPScope: true, macHealthBridgeScope: true, features: .bridge))
        let processor = WorkoutInboxProcessor(store: store, scheduler: LiveWorkoutKitScheduler(), deviceID: owner)
        try await processor.adoptUnownedCalendar()
        try store.saveSyncStatus(.init(lastSuccessAt: success))
        return store
    }
}

@Test func pairingRequiresAnOwnerAndDoesNotIssueAgentGrants() async throws {
    let mac = TestMac()
    defer { try? FileManager.default.removeItem(at: mac.directory) }
    let store = try await mac.prepare()
    let calendar = try BallastCommandRouter(store: store).trainingCalendar()
    #expect(calendar.ownerID == mac.owner)
    #expect(calendar.agentGrants?.isEmpty != false)
    let other = WorkoutInboxProcessor(store: store, scheduler: LiveWorkoutKitScheduler(), deviceID: UUID())
    await #expect(throws: (any Error).self) { try await other.adoptUnownedCalendar() }
    #expect(try BallastCommandRouter(store: store).trainingCalendar() == calendar)
}

@MainActor @Test func macRefreshNeedsAFreshSuccessfulReadAndReceipt() async throws {
    let mac = TestMac()
    defer { try? FileManager.default.removeItem(at: mac.directory) }
    let store = try await mac.prepare()
    let request = try RippleRefresh.request(root: mac.root, pairing: mac.id)
    let peer = MacTransfer(store: store, device: mac.owner, pairing: { _ in .paired(mac.id) }, send: { data, _ in
        #expect(!data.isEmpty)
    })
    let session = MacCompanion(transfer: peer)
    await session.reload()
    #expect(session.paired && session.pending == request)
    #expect(session.publish(.init(lastSuccessAt: mac.success, wasDatabaseInaccessible: true), request: request) == nil)
    #expect(session.publish(.init(lastSuccessAt: mac.success, lastError: "failed"), request: request) == nil)
    #expect(session.publish(.init(), request: request) == nil)
    await session.publish(.init(lastSuccessAt: mac.success.addingTimeInterval(8)), request: request)?.value
    #expect(session.delivered == nil)
    let status = SyncStatusRecord(lastSuccessAt: mac.success)
    await session.publish(status)?.value
    #expect(try RippleRefresh.pending(root: mac.root, pairing: mac.id) == request)
    #expect(session.publish(status, request: request) == nil)
    let fresh = SyncStatusRecord(lastSuccessAt: mac.success.addingTimeInterval(1))
    try store.saveSyncStatus(fresh)
    await session.publish(fresh, request: request)?.value
    #expect(session.delivered == fresh.lastSuccessAt && session.issue == nil)
    #expect(try RippleRefresh.pending(root: mac.root, pairing: mac.id) == nil)
    #expect(session.publish(status) == nil)
    session.pause()
    #expect(!session.paired && session.publish(status) == nil)
}

@Test func accessChangesAndOfflinePeersLeaveTheMacRequestPending() async throws {
    let mac = TestMac()
    defer { try? FileManager.default.removeItem(at: mac.directory) }
    let store = try await mac.prepare()
    let request = try RippleRefresh.request(root: mac.root, pairing: mac.id)
    let offline = MacTransfer(store: store, device: mac.owner, pairing: { _ in .paired(mac.id) },
                              send: { _, _ in throw RippleLinkError.unavailable })
    await #expect(throws: (any Error).self) {
        try await offline.deliver(to: mac.id, success: mac.success, request: request)
    }
    let revoked = MacTransfer(store: store, device: mac.owner, pairing: { _ in .paired(mac.id) }, send: { _, _ in
        _ = try BallastCommandRouter(store: store).updateConfig(.init(ballastMCPScope: false))
    })
    await #expect(throws: (any Error).self) {
        try await revoked.deliver(to: mac.id, success: mac.success, request: request)
    }
    #expect(try RippleRefresh.pending(root: mac.root, pairing: mac.id) == request)
}

@Test func upgradeRetiresTheHealthMirrorWithoutDeletingPermissions() async throws {
    let mac = TestMac()
    defer { try? FileManager.default.removeItem(at: mac.directory) }
    let old = CoordinatedContainerFileStore(rootURL: mac.root)
    try old.saveDailySummary(.init(day: "2026-11-29"))
    try old.saveSyncStatus(.init(lastSuccessAt: mac.success))
    let config = try BallastCommandRouter(store: old).updateConfig(.init(ballastMCPScope: true, macHealthBridgeScope: true))
    let store = CoordinatedContainerFileStore(rootURL: mac.root, healthCacheURL: mac.local)
    try store.migrateLegacyHealthCacheIfNeeded()
    try store.migrateLegacyHealthCacheIfNeeded()
    #expect(try store.loadDailySummaries().map(\.day) == ["2026-11-29"])
    #expect(try store.loadSyncStatus()?.lastSuccessAt == mac.success)
    #expect(try old.loadDailySummaries().isEmpty)
    #expect(try old.loadSyncStatus() == nil)
    #expect(try old.loadConfig() == config)
}

@MainActor @Test func cancelledWakePreservesThePendingRequestForTheNextWake() async throws {
    let mac = TestMac()
    defer { try? FileManager.default.removeItem(at: mac.directory) }
    let store = try await mac.prepare()
    let request = try RippleRefresh.request(root: mac.root, pairing: mac.id)
    let peer = MacTransfer(store: store, device: mac.owner, pairing: { _ in .paired(mac.id) },
                           send: { _, _ in try Task.checkCancellation() })
    let session = MacCompanion(transfer: peer)
    await session.reload()
    let status = SyncStatusRecord(lastSuccessAt: mac.success)
    let task = try #require(session.publish(status, request: request))
    #expect(!session.needsRefresh)
    task.cancel()
    await task.value
    #expect(session.needsRefresh)
    #expect(!session.isSending && session.delivered == nil)
    #expect(try RippleRefresh.pending(root: mac.root, pairing: mac.id) == request)
    await session.publish(status, request: request)?.value
    #expect(try RippleRefresh.pending(root: mac.root, pairing: mac.id) == nil)
}

@MainActor @Test func newMacRequestWakesTheForegroundPresenter() async throws {
    let mac = TestMac()
    defer { try? FileManager.default.removeItem(at: mac.directory) }
    let store = try await mac.prepare()
    let session = MacCompanion(transfer: MacTransfer(store: store, device: mac.owner, pairing: { _ in .paired(mac.id) }))
    let changes = AsyncStream.makeStream(of: UUID.self)
    session.observe {
        await session.reload()
        if let pending = session.pending { changes.continuation.yield(pending) }
    }
    let timeout = Task {
        try await Task.sleep(for: .seconds(5))
        changes.continuation.finish()
    }
    defer { session.stopObserving(); timeout.cancel(); changes.continuation.finish() }
    let request = try await Task.detached { try RippleRefresh.request(root: mac.root, pairing: mac.id) }.value
    var events = changes.stream.makeAsyncIterator()
    let event = await events.next()
    #expect(event == request)
}
