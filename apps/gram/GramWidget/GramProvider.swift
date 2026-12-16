import Foundation
import WidgetKit

struct GramProvider: TimelineProvider {
    func placeholder(in context: Context) -> GramEntry {
        GramEntry(date: .now, snapshot: GramWidgetSnapshot(dateString: Date().isoDateString))
    }

    func getSnapshot(in context: Context, completion: @escaping (GramEntry) -> Void) {
        completion(GramEntry(date: .now, snapshot: GramSharedStore.widgetSnapshot()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<GramEntry>) -> Void) {
        let entry = GramEntry(date: .now, snapshot: GramSharedStore.widgetSnapshot())
        // Refresh at midnight so stale counts roll over cleanly; app triggers immediate reloads via WidgetCenter.
        let tomorrow = Calendar.current.startOfDay(
            for: Calendar.current.date(byAdding: .day, value: 1, to: .now) ?? .now
        )
        completion(Timeline(entries: [entry], policy: .after(tomorrow)))
    }
}
