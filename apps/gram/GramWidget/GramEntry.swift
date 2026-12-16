// GramEntry — Only show totals when Gram can open its store.
// INVARIANT: Use one gate for all home and lock screen families.
// WHY: The store may be locked when the widget is refreshed.

import SwiftUI
import WidgetKit

struct GramEntry: TimelineEntry {
    let date: Date
    let snapshot: GramWidgetSnapshot
    let enabled: Bool

    init(date: Date = .now, snapshot: GramWidgetSnapshot?) {
        self.date = date
        self.enabled = snapshot != nil
        self.snapshot = snapshot ?? GramWidgetSnapshot()
    }

    @MainActor @ViewBuilder
    func content(@ViewBuilder _ body: () -> some View) -> some View {
        Group {
            if enabled {
                body()
            } else {
                Label("Open Gram", systemImage: "fork.knife")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .containerBackground(.fill.tertiary, for: .widget)
    }
}
