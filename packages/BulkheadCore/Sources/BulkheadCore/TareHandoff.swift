// TareHandoff — One local transfer from Ballast’s sandbox back to Tare.
// INVARIANT: No authorizations, Health writes, deletion rights or secrets cross apps.
// WHY: The food App Group must never become a channel for body measurements.
import Foundation

public enum TareHandoff {
    private static let account = "scale.v1"
    private static let exported = "ballast.tare.exported.v1"
    private static let suffixes = [
        "scaleUUID.v1", "scaleMAC.v1", "driverID.v2",
        "lastSaveEpoch.v1", "lastSaveWeightKg.v1", "lastSaveImpedanceOhm.v1",
        "pendingTargetFat.v2", "profile.v2", "lastImpedanceOhm.v2", "lastImpedanceWeightKg.v2",
        "lastRSSIDbm.v1", "cachedExternalFat.v2", "guardSettings.v1", "heldWeighIns.v1",
        "baselineHistory.v1", "trendOutlierSettings.v1", "weightGoal.v1"
    ]

    private static func sharedStore() throws -> SecurityKeychainStore {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "TareHandoffGroup") as? String,
              !group.contains("$"), group.hasSuffix(".tare-handoff") else {
            throw CocoaError(.fileWriteNoPermission)
        }
        return SecurityKeychainStore(service: "studio.bulkhead.tare.handoff", accessGroup: group)
    }

    public static func exportIfNeeded() throws {
        try export(defaults: .standard, store: sharedStore())
    }

    static func export(defaults: UserDefaults, store: any KeychainStore) throws {
        guard !defaults.bool(forKey: exported) else { return }
        var snapshot: [String: Any] = [:]
        for suffix in suffixes {
            snapshot["tare." + suffix] = defaults.object(forKey: "ballast.scale." + suffix)
        }
        guard !snapshot.isEmpty else { return }
        let data = try PropertyListSerialization.data(fromPropertyList: snapshot, format: .binary, options: 0)
        try store.setData(data, forAccount: account)
        defaults.set(true, forKey: exported)
    }

    public static func read() throws -> [String: Any]? {
        try read(from: sharedStore())
    }

    static func read(from store: any KeychainStore) throws -> [String: Any]? {
        guard let data = try store.data(forAccount: account) else { return nil }
        guard let snapshot = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              Set(snapshot.keys).isSubset(of: Set(suffixes.map { "tare." + $0 })) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return snapshot
    }

    public static func acknowledge() throws {
        try sharedStore().delete(account: account)
    }
}
