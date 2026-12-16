import SwiftUI

/// A curated emoji grid for picking a food or activity icon.
struct EmojiPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onSelect: (String) -> Void

    private let columns = Array(repeating: GridItem(.flexible()), count: 6)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    ForEach(EmojiSection.allCases, id: \.self) { section in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(section.title)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal)

                            LazyVGrid(columns: columns, spacing: 4) {
                                ForEach(section.emojis, id: \.self) { emoji in
                                    Button {
                                        onSelect(emoji)
                                        dismiss()
                                    } label: {
                                        Text(emoji)
                                            .font(.title2)
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 6)
                                            .background(Color(.secondarySystemBackground))
                                            .clipShape(.rect(cornerRadius: 8))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal)
                        }
                    }
                }
                .padding(.vertical)
            }
            .navigationTitle("Choose Icon")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private enum EmojiSection: CaseIterable {
    case protein, carb, fat, meals, drinks, treats

    var title: String {
        switch self {
        case .protein: "Protein"
        case .carb: "Carbs"
        case .fat: "Fats"
        case .meals: "Meals"
        case .drinks: "Drinks"
        case .treats: "Treats & Cheat"
        }
    }

    var emojis: [String] {
        switch self {
        case .protein:
            ["🍗", "🥩", "🐟", "🥚", "🧀", "🥛", "🍳", "🥓", "🦐", "🦑", "🦃", "🫘"]
        case .carb:
            ["🍚", "🍝", "🍞", "🥔", "🍠", "🥣", "🌽", "🫓", "🧇", "🥞", "🍌", "🍎"]
        case .fat:
            ["🫒", "🥑", "🥜", "🧈", "🫙"]
        case .meals:
            ["🥗", "🥙", "🌮", "🌯", "🍲", "🫕", "🥘", "🍱", "🥫", "🍜", "🫔", "🥪"]
        case .drinks:
            ["🥤", "🧃", "🍵", "☕️", "🧋", "🥛", "🍶"]
        case .treats:
            ["🍫", "🍪", "🍰", "🧁", "🍕", "🍔", "🍟", "🍩", "🍦", "🍬", "🍷", "🍺"]
        }
    }
}
