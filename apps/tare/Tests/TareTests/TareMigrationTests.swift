// TareMigrationTests — Exercise the standalone defaults and device-only handoff boundary.
// INVARIANT: Failed acknowledgement may retry, but must never restore a discarded or approved reading.
// WHY: Installation order, locked devices and preexisting Tare pairings are normal upgrade cases.

import Foundation
import Testing
@testable import Tare

struct TareMigrationTests {
    private let heldKey = "tare.heldWeighIns.v1"
    private let pairingKey = "tare.scaleUUID.v1"

    private func withStore(_ run: (UserDefaults) throws -> Void) throws {
        let suite = "TareTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try run(defaults)
    }

    private func reading(age: TimeInterval = 0) -> HeldWeighIn {
        HeldWeighIn(date: Date().addingTimeInterval(-age), weightKg: 84, impedanceOhm: 412,
                    baselineKg: 79, deltaKg: 5, thresholdKg: 3, capturedInBackground: true)
    }

    @Test @MainActor func lateHandoffRestoresPairingAndReviewQueueWithoutHealthWrites() throws {
        try withStore { defaults in
            let scale = UUID().uuidString
            let item = reading()
            let goal = WeightGoal(isEnabled: true, targetWeightKg: 75, startDate: .now)
            let payload: [String: Any] = [
                pairingKey: scale, "tare.driverID.v2": "qn",
                heldKey: try JSONEncoder().encode([item]), "tare.weightGoal.v1": try JSONEncoder().encode(goal)
            ]
            var acknowledged = false
            let absent = try TareMigration.consume(defaults: defaults, read: { nil }, acknowledge: { acknowledged = true })
            #expect(!absent && !acknowledged)
            let imported = try TareMigration.consume(defaults: defaults, read: { payload }, acknowledge: { acknowledged = true })
            #expect(imported && acknowledged)
            #expect(defaults.bool(forKey: TareMigration.reviewPairing))
            let engine = ScaleEngine(defaults: defaults)
            defer { engine.stop() }
            #expect(engine.isPaired)
            #expect(engine.weightGoal == goal)
            #expect(engine.heldWeighIns == [item])
            #expect(engine.syncCount == 0)
            #expect(defaults.object(forKey: "tare.pendingWrites.v2") == nil)
            #expect(engine.health.loadPendingHealthDeleteUUIDs().isEmpty)
            #expect(engine.health.loadAutoSyncedReceipts().isEmpty)
        }
    }

    @Test @MainActor func replacingEngineInvalidatesOldPairingCallbacks() throws {
        try withStore { defaults in
            let retired = ScaleEngine(defaults: defaults)
            let item = reading()
            let payload = [heldKey: try JSONEncoder().encode([item])]
            #expect(retired.canRestart)
            _ = try TareMigration.consume(defaults: defaults, read: { payload }, acknowledge: {})
            retired.stop()
            let current = ScaleEngine(defaults: defaults)
            defer { current.stop() }
            retired.startPairing()
            #expect(!retired.isActive)
            #expect(retired.phase == .unpaired)
            #expect(current.isActive)
            #expect(current.heldWeighIns == [item])
            #expect(current.health.loadHeldWeighIns() == [item])
        }
    }

    @Test func existingPairAndGoalsWinAndHoldsMergeByID() throws {
        try withStore { defaults in
            let scale = UUID().uuidString
            let current = reading(age: 60), incoming = reading()
            let repo = HealthRepository(defaults: defaults)
            repo.saveHeldWeighIns([current])
            repo.saveWeightGoal(.disabled)
            defaults.set(scale, forKey: pairingKey)
            let payload: [String: Any] = [
                pairingKey: UUID().uuidString, "tare.driverID.v2": "different",
                "tare.weightGoal.v1": try JSONEncoder().encode(WeightGoal(isEnabled: true, targetWeightKg: 70, startDate: .now)),
                heldKey: try JSONEncoder().encode([current, incoming, incoming])
            ]
            _ = try TareMigration.consume(defaults: defaults, read: { payload }, acknowledge: {})
            #expect(defaults.string(forKey: pairingKey) == scale)
            #expect(defaults.string(forKey: "tare.driverID.v2") == nil)
            #expect(repo.loadWeightGoal() == .disabled)
            #expect(repo.loadHeldWeighIns() == [incoming, current])
        }
    }

    @Test func acknowledgementRetryNeverReplaysAResolvedReading() throws {
        try withStore { defaults in
            let payload = [heldKey: try JSONEncoder().encode([reading()])]
            var attempts = 0
            func consume() throws -> Bool {
                try TareMigration.consume(defaults: defaults, read: { payload }) {
                    attempts += 1
                    if attempts == 1 { throw CocoaError(.fileWriteNoPermission) }
                }
            }
            #expect(try consume())
            let repo = HealthRepository(defaults: defaults)
            repo.saveHeldWeighIns([])
            #expect(try !consume())
            #expect(try !consume())
            #expect(attempts == 2)
            #expect(repo.loadHeldWeighIns().isEmpty)
        }
    }

    @Test func corruptOrOverflowedQueueNeverAcknowledgedOrTruncated() throws {
        try withStore { defaults in
            let repo = HealthRepository(defaults: defaults)
            let original = (0..<WeighInGuard.maxHeldWeighInsCount).map { _ in reading() }
            repo.saveHeldWeighIns(original)
            var acknowledged = false
            for data in [Data([0]), try JSONEncoder().encode([reading()])] {
                #expect(throws: (any Error).self) {
                    try TareMigration.consume(defaults: defaults, read: { [heldKey: data] },
                                              acknowledge: { acknowledged = true })
                }
                #expect(!acknowledged)
                #expect(repo.loadHeldWeighIns() == original)
            }
        }
    }

    @Test func freshestDeduplicationSampleWinsAsAUnit() throws {
        try withStore { defaults in
            let epoch = "tare.lastSaveEpoch.v1"
            let weight = "tare.lastSaveWeightKg.v1"
            let impedance = "tare.lastSaveImpedanceOhm.v1"
            defaults.set(100.0, forKey: epoch)
            defaults.set(80.0, forKey: weight)
            defaults.set(421, forKey: impedance)
            let snapshot: [String: Any] = [epoch: 110.0, weight: 81.2]
            _ = try TareMigration.consume(defaults: defaults, read: { snapshot }, acknowledge: {})
            #expect(defaults.double(forKey: epoch) == 110.0)
            #expect(defaults.double(forKey: weight) == 81.2)
            #expect(defaults.object(forKey: impedance) == nil)
        }
    }

    @Test func expiredIncomingHoldsCannotBlockAnUpgrade() throws {
        try withStore { defaults in
            let repo = HealthRepository(defaults: defaults)
            let live = reading()
            repo.saveHeldWeighIns([live])
            let expired = (0..<WeighInGuard.maxHeldWeighInsCount).map { _ in reading(age: 190 * 3600) }
            let snapshot = [heldKey: try JSONEncoder().encode(expired)]
            let imported = try TareMigration.consume(defaults: defaults, read: { snapshot }, acknowledge: {})
            #expect(imported)
            #expect(repo.loadHeldWeighIns() == [live])
        }
    }
}
