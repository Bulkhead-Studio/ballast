// NutritionConfig — Share the nutrition feature switch between the app and its extension.
// INVARIANT: The original App Group identifier and queue keys keep upgrade data available.
// WHY: Missing settings deny access to shortcuts and widgets until the user opts in.

import BulkheadCore
import Foundation

enum NutritionConfig {
    private static let enabledKey = "ballast.nutrition.enabled"

    static var appGroupID: String {
        Bundle.main.object(forInfoDictionaryKey: "NutritionAppGroup") as? String ?? ""
    }

    static var iCloudContainerID: String {
        (Bundle.main.object(forInfoDictionaryKey: "NutritionICloudContainer") as? String)
            ?? BulkheadContainerLayout.ubiquityContainerIdentifier(vessel: .ballast)
    }

    static var sharedDefaults: UserDefaults {
        UserDefaults(suiteName: appGroupID) ?? .standard
    }

    static func isEnabled(in defaults: UserDefaults = sharedDefaults) -> Bool {
        defaults.bool(forKey: enabledKey)
    }

    static func setEnabled(_ enabled: Bool, in defaults: UserDefaults = sharedDefaults) {
        defaults.set(enabled, forKey: enabledKey)
    }
}
