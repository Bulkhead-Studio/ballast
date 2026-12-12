// NutritionEntry — A disabled feature never puts dietary values in the widget timeline.
// INVARIANT: Use one gate for all home and lock screen families.
// WHY: Old widgets may stay installed after the user changes their feature selection.

import SwiftUI
import WidgetKit

struct NutritionEntry: TimelineEntry {
    let date: Date
    let snapshot: NutritionWidgetSnapshot
    let enabled: Bool

    init(date: Date = .now, snapshot: NutritionWidgetSnapshot?) {
        self.date = date
        self.enabled = snapshot != nil
        self.snapshot = snapshot ?? NutritionWidgetSnapshot()
    }

    @MainActor @ViewBuilder
    func content(@ViewBuilder _ body: () -> some View) -> some View {
        Group {
            if enabled {
                body()
            } else {
                Label("Nutrition off", systemImage: "fork.knife")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .widgetURL(URL(string: "ballast://nutrition"))
        .containerBackground(.fill.tertiary, for: .widget)
    }
}
