import BulkheadUI
import SwiftUI
import WidgetKit

// MARK: - Circular lock screen widget

struct CircularLockScreenWidget: Widget {
    let kind = "CircularNutritionWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: NutritionProvider()) { entry in
            entry.content { CircularLockScreenView(entry: entry) }
        }
        .configurationDisplayName("Nutrition · Circular")
        .description("Calorie progress ring.")
        .supportedFamilies([.accessoryCircular])
    }
}

struct CircularLockScreenView: View {
    let entry: NutritionEntry

    var body: some View {
        Gauge(value: min(entry.snapshot.calorieProgress, 1)) {
            EmptyView()
        } currentValueLabel: {
            VStack(spacing: 0) {
                Text("\(Int(entry.snapshot.calorieProgress * 100))%")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                Text("kcal")
                    .font(.system(size: 8, design: .rounded))
                    .foregroundStyle(.secondary)
            }
        }
        .gaugeStyle(.accessoryCircular)
        .tint(entry.snapshot.calorieProgress > 1 ? .red : BulkheadPalette.gaugeEmerald)
    }
}

// MARK: - Rectangular lock screen widget

struct RectangularLockScreenWidget: Widget {
    let kind = "RectangularNutritionWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: NutritionProvider()) { entry in
            entry.content { RectangularLockScreenView(entry: entry) }
        }
        .configurationDisplayName("Nutrition · Rectangular")
        .description("P/C/F and calorie totals.")
        .supportedFamilies([.accessoryRectangular])
    }
}

struct RectangularLockScreenView: View {
    let entry: NutritionEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                macroChip("P", entry.snapshot.proteinCurrent, entry.snapshot.proteinTarget)
                macroChip("C", entry.snapshot.carbCurrent, entry.snapshot.carbTarget)
                macroChip("F", entry.snapshot.fatCurrent, entry.snapshot.fatTarget)
            }
            Text("\(Int(entry.snapshot.totalCalories)) / \(Int(entry.snapshot.targetCalories)) kcal")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
    }

    private func macroChip(_ letter: String, _ current: Double, _ target: Double) -> some View {
        Text("\(letter) \(current.widgetString)/\(target.widgetString)")
            .font(.system(size: 10, weight: .medium, design: .rounded))
    }
}

// MARK: - Inline lock screen widget

struct InlineLockScreenWidget: Widget {
    let kind = "InlineNutritionWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: NutritionProvider()) { entry in
            entry.content { InlineLockScreenView(entry: entry) }
        }
        .configurationDisplayName("Nutrition · Inline")
        .description("Compact P/C/F summary.")
        .supportedFamilies([.accessoryInline])
    }
}

struct InlineLockScreenView: View {
    let entry: NutritionEntry

    var body: some View {
        let s = entry.snapshot
        Text("P:\(s.proteinCurrent.widgetString)/\(s.proteinTarget.widgetString)  C:\(s.carbCurrent.widgetString)/\(s.carbTarget.widgetString)  F:\(s.fatCurrent.widgetString)/\(s.fatTarget.widgetString)")
            .font(.system(size: 11, weight: .medium, design: .rounded))
    }
}
