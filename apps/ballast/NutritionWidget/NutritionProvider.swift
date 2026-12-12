import Foundation
import WidgetKit

struct NutritionProvider: TimelineProvider {
    func placeholder(in context: Context) -> NutritionEntry {
        NutritionEntry(date: .now, snapshot: NutritionWidgetSnapshot(dateString: Date().isoDateString))
    }

    func getSnapshot(in context: Context, completion: @escaping (NutritionEntry) -> Void) {
        completion(NutritionEntry(date: .now, snapshot: NutritionSharedStore.widgetSnapshot()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NutritionEntry>) -> Void) {
        let entry = NutritionEntry(date: .now, snapshot: NutritionSharedStore.widgetSnapshot())
        // Refresh at midnight so stale counts roll over cleanly; app triggers immediate reloads via WidgetCenter.
        let tomorrow = Calendar.current.startOfDay(
            for: Calendar.current.date(byAdding: .day, value: 1, to: .now) ?? .now
        )
        completion(Timeline(entries: [entry], policy: .after(tomorrow)))
    }
}
