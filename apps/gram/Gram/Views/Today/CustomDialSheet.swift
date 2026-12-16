import BulkheadUI
import SwiftUI

/// Full custom entry with quick presets, fine-tuning sliders, and optional fiber/water logging for Apple Health.
struct CustomDialSheet: View {
    let cheatMealPreset: DayTargets
    let initialFiberGrams: Double
    let initialWaterMilliliters: Double
    let onLog: ([PointCategory: Double], String, Double, Double) -> Void
    var onLogMeal: (() -> Void)?
    var onCheatMeal: (() -> Void)?

    @Environment(\.dismiss) private var dismiss

    @State private var proteinDelta: Double = 0
    @State private var carbDelta: Double = 0
    @State private var fatDelta: Double = 0
    @State private var alcoholDelta: Double = 0
    @State private var cheatDelta: Double = 0
    @State private var fiberGrams: Double
    @State private var waterMilliliters: Double
    @State private var entryLabel = "Custom"
    @State private var hasNamedEntry = false
    @State private var sliderTrigger = 0
    @State private var logTrigger = 0

    init(
        cheatMealPreset: DayTargets,
        initialFiberGrams: Double = 0,
        initialWaterMilliliters: Double = 0,
        onLog: @escaping ([PointCategory: Double], String, Double, Double) -> Void,
        onLogMeal: (() -> Void)? = nil,
        onCheatMeal: (() -> Void)? = nil
    ) {
        self.cheatMealPreset = cheatMealPreset
        self.initialFiberGrams = initialFiberGrams
        self.initialWaterMilliliters = initialWaterMilliliters
        self.onLog = onLog
        self.onLogMeal = onLogMeal
        self.onCheatMeal = onCheatMeal
        _fiberGrams = State(initialValue: initialFiberGrams)
        _waterMilliliters = State(initialValue: initialWaterMilliliters)
    }

    private var previewCalories: Double {
        (snapped(proteinDelta) * 200) +
        (snapped(carbDelta) * 200) +
        (snapped(fatDelta) * 120) +
        (snapped(alcoholDelta) * 200) +
        (snapped(cheatDelta) * 200)
    }

    private var hasPointChanges: Bool {
        snapped(proteinDelta) != 0 ||
        snapped(carbDelta) != 0 ||
        snapped(fatDelta) != 0 ||
        snapped(alcoholDelta) != 0 ||
        snapped(cheatDelta) != 0
    }

    private var hasOptionalHealthChanges: Bool {
        fiberGrams != initialFiberGrams || waterMilliliters != initialWaterMilliliters
    }

    private var hasChanges: Bool {
        hasPointChanges || hasOptionalHealthChanges
    }

    private func snapped(_ value: Double) -> Double {
        (value * 2).rounded() / 2
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    VStack(spacing: 2) {
                        Text(previewCalories, format: .number.precision(.fractionLength(0)))
                            .font(.largeTitle.bold().monospacedDigit())
                            .foregroundStyle(previewCalories == 0 ? .secondary : .primary)
                            .contentTransition(.numericText())
                            .animation(.snappy, value: previewCalories)
                        Text(hasNamedEntry ? "\(entryLabel) · kcal" : "kcal")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            if let onLogMeal {
                                presetChip(
                                    systemImage: "plus.circle.fill",
                                    label: "Log a Meal",
                                    tint: BulkheadPalette.gaugeEmerald
                                ) {
                                    dismiss()
                                    onLogMeal()
                                }
                            }
                            if let onCheatMeal {
                                presetChip(emoji: "🍕", label: "Cheat Meal") {
                                    dismiss()
                                    onCheatMeal()
                                }
                            }
                            presetChip(emoji: "🍷", label: "Alcohol") {
                                applyPreset(alcohol: 1, label: "Alcohol")
                            }
                            presetChip(emoji: "🔥", label: "Small Cheat") {
                                applyPreset(cheat: 1, label: "Small Cheat")
                            }
                        }
                        .padding(.horizontal)
                    }
                    .scrollIndicators(.hidden)

                    Divider()

