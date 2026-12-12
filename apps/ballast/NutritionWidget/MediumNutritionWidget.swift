import AppIntents
import BulkheadUI
import SwiftUI
import WidgetKit

struct MediumNutritionWidget: Widget {
    let kind = "MediumNutritionWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: NutritionProvider()) { entry in
            entry.content { MediumNutritionWidgetView(entry: entry) }
        }
        .configurationDisplayName("Nutrition · Medium")
        .description("Progress rings with interactive +1 buttons.")
        .supportedFamilies([.systemMedium])
    }
}

struct MediumNutritionWidgetView: View {
    let entry: NutritionEntry

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 12) {
                macroColumn("P", .blue, entry.snapshot.proteinCurrent, entry.snapshot.proteinTarget)
                macroColumn("C", BulkheadPalette.marineBrass, entry.snapshot.carbCurrent, entry.snapshot.carbTarget)
                macroColumn("F", BulkheadPalette.gaugeEmerald, entry.snapshot.fatCurrent, entry.snapshot.fatTarget)
            }
            .padding(.leading, 12)

            Spacer()

            VStack(alignment: .trailing, spacing: 8) {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(Int(entry.snapshot.totalCalories)) kcal")
                        .font(.caption.bold().monospacedDigit())
                    Gauge(value: min(entry.snapshot.calorieProgress, 1)) {
                        EmptyView()
                    }
                    .gaugeStyle(.linearCapacity)
                    .tint(entry.snapshot.calorieProgress > 1 ? .red : BulkheadPalette.gaugeEmerald)
                    .frame(width: 84)
                    Text("of \(Int(entry.snapshot.targetCalories))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 8) {
                    widgetButton("+P", color: .blue, category: "protein")
                    widgetButton("+C", color: BulkheadPalette.marineBrass, category: "carb")
                    widgetButton("+F", color: BulkheadPalette.gaugeEmerald, category: "fat")
                }
            }
            .padding(.trailing, 12)
        }
        .padding(.vertical, 12)
    }

    private func macroColumn(_ letter: String, _ color: Color, _ current: Double, _ target: Double) -> some View {
        let progress = target > 0 ? current / target : 0
        return VStack(spacing: 4) {
            ZStack {
                Circle().stroke(color.opacity(0.16), lineWidth: 6)
                Circle()
                    .trim(from: 0, to: min(progress, 1))
                    .stroke(
                        progress > 1 ? Color.red : color,
                        style: StrokeStyle(lineWidth: 6, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))

                Text(letter)
                    .font(.system(size: 14, weight: .heavy, design: .rounded))
                    .foregroundStyle(color)
            }
            .frame(width: 48, height: 48)

            Text(current.widgetString + "/" + target.widgetString)
                .font(.system(size: 9).monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    private func widgetButton(_ label: String, color: Color, category: String) -> some View {
        Button(intent: LogPointIntent(categoryRaw: category)) {
            Text(label)
                .font(.caption.bold())
                .foregroundStyle(color)
                .frame(width: 32, height: 32)
                .background(color.opacity(0.14))
                .clipShape(.circle)
        }
        .buttonStyle(.plain)
    }
}
