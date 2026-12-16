import SwiftData
import SwiftUI

struct PointExamplesContent: View {
    @Query private var goalsArray: [UserGoals]
    @State private var selectedCategory: PointCategory = .protein
    @State private var showManageSheet = false

    private var goals: UserGoals? { goalsArray.first }
    private var useImperial: Bool { goals?.useImperialUnits ?? false }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 12) {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(PointCategory.allCases) { category in
                            Button(category.displayName, systemImage: category.systemImage) {
                                selectedCategory = category
                            }
                            .font(.subheadline.bold())
                            .foregroundStyle(selectedCategory == category ? .white : category.color)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(selectedCategory == category ? category.color : category.color.opacity(0.12))
                            .clipShape(.capsule)
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .scrollIndicators(.hidden)

                if let goals {
                    HStack(alignment: .center, spacing: 12) {
                        Text("Add your foods and sort them first.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        Button("Manage", systemImage: "slider.horizontal.3") {
                            showManageSheet = true
                        }
                        .buttonStyle(.glass)
                        .tint(selectedCategory.color)
                        .labelStyle(.titleAndIcon)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.horizontal, 16)
                    .sheet(isPresented: $showManageSheet) {
                        PointExamplesManageSheet(
                            goals: goals,
                            category: selectedCategory,
                            useImperial: useImperial
                        )
                    }
                }
            }
            .padding(.vertical, 12)

            Divider()

            TabView(selection: $selectedCategory) {
                ForEach(PointCategory.allCases) { category in
                    CategoryExamplesPage(
                        category: category,
                        useImperial: useImperial,
                        customizations: goals?.pointExampleCustomizations ?? PointExampleCustomizationStore()
                    )
                    .tag(category)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .animation(.easeInOut(duration: 0.2), value: selectedCategory)
        }
    }
}

struct CategoryExamplesPage: View {
    let category: PointCategory
    let useImperial: Bool
    let customizations: PointExampleCustomizationStore

    private var catalog: PointExampleCatalog {
        PointExampleCatalog(category: category, useImperial: useImperial, customizations: customizations)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 12) {
                        Image(systemName: category.systemImage)
                            .font(.title2)
                            .foregroundStyle(category.color)
                            .frame(width: 44, height: 44)
                            .background(category.color.opacity(0.12), in: .rect(cornerRadius: 12))

                        VStack(alignment: .leading, spacing: 4) {
                            Text(category.displayName)
                                .font(.title3.bold())
                            Text("\(Int(category.caloriesPerPoint)) kcal per point")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Text(category.equivalentDescription)
                            .font(.caption)
                            .foregroundStyle(category.color)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(category.color.opacity(0.12), in: .capsule)
                    }

                    Text("Use these as anchors. Add the foods you eat often and order them the way you think.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(20)
                .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 20))

                ForEach(catalog.sections) { section in
                    PointExampleSectionCard(category: category, section: section)
                }

                PointExampleTipCard(category: category, text: catalog.tip)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 20)
        }
        .background(Color(.systemGroupedBackground))
    }
}

private struct PointExampleCatalog {
    let category: PointCategory
    let useImperial: Bool
    let customizations: PointExampleCustomizationStore

    var sections: [PointExampleSectionData] {
        allAmounts.compactMap { amount in
            let defaults = defaultExamples(for: amount)
            let customization = customizations.customization(for: category, amount: amount)
            let items = orderedItems(defaults: defaults, customization: customization)
            guard !items.isEmpty else { return nil }
            return PointExampleSectionData(amount: amount, items: items)
        }
    }

    var tip: String {
        switch category {
        case .protein: "A palm-sized lean protein serving is usually close enough."
        case .carb: "Cooked carbs swell. Think in cooked portions, not dry weight."
        case .fat: "Fat climbs fast. Oils, sauces, and spreads matter."
        case .alcohol: "ABV changes the count fast. Strong pours need a bigger estimate."
        case .cheat: "When in doubt, round up. Cheat points work best when they stay honest."
        }
    }

    private var allAmounts: [PointExampleAmount] {
        let defaultAmounts = Set(defaultItems.map(\.amount))
        let customAmounts = Set(
            customizations.sections.values
                .flatMap(\.customExamples)
                .filter { $0.category == category }
                .map(\.amount)
        )
        return Array(defaultAmounts.union(customAmounts)).sorted(by: >)
    }

    private var defaultItems: [PointExampleItem] {
        PointExampleAmount.supportedValues.flatMap(defaultExamples(for:))
    }