                    VStack(spacing: 14) {
                        macroSliderRow(.protein, value: $proteinDelta)
                        macroSliderRow(.carb, value: $carbDelta)
                        macroSliderRow(.fat, value: $fatDelta)
                        macroSliderRow(.alcohol, value: $alcoholDelta)
                        macroSliderRow(.cheat, value: $cheatDelta)
                    }
                    .padding(.horizontal)

                    Divider()

                    VStack(alignment: .leading, spacing: 12) {
                        Text("Apple Health Extras (Daily Total)")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)

                        BulkheadVernierDial(
                            title: "Fiber",
                            systemImage: "leaf.fill",
                            value: $fiberGrams,
                            scale: VernierDialScale(range: 0...100, step: 5, majorStride: 2, halfStride: 1),
                            unit: "g",
                            tint: BulkheadPalette.gaugeEmerald,
                            style: .compact
                        )

                        BulkheadVernierDial(
                            title: "Water",
                            systemImage: "drop.fill",
                            value: $waterMilliliters,
                            scale: VernierDialScale(range: 0...6000, step: 250, majorStride: 4, halfStride: 2),
                            unit: "mL",
                            tint: .cyan,
                            style: .compact
                        )
                    }
                    .padding(.horizontal)
                }
                .padding(.bottom, 24)
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    var entries: [PointCategory: Double] = [:]
                    for (cat, delta) in [(PointCategory.protein, proteinDelta),
                                         (.carb, carbDelta),
                                         (.fat, fatDelta),
                                         (.alcohol, alcoholDelta),
                                         (.cheat, cheatDelta)] {
                        let v = snapped(delta)
                        if v != 0 { entries[cat] = v }
                    }
                    logTrigger += 1
                    onLog(entries, entryLabel, fiberGrams, waterMilliliters)
                    dismiss()
                } label: {
                    Text("Log")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.glassProminent)
                .tint(BulkheadPalette.gaugeEmerald)
                .disabled(!hasChanges)
                .padding(.horizontal)
                .padding(.vertical, 12)
            }
            .navigationTitle("Custom Entry")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .sensoryFeedback(.selection, trigger: sliderTrigger)
            .sensoryFeedback(.impact(weight: .medium), trigger: logTrigger)
        }
    }

    private func presetChip(systemImage: String, label: String, tint: Color = .primary, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .foregroundStyle(tint)
                Text(label)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
            }
            .fixedSize()
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(Color(.secondarySystemBackground), in: .capsule)
        }
        .buttonStyle(.plain)
    }

    private func presetChip(emoji: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(emoji)
                Text(label)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
            }
            .fixedSize()
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(Color(.secondarySystemBackground), in: .capsule)
        }
        .buttonStyle(.plain)
    }

    private func macroSliderRow(_ category: PointCategory, value: Binding<Double>) -> some View {
        HStack {
            Image(systemName: category.systemImage)
                .foregroundStyle(category.color)
                .frame(width: 28)

            Text(category.letter)
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                .foregroundStyle(category.color)
                .frame(width: 16)

            Slider(value: value, in: -5.0...5.0, step: 0.5)
                .tint(category.color)
                .onChange(of: value.wrappedValue) {
                    sliderTrigger += 1
                    if !hasNamedEntry {
                        entryLabel = "Custom"
                    } else if !hasPointChanges {
                        hasNamedEntry = false
                        entryLabel = "Custom"
                    }
                }

            Text(snapped(value.wrappedValue).pointString)
                .font(.system(.subheadline, design: .monospaced))
                .foregroundStyle(value.wrappedValue == 0 ? .secondary : .primary)
                .frame(width: 44, alignment: .trailing)
                .contentTransition(.numericText())
                .animation(.snappy, value: value.wrappedValue)
        }
    }

    private func applyPreset(
        p: Double = 0, c: Double = 0, f: Double = 0,
        alcohol: Double = 0, cheat: Double = 0,
        label: String
    ) {
        withAnimation(.snappy) {
            proteinDelta = p
            carbDelta = c
            fatDelta = f
            alcoholDelta = alcohol
            cheatDelta = cheat
        }
        entryLabel = label
        hasNamedEntry = true
        sliderTrigger += 1
    }
}
