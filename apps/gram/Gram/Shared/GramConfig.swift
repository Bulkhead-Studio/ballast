// GramConfig — Resolve the same local defaults suite from both signed targets.
// INVARIANT: Preserve the original Gram App Group and queue keys across upgrades.
// WHY: Only publish widgets and accept Shortcut writes once the store has opened.

import Foundation

enum GramConfig {
    private static let readyKey = "gram.store.ready.v1"

    static var appGroupID: String {
        Bundle.main.object(forInfoDictionaryKey: "GramAppGroup") as? String ?? ""
    }

    static var sharedDefaults: UserDefaults {
        UserDefaults(suiteName: appGroupID) ?? .standard
    }

    static func storeReady(in defaults: UserDefaults = sharedDefaults) -> Bool {
        defaults.bool(forKey: readyKey)
    }

    static func setStoreReady(_ ready: Bool, in defaults: UserDefaults = sharedDefaults) {
        defaults.set(ready, forKey: readyKey)
    }
}