    func defaultExamples(for amount: PointExampleAmount) -> [PointExampleItem] {
        switch (category, amount) {
        case (.protein, .one):
            [
                item("protein-1-chicken", amount, "🍗", "Chicken breast", "\(w(150)) cooked, palm-sized."),
                item("protein-1-beef", amount, "🥩", "Lean beef", "\(w(120)) steak or 90%+ mince."),
                item("protein-1-eggs", amount, "🥚", "Whole eggs", "4 eggs."),
                item("protein-1-cottage", amount, "🥣", "Cottage cheese", "\(w(150)) bowl.")
            ]
        case (.protein, .threeQuarter):
            [
                item("protein-075-skyr", amount, "🥛", "Protein yogurt", "\(w(130)) skyr or high-protein yogurt."),
                item("protein-075-shake", amount, "🥤", "Whey shake", "~25g protein, ~120 kcal.")
            ]
        case (.protein, .half):
            [
                item("protein-05-eggs", amount, "🥚", "Whole eggs", "2 eggs."),
                item("protein-05-tuna", amount, "🐟", "Tuna tin", "\(w(85)) drained."),
                item("protein-05-yogurt", amount, "🥄", "Greek yogurt", "\(w(100)) 0% yogurt.")
            ]
        case (.carb, .one):
            [
                item("carb-1-rice", amount, "🍚", "Cooked rice", "\(w(200)) or one full fist."),
                item("carb-1-pasta", amount, "🍝", "Cooked pasta", "\(w(200)) cooked."),
                item("carb-1-oats", amount, "🥣", "Dry oats", "\(w(60)) dry."),
                item("carb-1-bread", amount, "🍞", "Wholegrain bread", "2 slices.")
            ]
        case (.carb, .half):
            [
                item("carb-05-banana", amount, "🍌", "Banana", "1 medium banana."),
                item("carb-05-bread", amount, "🍞", "Bread", "1 slice."),
                item("carb-05-potato", amount, "🥔", "Potato", "1 small potato."),
                item("carb-05-apple", amount, "🍎", "Apple", "1 large apple.")
            ]
        case (.fat, .one):
            [
                item("fat-1-oil", amount, "🫒", "Olive oil", "1 tbsp."),
                item("fat-1-avocado", amount, "🥑", "Avocado", "1/2 avocado."),
                item("fat-1-almonds", amount, "🥜", "Almonds", "20 almonds, about \(w(28))."),
                item("fat-1-nutbutter", amount, "🧈", "Nut butter", "1 tbsp.")
            ]
        case (.fat, .half):
            [
                item("fat-05-oil", amount, "🫒", "Olive oil", "1 tsp."),
                item("fat-05-almonds", amount, "🥜", "Almonds", "10 almonds."),
                item("fat-05-avocado", amount, "🥑", "Avocado", "1/4 avocado."),
                item("fat-05-cheddar", amount, "🧀", "Cheddar", "\(w(15)).")
            ]
        case (.alcohol, .one):
            [
                item("alcohol-1-beer", amount, "🍺", "Regular beer", "\(vol(330)) at 5%."),
                item("alcohol-1-wine", amount, "🍷", "Wine", "\(vol(150)) glass."),
                item("alcohol-1-spirits", amount, "🥃", "Spirits", "\(vol(30)) shot."),
                item("alcohol-1-cocktail", amount, "🍸", "Cocktail", "1 standard pour.")
            ]
        case (.alcohol, .half):
            [
                item("alcohol-05-beer", amount, "🍺", "Beer", "Half a regular beer."),
                item("alcohol-05-wine", amount, "🍷", "Wine", "\(vol(75)) small pour."),
                item("alcohol-05-spirits", amount, "🥃", "Spirits", "Half a shot.")
            ]
        case (.cheat, .one):
            [
                item("cheat-1-pizza", amount, "🍕", "Pizza", "1 slice."),
                item("cheat-1-fries", amount, "🍟", "Fries", "Small serving."),
                item("cheat-1-brownie", amount, "🍫", "Brownie or bar", "1 small piece."),
                item("cheat-1-cupcake", amount, "🧁", "Cupcake", "1 regular cupcake.")
            ]
        case (.cheat, .half):
            [
                item("cheat-05-cookie", amount, "🍪", "Cookie", "1 small cookie."),
                item("cheat-05-candy", amount, "🍬", "Candy", "A small handful."),
                item("cheat-05-chocolate", amount, "🍫", "Dark chocolate", "2 squares.")
            ]
        default:
            []
        }
    }

