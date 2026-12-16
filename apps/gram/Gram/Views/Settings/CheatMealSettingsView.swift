import SwiftData
import SwiftUI

#Preview {
    CheatMealSettingsPreview()
        .modelContainer(previewContainer)
}

private struct CheatMealSettingsPreview: View {
    @Query private var goalsArray: [UserGoals]

    var body: some View {
        NavigationStack {
            if let goals = goalsArray.first {
                CheatMealSettingsView(goals: goals)
            }
        }
    }
}

struct CheatMealSettingsView: View {
    @Bindable var goals: UserGoals

    private var presetTargets: DayTargets {
        DayTargets(
            protein: goals.cheatMealProtein,
            carb: goals.cheatMealCarbs,
            fat: goals.cheatMealFat
        )
    }

    var body: some View {
        Form {
            Section {
                CheatMealHeroCard(targets: presetTargets)
            }

            Section {
                CheatMealTargetRow(
                    title: "Protein",
                    value: $goals.cheatMealProtein,
                    tint: PointCategory.protein.color,
                    suffix: "P"
                )
                CheatMealTargetRow(
                    title: "Carbs",
                    value: $goals.cheatMealCarbs,
                    tint: PointCategory.carb.color,
                    suffix: "C"
                )
                CheatMealTargetRow(
                    title: "Fat",
                    value: $goals.cheatMealFat,
                    tint: PointCategory.fat.color,
                    suffix: "F"
                )
            } header: {
                Text("Preset")
            } footer: {
                Text("This preset is used when logging a cheat meal from Today.")
            }

            Section {
                LabeledContent("Per week") {
                    Picker("Per week", selection: $goals.cheatMealsPerWeek) {
                        Text("None").tag(0)
                        Text("1").tag(1)
                        Text("2").tag(2)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                }

                Toggle("Adjust daily target", isOn: $goals.adjustDailyForCheatMeal)
            } header: {
                Text("Weekly Budget")
            } footer: {
                Text("When enabled, normal days are reduced slightly so the weekly average still lands on target.")
            }
        }
        .navigationTitle("Cheat Meal")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct CheatMealHeroCard: View {
    let targets: DayTargets

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Saved Preset")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text("🍕 Cheat Meal")
                    .font(.headline)
            }

            HStack(spacing: 8) {
                CheatMealPresetChip(label: "P", value: targets.protein, color: PointCategory.protein.color)
                CheatMealPresetChip(label: "C", value: targets.carb, color: PointCategory.carb.color)
                CheatMealPresetChip(label: "F", value: targets.fat, color: PointCategory.fat.color)
            }

            Text("~\(targets.estimatedCalories.formatted(.number.precision(.fractionLength(0)))) kcal")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 8)
    }
}

private struct CheatMealTargetRow: View {
    let title: String
    @Binding var value: Double
    let tint: Color
    let suffix: String

    var body: some View {
        HStack {
            Label(title, systemImage: "\(suffix.lowercased()).circle.fill")
                .foregroundStyle(tint)
            Spacer()
            Stepper(value: $value, in: 0...6, step: 0.5) {
                Text("\(value.pointString)\(suffix)")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .fixedSize()
        }
    }
}

private struct CheatMealPresetChip: View {
    let label: String
    let value: Double
    let color: Color

    var body: some View {
        Text("\(value.pointString)\(label)")
            .font(.caption.bold())
            .foregroundStyle(color)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(color.opacity(0.12))
            .clipShape(.capsule)
    }
}
