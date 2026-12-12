// LogPointIntent — Interactive WidgetKit AppIntent queuing +1 macro taps into NutritionSharedStore.
// INVARIANT: Records both immediate widget snapshot and lossless pending delta for app/HealthKit reconciliation.
// WHY: Keeps widget buttons instant without waking the full app or losing edits before next foreground.

import AppIntents
import WidgetKit

struct LogPointIntent: AppIntent {
    static let title: LocalizedStringResource = "Log a Nutrition Point"
    static let description = IntentDescription("Add one point to a macro category in Ballast.")

    @Parameter(title: "Category")
    var categoryRaw: String  // "protein", "carb", "fat"

    init() {
        self.categoryRaw = "protein"
    }

    init(categoryRaw: String) {
        self.categoryRaw = categoryRaw
    }

    func perform() async throws -> some IntentResult {
        guard NutritionSharedStore.recordWidgetTap(categoryRaw: categoryRaw) != nil else {
            return .result()
        }
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}
