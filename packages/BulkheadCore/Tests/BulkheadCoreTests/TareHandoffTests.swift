// TareHandoffTests — Verify the split without a real Keychain or a real scale.
// INVARIANT: The phone retains its original settings if an import has to be retried.
// WHY: Reopening Ballast after acknowledgement must not manufacture new holds.
import Foundation
import Testing
@testable import BulkheadCore

@Test func scaleTransferUsesAnAllowlistAndCannotReplay() throws {
    let name = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let store = InMemoryKeychainStore()
    try TareHandoff.export(defaults: defaults, store: store)
    #expect(try TareHandoff.read(from: store) == nil)
    for field in ["pendingHealthDeletes.v1", "autoSyncedReceipts.v1", "pendingWrites.v2", "reviewedHealth", "enabled"] {
        defaults.set(true, forKey: "ballast.scale." + field)
    }
    let held = Data(repeating: 12, count: 3000)
    defaults.set(held, forKey: "ballast.scale.heldWeighIns.v1")
    defaults.set("paired", forKey: "ballast.scale.scaleUUID.v1")
    try TareHandoff.export(defaults: defaults, store: store)
    let snapshot = try #require(try TareHandoff.read(from: store))
    #expect(snapshot.count == 2)
    #expect(snapshot["tare.heldWeighIns.v1"] as? Data == held)
    #expect(snapshot["tare.scaleUUID.v1"] as? String == "paired")
    #expect(defaults.data(forKey: "ballast.scale.heldWeighIns.v1") == held)
    let cleared = InMemoryKeychainStore()
    try TareHandoff.export(defaults: defaults, store: cleared)
    #expect(try TareHandoff.read(from: cleared) == nil)
}
