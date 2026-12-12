import BulkheadUI
import SwiftUI
import WidgetKit

struct SmallNutritionWidget: Widget {
    let kind = "SmallNutritionWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: NutritionProvider()) { entry in
            entry.content { SmallNutritionWidgetView(entry: entry) }
        }
        .configurationDisplayName("Nutrition · Small")
        .description("Three macro progress rings at a glance.")
        .supportedFamilies([.systemSmall])
    }
}

struct SmallNutritionWidgetView: View {
    let entry: NutritionEntry

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                miniRing("P", progress: entry.snapshot.progress(for: "P"), color: .blue, current: entry.snapshot.proteinCurrent)
                miniRing("C", progress: entry.snapshot.progress(for: "C"), color: BulkheadPalette.marineBrass, current: entry.snapshot.carbCurrent)
                miniRing("F", progress: entry.snapshot.progress(for: "F"), color: BulkheadPalette.gaugeEmerald, current: entry.snapshot.fatCurrent)
            }

            Text("\(Int(entry.snapshot.totalCalories)) kcal")
                .font(.caption2.bold().monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(8)
    }

    private func miniRing(_ letter: String, progress: Double, color: Color, current: Double) -> some View {
        ZStack {
            Circle().stroke(color.opacity(0.16), lineWidth: 5)
            Circle()
                .trim(from: 0, to: min(progress, 1))
                .stroke(
                    progress > 1 ? Color.red : color,
                    style: StrokeStyle(lineWidth: 5, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))

            VStack(spacing: 0) {
                Text(letter)
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(color)
                Text(current.widgetString)
                    .font(.system(size: 9))
                    .foregroundStyle(.primary)
            }
        }
        .frame(width: 46, height: 46)
    }
}