    func orderedItems(defaults: [PointExampleItem], customization: PointExampleSectionCustomization) -> [PointExampleItem] {
        let allItems = defaults + customization.customExamples
        let orderLookup = Dictionary(uniqueKeysWithValues: customization.orderedIDs.enumerated().map { ($1, $0) })
        let fallbackLookup = Dictionary(uniqueKeysWithValues: allItems.enumerated().map { ($1.id, $0) })

        return allItems.sorted { lhs, rhs in
            let lhsOrder = orderLookup[lhs.id] ?? fallbackLookup[lhs.id] ?? 0
            let rhsOrder = orderLookup[rhs.id] ?? fallbackLookup[rhs.id] ?? 0
            return lhsOrder < rhsOrder
        }
    }

    private func item(_ id: String, _ amount: PointExampleAmount, _ emoji: String, _ title: String, _ detail: String) -> PointExampleItem {
        PointExampleItem(id: id, category: category, amount: amount, emoji: emoji, title: title, detail: detail)
    }

    private func w(_ grams: Int) -> String {
        guard useImperial else { return "~\(grams)g" }
        let ounces = Double(grams) * 0.035274
        return ounces < 2 ? "~\(ounces.formatted(.number.precision(.fractionLength(1))))oz" : "~\(Int(ounces.rounded()))oz"
    }

    private func vol(_ milliliters: Int) -> String {
        guard useImperial else { return "\(milliliters)ml" }
        let fluidOunces = Double(milliliters) * 0.033814
        return fluidOunces < 2 ? "~\(fluidOunces.formatted(.number.precision(.fractionLength(1))))fl oz" : "~\(Int(fluidOunces.rounded()))fl oz"
    }
}

private struct PointExampleSectionData: Identifiable {
    let amount: PointExampleAmount
    let items: [PointExampleItem]

    var id: PointExampleAmount { amount }
}

private struct PointExampleSectionCard: View {
    let category: PointCategory
    let section: PointExampleSectionData

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(section.amount.shortTitle)
                    .font(.caption.bold())
                    .foregroundStyle(category.color)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(category.color.opacity(0.12), in: .capsule)

                Spacer()

                Text("\(section.items.count) examples")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 12) {
                ForEach(section.items) { item in
                    HStack(alignment: .top, spacing: 12) {
                        Text(item.emoji)
                            .font(.title3)
                            .frame(width: 40, height: 40)
                            .background(category.color.opacity(0.12), in: .rect(cornerRadius: 10))

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text(item.title)
                                    .font(.subheadline.bold())

                                if item.isCustom {
                                    Text("Yours")
                                        .font(.caption2.bold())
                                        .foregroundStyle(category.color)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 3)
                                        .background(category.color.opacity(0.12), in: .capsule)
                                }
                            }

                            if !item.detail.isEmpty {
                                Text(item.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Spacer()
                    }
                }
            }
        }
        .padding(16)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 18))
    }
}

private struct PointExampleTipCard: View {
    let category: PointCategory
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "lightbulb")
                .foregroundStyle(category.color)
                .frame(width: 40, height: 40)
                .background(category.color.opacity(0.12), in: .rect(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 4) {
                Text("Tip")
                    .font(.subheadline.bold())
                Text(text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
        .padding(16)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 18))
    }
}

private struct PointExamplesManageSheet: View {
    @Bindable var goals: UserGoals
    let category: PointCategory
    let useImperial: Bool

    @Environment(\.dismiss) private var dismiss
    @State private var editMode: EditMode = .inactive
    @State private var showAddSheet = false

    private var catalog: PointExampleCatalog {
        PointExampleCatalog(category: category, useImperial: useImperial, customizations: goals.pointExampleCustomizations)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Add your own staples, then drag anything into the order you want to see first.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    Button("Add Example", systemImage: "plus") {
                        showAddSheet = true
                    }
                    .tint(category.color)
                }

