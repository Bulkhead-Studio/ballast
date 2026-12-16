import BulkheadUI
import SwiftData
import SwiftUI

/// Portion reference, visual cues, customizable examples, and 1-tap meal logging.
struct GuideSheet: View {
    var onLogMeal: ((MealExample) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var tab: GuideTab = .meals

    enum GuideTab: String, CaseIterable {
        case meals = "Meals"
        case cues = "Cues"
        case examples = "Examples"
        case math = "Math"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Section", selection: $tab) {
                    ForEach(GuideTab.allCases, id: \.self) {
                        Text($0.rawValue).tag($0)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)

                Divider()

                switch tab {
                case .meals:
                    MealsReferenceView(onLog: onLogMeal)
                        .transition(.opacity)
                case .cues:
                    PointGuideVisualCuesContent()
                        .transition(.opacity)
                case .examples:
                    PointExamplesContent()
                        .transition(.opacity)
                case .math:
                    PointGuideReferenceContent()
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.18), value: tab)
            .navigationTitle("Guide")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

struct PointGuideReferenceContent: View {
    var body: some View {
        List {
            Section {
                VStack(spacing: 16) {
                    Text("Count Servings,\nNot Calories")
                        .font(.title3.bold())
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)

                    HStack(spacing: 0) {
                        PointGuideMacroCard(letter: "P", name: "Protein", kcal: 200, color: PointCategory.protein.color)
                        PointGuideMacroCard(letter: "C", name: "Carbs", kcal: 200, color: PointCategory.carb.color)
                        PointGuideMacroCard(letter: "F", name: "Fat", kcal: 120, color: PointCategory.fat.color)
                    }

                    Text("1 point = 1 standard macro serving. Synced cleanly as grams & kcal to Apple Health.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.vertical, 10)
            }
            .listRowBackground(BulkheadPalette.gaugeEmerald.opacity(0.08))

            Section("Point Values") {
                ForEach(PointCategory.allCases) { category in
                    HStack {
                        Image(systemName: category.systemImage)
                            .foregroundStyle(category.color)
                            .frame(width: 24)
                        Text(category.displayName)
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("\(Int(category.caloriesPerPoint)) kcal")
                                .font(.subheadline.bold().monospacedDigit())
                            Text(category.equivalentDescription)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}

struct PointGuideVisualCuesContent: View {
    @Query private var goalsArray: [UserGoals]

    private var useImperial: Bool { goalsArray.first?.useImperialUnits ?? false }

    private func w(_ grams: Int) -> String {
        guard useImperial else { return "~\(grams)g" }
        let ounces = Double(grams) * 0.035274
        return "~\(Int(ounces.rounded()))oz"
    }

    var body: some View {
        List {
            Section("Hand & Portion Cues") {
                PointGuideCueRow(emoji: "🍗", title: "1 Protein", detail: "Palm-sized lean meat or fish (\(w(150)) cooked).")
                PointGuideCueRow(emoji: "🍚", title: "1 Carb", detail: "Fist of cooked rice or pasta (\(w(200)) cooked).")
                PointGuideCueRow(emoji: "🫒", title: "1 Fat", detail: "1 tbsp olive oil, \(w(28)) almonds, or 1/2 avocado.")
                PointGuideCueRow(emoji: "✌️", title: "1/2 Protein", detail: "2 eggs or a small tin of tuna (\(w(85)) drained).")
                PointGuideCueRow(emoji: "🥛", title: "3/4 Protein", detail: "Skyr, protein yogurt, or whey scoop.")
                PointGuideCueRow(emoji: "🍞", title: "1/2 Carb", detail: "1 slice bread or 1 medium banana.")
            }

            Section("Rules of Thumb") {
                PointGuideTipRow(systemImage: "scope", color: PointCategory.protein.color, title: "Round loosely", detail: "Nearest 0.5 is plenty. Consistency beats weighing.")
                PointGuideTipRow(systemImage: "p.circle.fill", color: PointCategory.protein.color, title: "Protein can run high", detail: "Hit the floor; going over is never penalized.")
                PointGuideTipRow(systemImage: "chart.bar.fill", color: PointCategory.carb.color, title: "Carbs & fat trade", detail: "Total kcal budget is the hard constraint.")
                PointGuideTipRow(systemImage: "wineglass.fill", color: PointCategory.alcohol.color, title: "Count extras", detail: "Alcohol and cheat points draw from the same pool.")
            }
        }
    }
}

private struct PointGuideMacroCard: View {
    let letter: String
    let name: String
    let kcal: Int
    let color: Color

    var body: some View {
        VStack(spacing: 6) {
            Text(letter)
                .font(.title3.bold())
                .foregroundStyle(color)
                .frame(width: 44, height: 44)
                .background(color.opacity(0.15), in: .circle)

            Text(name)
                .font(.caption.bold())
                .foregroundStyle(color)

            Text("\(kcal) kcal")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct PointGuideCueRow: View {
    let emoji: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(emoji)
                .font(.title3)
                .frame(width: 38, height: 38)
                .background(BulkheadPalette.hullSteel.opacity(0.12), in: .rect(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.bold())
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 2)
    }
}

private struct PointGuideTipRow: View {
    let systemImage: String
    let color: Color
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemImage)
                .foregroundStyle(color)
                .frame(width: 38, height: 38)
                .background(color.opacity(0.12), in: .rect(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.bold())
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 2)
    }
}
