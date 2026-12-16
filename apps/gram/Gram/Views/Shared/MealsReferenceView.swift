import BulkheadUI
import SwiftUI

/// Grid of common meal combinations, filterable by meal section.
/// Pass `onLog` to make cards tappable for logging from Today view.
struct MealsReferenceView: View {
    var onLog: ((MealExample) -> Void)?

    @State private var selectedSection: MealSection = .breakfast
    @State private var loggedMealId: UUID?

    enum MealSection: String, CaseIterable {
        case breakfast   = "Breakfast"
        case lunch       = "Lunch & Dinner"
        case postWorkout = "Post-Workout"
        case snacks      = "Snacks"

        var systemImage: String {
            switch self {
            case .breakfast:   "sun.horizon.fill"
            case .lunch:       "fork.knife"
            case .postWorkout: "figure.strengthtraining.traditional"
            case .snacks:      "popcorn.fill"
            }
        }
    }

    private var isLogMode: Bool { onLog != nil }

    private var visibleMeals: [MealExample] {
        allMeals.filter { $0.section == selectedSection }
    }

    private let columns = [GridItem(.flexible()), GridItem(.flexible())]

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(MealSection.allCases, id: \.self) { section in
                        Button(section.rawValue, systemImage: section.systemImage) {
                            selectedSection = section
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(selectedSection == section ? .white : .primary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(
                            selectedSection == section
                                ? BulkheadPalette.gaugeEmerald
                                : Color(.secondarySystemBackground)
                        )
                        .clipShape(Capsule())
                        .buttonStyle(.plain)
                        .animation(.snappy, value: selectedSection)
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 10)
            }

            Divider()

            ScrollView {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(visibleMeals) { meal in
                        MealCard(
                            meal: meal,
                            isLogMode: isLogMode,
                            justLogged: loggedMealId == meal.id
                        ) {
                            guard let onLog else { return }
                            onLog(meal)
                            withAnimation(.snappy) {
                                loggedMealId = meal.id
                            }
                            Task {
                                try? await Task.sleep(for: .seconds(1.2))
                                withAnimation { loggedMealId = nil }
                            }
                        }
                    }
                }
                .padding()
            }
            .animation(.easeInOut(duration: 0.2), value: selectedSection)
        }
    }

    private var allMeals: [MealExample] {[
        MealExample(emoji: "🥣", name: "Oats + Whey",       section: .breakfast,   p: 1,    c: 1,    f: 0.5),
        MealExample(emoji: "🥚", name: "Eggs + Toast",       section: .breakfast,   p: 1,    c: 0.5,  f: 0.5),
        MealExample(emoji: "🥛", name: "Yogurt + Fruit",     section: .breakfast,   p: 0.75, c: 0.5,  f: 0,   note: "Protein yogurt"),
        MealExample(emoji: "🍳", name: "Eggs + Bacon",       section: .breakfast,   p: 1,    c: 0,    f: 1,   note: "Low carb"),
        MealExample(emoji: "🥞", name: "Protein Pancakes",   section: .breakfast,   p: 1,    c: 1,    f: 0.5),
        MealExample(emoji: "🫐", name: "Greek Yogurt Bowl",  section: .breakfast,   p: 0.75, c: 0.5,  f: 0.5),

        MealExample(emoji: "🍗", name: "Chicken + Rice",     section: .lunch,       p: 2,    c: 1.5,  f: 0.5),
        MealExample(emoji: "🐟", name: "Salmon + Veg",       section: .lunch,       p: 1.5,  c: 0.5,  f: 1.5),
        MealExample(emoji: "🥩", name: "85% Beef 150g",      section: .lunch,       p: 1.5,  c: 0,    f: 1.5, note: "Counts P + F"),
        MealExample(emoji: "🥩", name: "Lean Beef + Rice",   section: .lunch,       p: 1.5,  c: 1,    f: 0.5),
        MealExample(emoji: "🥩", name: "Steak + Potato",     section: .lunch,       p: 1.5,  c: 1,    f: 1),
        MealExample(emoji: "🥗", name: "Chicken Salad",      section: .lunch,       p: 1.5,  c: 0.5,  f: 0.5),
        MealExample(emoji: "🍝", name: "Tuna Pasta",         section: .lunch,       p: 1.5,  c: 1.5,  f: 0.5),
        MealExample(emoji: "🫕", name: "Stir Fry + Rice",    section: .lunch,       p: 1.5,  c: 1,    f: 1),

        MealExample(emoji: "🥤", name: "Whey + Banana",      section: .postWorkout, p: 0.75, c: 0.5,  f: 0),
        MealExample(emoji: "🍗", name: "Chicken + Potato",   section: .postWorkout, p: 2,    c: 1,    f: 0.5),
        MealExample(emoji: "🥛", name: "Cottage Cheese",     section: .postWorkout, p: 1,    c: 0,    f: 0,   note: "High protein"),
        MealExample(emoji: "🥜", name: "Rice Cakes + PB",    section: .postWorkout, p: 0.5,  c: 1,    f: 1),
        MealExample(emoji: "🥤", name: "Shake + Oats",       section: .postWorkout, p: 1,    c: 1,    f: 0),

        MealExample(emoji: "🍫", name: "Protein Bar",        section: .snacks,      p: 1,    c: 0.25, f: 0,   note: "~220 kcal"),
        MealExample(emoji: "🥜", name: "Almonds",            section: .snacks,      p: 0,    c: 0,    f: 1,   note: "20 nuts ≈ 1F"),
        MealExample(emoji: "🧀", name: "Cheese + Apple",     section: .snacks,      p: 0.5,  c: 0.5,  f: 0.5),
        MealExample(emoji: "🥛", name: "Protein Yogurt",     section: .snacks,      p: 0.75, c: 0,    f: 0,   note: "~130 kcal"),
        MealExample(emoji: "🍌", name: "Banana + PB",        section: .snacks,      p: 0.25, c: 0.5,  f: 0.5),
    ]}
}