                ForEach(catalog.sections) { section in
                    Section(section.amount.title) {
                        ForEach(displayedItems(for: section.amount)) { item in
                            HStack(alignment: .top, spacing: 12) {
                                Text(item.emoji)
                                    .font(.title3)
                                    .frame(width: 36, height: 36)
                                    .background(category.color.opacity(0.12), in: .rect(cornerRadius: 10))

                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.title)
                                        .font(.subheadline.bold())

                                    if !item.detail.isEmpty {
                                        Text(item.detail)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .swipeActions(allowsFullSwipe: true) {
                                if item.isCustom {
                                    Button("Delete", role: .destructive) {
                                        delete(item)
                                    }
                                }
                            }
                        }
                        .onMove { source, destination in
                            moveItems(in: section.amount, from: source, to: destination)
                        }
                    }
                }
            }
            .environment(\.editMode, $editMode)
            .navigationTitle("\(category.displayName) Examples")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button(editMode == .active ? "Finish" : "Reorder") {
                        editMode = editMode == .active ? .inactive : .active
                    }
                }
            }
            .sheet(isPresented: $showAddSheet) {
                AddCustomPointExampleSheet(category: category) { item in
                    addCustom(item)
                }
            }
        }
    }

    private func displayedItems(for amount: PointExampleAmount) -> [PointExampleItem] {
        let customization = goals.pointExampleCustomizations.customization(for: category, amount: amount)
        let defaults = catalog.defaultExamples(for: amount)
        return catalog.orderedItems(defaults: defaults, customization: customization)
    }

    private func moveItems(in amount: PointExampleAmount, from source: IndexSet, to destination: Int) {
        var items = displayedItems(for: amount)
        items.move(fromOffsets: source, toOffset: destination)

        var customization = goals.pointExampleCustomizations.customization(for: category, amount: amount)
        customization.orderedIDs = items.map(\.id)

        var store = goals.pointExampleCustomizations
        store.setCustomization(customization, for: category, amount: amount)
        goals.pointExampleCustomizations = store
    }

    private func addCustom(_ item: PointExampleItem) {
        var customization = goals.pointExampleCustomizations.customization(for: category, amount: item.amount)
        customization.customExamples.append(item)
        customization.orderedIDs.append(item.id)

        var store = goals.pointExampleCustomizations
        store.setCustomization(customization, for: category, amount: item.amount)
        goals.pointExampleCustomizations = store
    }

    private func delete(_ item: PointExampleItem) {
        guard item.isCustom else { return }

        var customization = goals.pointExampleCustomizations.customization(for: category, amount: item.amount)
        customization.customExamples.removeAll { $0.id == item.id }
        customization.orderedIDs.removeAll { $0 == item.id }

        var store = goals.pointExampleCustomizations
        store.setCustomization(customization, for: category, amount: item.amount)
        goals.pointExampleCustomizations = store
    }
}

private struct AddCustomPointExampleSheet: View {
    let category: PointCategory
    let onSave: (PointExampleItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var emoji = ""
    @State private var title = ""
    @State private var detail = ""
    @State private var amount = PointExampleAmount.one
    @State private var showEmojiPicker = false
    @FocusState private var focusedField: Field?

    private enum Field {
        case title
        case detail
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    basicsCard
                    amountCard
                    notesCard
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("New Example")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Save") { save() }
                        .disabled(trimmedTitle.isEmpty)
                }
            }
            .sheet(isPresented: $showEmojiPicker) {
                EmojiPickerSheet { selectedEmoji in
                    emoji = selectedEmoji
                }
            }
        }
    }

    private var basicsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Example")
                .font(.subheadline.bold())

            HStack(alignment: .top, spacing: 12) {
                Button {
                    focusedField = nil
                    showEmojiPicker = true
                } label: {
                    Group {
                        if emoji.isEmpty {
                            Image(systemName: "questionmark")
                                .font(.title2)
                                .foregroundStyle(category.color)
                        } else {
                            Text(emoji)
                                .font(.largeTitle)
                        }
                    }
                    .frame(width: 56, height: 56)
                    .background(category.color.opacity(0.12), in: .rect(cornerRadius: 14))
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 8) {
                    TextField("Name", text: $title)
                        .focused($focusedField, equals: .title)
                        .textInputAutocapitalization(.words)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 12)
                        .background(Color(.systemBackground), in: .rect(cornerRadius: 12))

                    if emoji.isEmpty {
                        Button("Tap the tile to choose an icon", systemImage: "face.smiling") {
                            focusedField = nil
                            showEmojiPicker = true
                        }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(category.color)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 18))
    }

    private var amountCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Amount")
                    .font(.subheadline.bold())

                Spacer()

                Text(amount.title)
                    .font(.caption.bold())
                    .foregroundStyle(category.color)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(category.color.opacity(0.12), in: .capsule)
            }

            Picker("Amount", selection: $amount) {
                ForEach(PointExampleAmount.supportedValues) { option in
                    Text(option.points.pointString).tag(option)
                }
            }
            .pickerStyle(.wheel)
            .frame(height: 140)
        }
        .padding(16)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 18))
    }

    private var notesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Notes")
                .font(.subheadline.bold())

            TextField("Optional note", text: $detail, axis: .vertical)
                .focused($focusedField, equals: .detail)
                .textInputAutocapitalization(.sentences)
                .lineLimit(2 ... 4)
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
                .background(Color(.systemBackground), in: .rect(cornerRadius: 12))
        }
        .padding(16)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 18))
    }

    private var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedDetail: String {
        detail.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func save() {
        onSave(
            PointExampleItem(
                category: category,
                amount: amount,
                emoji: emoji.isEmpty ? "❔" : emoji,
                title: trimmedTitle,
                detail: trimmedDetail,
                isCustom: true
            )
        )
        dismiss()
    }
}
