// HeroTelemetryDial — Nutrition’s nutrition adapter over BulkheadUI's shared Liquid Glass telemetry dial & linear meter.
// INVARIANT: Maps P/C/F to distinct BulkheadRingPalette presets and keeps the calorie hub neutral so zero colors collide.
// WHY: Keeps Nutrition domain-only while sharing the 120Hz Activity-style ring & Liquid Glass telemetry substrate across Bulkhead Studio.

import BulkheadUI
import SwiftUI

extension PointCategory {
    /// Distinct, high-luminance BulkheadUI ring ramp for each nutrition macro category.
    func ringPalette(for colorScheme: ColorScheme) -> BulkheadRingPalette {
        switch self {
        case .protein: .cobalt(for: colorScheme)
        case .carb: .marineBrass(for: colorScheme)
        case .fat: .gaugeEmerald(for: colorScheme)
        case .alcohol, .cheat: .signalCoral(for: colorScheme)
        }
    }
}

struct HeroTelemetryDial: View {
    struct MacroRingMetric: Identifiable {
        let category: PointCategory
        let current: Double
        let target: Double

        var id: PointCategory { category }
        var progress: Double { target > 0 ? current / target : 0 }
        var grams: Double { current * (category.gramsPerPoint ?? 0) }
        var targetGrams: Double { target * (category.gramsPerPoint ?? 0) }
    }

    let currentCalories: Double
    let targetCalories: Double
    let metrics: [MacroRingMetric]
    let statusTint: Color

    @Environment(\.colorScheme) private var colorScheme
    @State private var showRemaining = false
    @State private var toggleTick = 0

    private var calorieProgress: Double {
        targetCalories > 0 ? currentCalories / targetCalories : 0
    }

    private var remainingCalories: Double {
        targetCalories - currentCalories
    }

    private var isOverBudget: Bool {
        targetCalories > 0 && currentCalories > targetCalories
    }

    private var isFarOverBudget: Bool {
        targetCalories > 0 && currentCalories > targetCalories * 1.10
    }

    private var primaryNumber: Double {
        showRemaining ? abs(remainingCalories) : currentCalories
    }

    private var primaryCaption: String {
        if showRemaining {
            return remainingCalories >= 0 ? "kcal left" : "kcal over"
        }
        return "of \(Int(targetCalories.rounded()).formatted(.number)) kcal"
    }

    private var ringSpecs: [BulkheadRingSpec] {
        metrics.prefix(3).map { metric in
            BulkheadRingSpec(
                id: metric.category.rawValue,
                progress: metric.progress,
                glyph: metric.category.letter,
                palette: metric.category.ringPalette(for: colorScheme)
            )
        }
    }

    /// Neutral machined platinum when on/under budget so Calories never collides with P (blue), C (brass), or F (emerald).
    private var calorieAccentTint: Color {
        if isOverBudget {
            return PointCategory.cheat.color
        }
        return colorScheme == .dark
            ? Color.white.opacity(0.88)
            : Color(red: 0.16, green: 0.21, blue: 0.28)
    }

    private var caloriePillForeground: Color {
        if isOverBudget {
            return PointCategory.cheat.color
        }
        return colorScheme == .dark
            ? Color.white.opacity(0.76)
            : Color(red: 0.20, green: 0.25, blue: 0.32)
    }

    private var caloriePillBackground: Color {
        if isOverBudget {
            return PointCategory.cheat.color.opacity(colorScheme == .dark ? 0.18 : 0.13)
        }
        return Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.08)
    }

    var body: some View {
        Button {
            toggleTick += 1
            withAnimation(.spring(duration: 0.32, bounce: 0.2)) {
                showRemaining.toggle()
            }
        } label: {
            BulkheadTelemetryDial(rings: ringSpecs, shellTint: statusTint) {
                VStack(spacing: 2) {
                    Text(primaryNumber, format: .number.precision(.fractionLength(0)))
                        .font(.system(size: 36, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: primaryNumber))
                        .foregroundStyle(
                            (showRemaining && remainingCalories < 0) || isFarOverBudget
                                ? PointCategory.cheat.color
                                : .primary
                        )
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)

                    Text(primaryCaption)
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)

                    BulkheadLinearMeter(
                        progress: calorieProgress,
                        fillColor: calorieAccentTint,
                        trackColor: Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10)
                    )
                    .frame(width: 82, height: 4.5)
                    .padding(.top, 6)

                    Text(showRemaining ? "REMAINING" : "CONSUMED")
                        .font(.system(size: 8.5, weight: .bold, design: .rounded))
                        .tracking(0.85)
                        .foregroundStyle(caloriePillForeground)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(caloriePillBackground, in: .capsule)
                        .padding(.top, 5)
                }
                .frame(width: 132)
            }
        }
        .buttonStyle(.plain)
        .animation(.spring(duration: 0.42, bounce: 0.22), value: currentCalories)
        .sensoryFeedback(.selection, trigger: toggleTick)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(Int(currentCalories.rounded())) of \(Int(targetCalories.rounded())) kilocalories")
        .accessibilityHint("Tap to switch between consumed and remaining calories.")
    }
}