private struct MealCard: View {
    let meal: MealExample
    let isLogMode: Bool
    let justLogged: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(meal.emoji)
                        .font(.title2)
                    Spacer()
                    if isLogMode {
                        Image(systemName: justLogged ? "checkmark.circle.fill" : "plus.circle.fill")
                            .foregroundStyle(justLogged ? BulkheadPalette.gaugeEmerald : .secondary)
                            .font(.title3)
                            .animation(.snappy, value: justLogged)
                    } else {
                        Text("\(meal.kcal) kcal")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Text(meal.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 4) {
                    if meal.p > 0 { macroChip("P", value: meal.p, color: PointCategory.protein.color) }
                    if meal.c > 0 { macroChip("C", value: meal.c, color: PointCategory.carb.color) }
                    if meal.f > 0 { macroChip("F", value: meal.f, color: PointCategory.fat.color) }
                }

                if isLogMode {
                    Text("\(meal.kcal) kcal")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if let note = meal.note {
                    Text(note)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .italic()
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
            .background(
                justLogged
                    ? BulkheadPalette.gaugeEmerald.opacity(0.08)
                    : Color(.secondarySystemBackground)
            )
            .clipShape(.rect(cornerRadius: 14))
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(justLogged ? BulkheadPalette.gaugeEmerald.opacity(0.4) : Color.clear, lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
        .disabled(!isLogMode)
    }

    private func macroChip(_ letter: String, value: Double, color: Color) -> some View {
        Text("\(value.pointString)\(letter)")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(color.opacity(0.12))
            .clipShape(Capsule())
    }
}

struct MealExample: Identifiable, Sendable {
    let id = UUID()
    let emoji: String
    let name: String
    let section: MealsReferenceView.MealSection
    let p: Double
    let c: Double
    let f: Double
    var note: String? = nil

    var kcal: Int { Int((p * 200) + (c * 200) + (f * 120)) }
}
