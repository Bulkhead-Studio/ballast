// ExercisePicker — Fast one-tap and multi-select exercise picker for Train drafts and live swaps.
// INVARIANT: Identity is selected explicitly. Custom definitions commit with the session.
// WHY: Full-row tap targets and batch selection remove multi-sheet bounce when building workouts.

import SwiftUI
import BulkheadUI
import BulkheadHealth

struct ExercisePicker: View {
    @Binding var library: StrengthLibrary
    let calendar: TrainingCalendar
    var canCreate = true
    private let multiSelectLimit: Int?
    private let onComplete: ([StrengthExercise]) -> Void

    @Environment(\.dismiss) private var dismiss
    @AppStorage("ballast.exerciseList") private var useList = true
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var query = ""
    @State private var gym: String?
    @State private var family: String?
    @State private var selectedIDs: [String] = []
    @State private var creating = false
    @State private var editing: GymStation?
    @State private var inspecting: LiftVariant?

    init(
        library: Binding<StrengthLibrary>,
        calendar: TrainingCalendar,
        canCreate: Bool = true,
        choose: @escaping (StrengthExercise) -> Void
    ) {
        self._library = library
        self.calendar = calendar
        self.canCreate = canCreate
        self.multiSelectLimit = nil
        self.onComplete = { items in
            if let first = items.first { choose(first) }
        }
    }

    init(
        library: Binding<StrengthLibrary>,
        calendar: TrainingCalendar,
        canCreate: Bool = true,
        remainingSlots: Int,
        chooseMultiple: @escaping ([StrengthExercise]) -> Void
    ) {
        self._library = library
        self.calendar = calendar
        self.canCreate = canCreate
        self.multiSelectLimit = max(1, remainingSlots)
        self.onComplete = chooseMultiple
    }

    private var gyms: [String] { Set(library.stations.map(\.gym)).sorted() }
    private var isMultiSelect: Bool { multiSelectLimit != nil }

    var body: some View {
        let recent = calendar.recentVariants(gym: gym)
        let matches = library.search(query, gym: gym, recent: recent).filter { family == nil || $0.family == family }
        NavigationStack {
            let grid = !useList && typeSize < .xxxLarge
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    families
                    if canCreate && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button {
                            creating = true
                        } label: {
                            Label("Create “\(query)”", systemImage: "plus.circle.fill")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .padding(.horizontal, 14)
                                .background(BulkheadPalette.gaugeEmerald.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .foregroundStyle(BulkheadPalette.gaugeEmerald)
                        }
                        .buttonStyle(.plain)
                    }
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: grid ? 2 : 1),
                        alignment: .leading,
                        spacing: grid ? 14 : 8
                    ) {
                        ForEach(matches) { variant in
                            tile(variant, grid: grid, recent: recent)
                        }
                    }
                    if matches.isEmpty { ContentUnavailableView.search(text: query) }
                }
                .padding(.bottom, isMultiSelect && !selectedIDs.isEmpty ? 84 : 20)
            }
            .contentMargins(.horizontal, 16, for: .scrollContent)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(canCreate ? "Add Exercises" : "Swap Remaining Sets")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search name, muscle, or equipment")
            .safeAreaInset(edge: .bottom) {
                if isMultiSelect && !selectedIDs.isEmpty {
                    HStack(spacing: 12) {
                        Button("Clear") { selectedIDs.removeAll() }
                            .font(.subheadline.weight(.medium))
                            .buttonStyle(.glass)
                        Button {
                            commitSelected()
                        } label: {
                            Text("Add \(selectedIDs.count) \(selectedIDs.count == 1 ? "Exercise" : "Exercises")")
                                .font(.headline)
                                .frame(maxWidth: .infinity, minHeight: 36)
                        }
                        .buttonStyle(.glassProminent)
                        .tint(BulkheadPalette.gaugeEmerald)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.bar)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button(useList ? "Grid" : "List", systemImage: useList ? "square.grid.2x2" : "list.bullet") {
                        useList.toggle()
                    }
                }
                if !gyms.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            Picker("Gym", selection: $gym) {
                                Text("All Gyms").tag(String?.none)
                                ForEach(gyms, id: \.self) { Text($0).tag(Optional($0)) }
                            }
                            if canCreate {
                                Button("Add Station", systemImage: "plus") {
                                    editing = GymStation(gym: gym ?? "", name: "", kind: .dumbbell)
                                }
                                ForEach(library.stations.filter { gym == nil || $0.gym == gym }) { station in
                                    Button("\(station.gym) · \(station.name)", systemImage: "pencil") { editing = station }
                                }
                            }
                        } label: {
                            if let gym { Text(gym).lineLimit(1) }
                            else { Label("Gym", systemImage: "building.2") }
                        }
                    }
                }
                if canCreate {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Create Exercise", systemImage: "plus") { creating = true }
                    }
                }
            }
            .sheet(isPresented: $creating) {
                NewVariant(name: query) { variant in
                    library.custom.append(variant)
                    if isMultiSelect {
                        if selectedIDs.count < (multiSelectLimit ?? 64) {
                            selectedIDs.append(variant.id)
                        }
                        commitSelected()
                    } else {
                        pickSingle(variant)
                    }
                }
            }
            .sheet(item: $editing) { station in
                StationEditor(station: station, existing: library.station(station.id) != nil) { new in
                    library.stations.removeAll { $0.id == new.id }
                    library.stations.append(new)
                    gym = new.gym
                }
            }
            .sheet(item: $inspecting) { variant in
                NavigationStack {
                    ExerciseDetail(
                        exercise: variant.prescription(at: preferredStation(variant)),
                        library: library,
                        calendar: calendar,
                        add: {
                            inspecting = nil
                            handleTap(variant)
                        }
                    )
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close") { inspecting = nil }
                        }
                    }
                }
            }
        }
        .onAppear { if gyms.count == 1 { gym = gyms.first } }
    }

    private var families: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(["All", "Push", "Pull", "Squat", "Hinge", "Core", "Other"], id: \.self) { name in
                    let selected = name == (family ?? "All")
                    Button(name) { family = name == "All" ? nil : name }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(selected ? Color(uiColor: .systemBackground) : .primary)
                        .padding(.horizontal, 14).frame(minHeight: 36)
                        .background(selected ? Color.primary : Color.secondary.opacity(0.14), in: Capsule())
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    private func tile(_ variant: LiftVariant, grid: Bool, recent: [String]) -> some View {
        let station = preferredStation(variant)
        let favorite = library.favorites.contains(variant.id)
        let selectedIndex = selectedIDs.firstIndex(of: variant.id)
        let isSelected = selectedIndex != nil

        return Group {
            if grid {
                VStack(alignment: .leading, spacing: 8) {
                    ZStack(alignment: .topTrailing) {
                        Button { handleTap(variant) } label: {
                            ExercisePortrait(variant: variant, library: library)
                                .frame(height: 112)
                                .clipShape(.rect(cornerRadius: 16))
                        }
                        .buttonStyle(.plain)

                        Button { inspecting = variant } label: {
                            Image(systemName: "info.circle.fill")
                                .font(.callout)
                                .foregroundStyle(.white.opacity(0.90))
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("About \(variant.name)")
                    }

                    Button { handleTap(variant) } label: {
                        HStack(spacing: 6) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(variant.name).font(.subheadline.bold()).foregroundStyle(.primary).lineLimit(2)
                                Text(subtitle(variant, station, recent)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            selectionIndicator(isSelected: isSelected, index: selectedIndex)
                        }
                        .frame(minHeight: 40)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(variant.name)
                    .accessibilityValue(subtitle(variant, station, recent))
                }
                .padding(10)
                .background(
                    isSelected ? BulkheadPalette.gaugeEmerald.opacity(0.14) : Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(isSelected ? BulkheadPalette.gaugeEmerald : Color.clear, lineWidth: 1.5)
                )
            } else {
                HStack(spacing: 12) {
                    Button { handleTap(variant) } label: {
                        HStack(spacing: 12) {
                            ExercisePortrait(variant: variant, library: library)
                                .frame(width: 56, height: 56)
                                .clipShape(.rect(cornerRadius: 12))
                                .overlay(alignment: .topTrailing) {
                                    if favorite {
                                        Image(systemName: "star.fill")
                                            .font(.caption2)
                                            .foregroundStyle(.yellow)
                                            .padding(4)
                                    }
                                }

                            VStack(alignment: .leading, spacing: 3) {
                                Text(variant.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                Text(subtitle(variant, station, recent))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            selectionIndicator(isSelected: isSelected, index: selectedIndex)
                        }
                        .frame(minHeight: 56)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(variant.name)
                    .accessibilityValue(subtitle(variant, station, recent))

                    Button { inspecting = variant } label: {
                        Image(systemName: "info.circle")
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("About \(variant.name)")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    isSelected ? BulkheadPalette.gaugeEmerald.opacity(0.14) : Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(isSelected ? BulkheadPalette.gaugeEmerald : Color.clear, lineWidth: 1.5)
                )
            }
        }
        .contextMenu {
            if canCreate {
                Button(favorite ? "Unfavorite" : "Favorite", systemImage: favorite ? "star.slash" : "star") {
                    if favorite { library.favorites.remove(variant.id) }
                    else { library.favorites.insert(variant.id) }
                }
            }
            Button("Details", systemImage: "info.circle") { inspecting = variant }
        }
    }

    @ViewBuilder
    private func selectionIndicator(isSelected: Bool, index: Int?) -> some View {
        if isMultiSelect {
            if isSelected, let index {
                Text("\(index + 1)")
                    .font(.caption.bold().monospacedDigit())
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(BulkheadPalette.gaugeEmerald, in: .circle)
            } else {
                Image(systemName: "plus.circle")
                    .font(.title3)
                    .foregroundStyle(Color.secondary)
            }
        } else {
            Image(systemName: "plus.circle.fill")
                .font(.title2)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(BulkheadPalette.gaugeEmerald)
        }
    }

    private func preferredStation(_ variant: LiftVariant) -> GymStation? {
        let matches = library.stations.filter { $0.kind == variant.kind && $0.gym == gym }
        return matches.count == 1 ? matches.first : nil
    }

    private func subtitle(_ v: LiftVariant, _ station: GymStation?, _ recent: [String]) -> String {
        let primary = v.primaryMuscles.first?.displayName
        let basis = v.measure == .eachSide ? "Each side" : v.measure == .seconds ? "Timed" : (primary ?? v.family)
        return [station?.name ?? v.kind.rawValue.capitalized, basis, recent.contains(v.id) ? "Recent" : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private func buildPrescription(for variant: LiftVariant) -> StrengthExercise {
        let station = preferredStation(variant)
        var target = variant.prescription(at: station)
        if let previous = calendar.previousWork(for: target).last {
            target = previous.exercise
            target.group = nil
        }
        return target
    }

    private func handleTap(_ variant: LiftVariant) {
        if isMultiSelect {
            if let idx = selectedIDs.firstIndex(of: variant.id) {
                selectedIDs.remove(at: idx)
            } else if selectedIDs.count < (multiSelectLimit ?? 64) {
                selectedIDs.append(variant.id)
            }
        } else {
            pickSingle(variant)
        }
    }

    private func pickSingle(_ variant: LiftVariant) {
        onComplete([buildPrescription(for: variant)])
        dismiss()
    }

    private func commitSelected() {
        let targets = selectedIDs.compactMap { id in
            library.variant(id).map(buildPrescription(for:))
        }
        guard !targets.isEmpty else { return }
        onComplete(targets)
        dismiss()
    }
}

private struct ExercisePortrait: View {
    let variant: LiftVariant
    let library: StrengthLibrary
    @State private var image: CGImage?
    @State private var local = false

    var body: some View {
        GeometryReader { box in
            ZStack {
                Color(white: 0.08)
                if let image {
                    let ratio: CGFloat = ["bench.db", "pushup", "bridge", "plank", "leg.curl"].contains(variant.id) ? 1.95 : 1.36
                    let picture = Image(decorative: image, scale: 1).resizable()
                    if local || image.width <= image.height { picture.scaledToFit() }
                    else {
                        picture.scaledToFill()
                            .frame(width: min(box.size.width, box.size.height * ratio),
                                   height: min(box.size.height, box.size.width / ratio))
                            .clipped()
                    }
                } else if let kind = Equipment(variant.prescription(), in: library) {
                    TrainEquipmentGlyph(kind: kind, width: 28).foregroundStyle(.white)
                }
            }.frame(width: box.size.width, height: box.size.height)
        }
        .task(id: variant.id) {
            local = await ExerciseArt.shared.hasOverride(variant.id)
            image = await ExerciseArt.shared.load(variant.id, thumbnail: true)?.frames.first
        }
    }
}

private struct NewVariant: View {
    @State var name: String
    let save: (LiftVariant) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var equipment = LiftEquipment.bodyweight
    @State private var measure = LiftMeasure.reps
    @State private var alias = ""
    @State private var primaryMuscle: MuscleGroup? = nil
    @State private var secondaryMuscle: MuscleGroup? = nil

    var body: some View {
        NavigationStack {
            Form {
                TextField("Exercise Name", text: $name)
                TextField("Alias (optional)", text: $alias)
                Picker("Equipment", selection: $equipment) {
                    ForEach(LiftEquipment.allCases, id: \.self) { Text($0.rawValue.capitalized) }
                }
                Picker("Track", selection: $measure) {
                    Text("Reps").tag(LiftMeasure.reps)
                    Text("Each side").tag(LiftMeasure.eachSide)
                    Text("Seconds").tag(LiftMeasure.seconds)
                }
                Section("Muscles") {
                    Picker("Primary Muscle", selection: $primaryMuscle) {
                        Text("None").tag(MuscleGroup?.none)
                        ForEach(MuscleGroup.allCases) { Text($0.displayName).tag(Optional($0)) }
                    }
                    .onChange(of: primaryMuscle) { _, next in
                        if next != nil && next == secondaryMuscle { secondaryMuscle = nil }
                    }
                    Picker("Secondary Muscle", selection: $secondaryMuscle) {
                        Text("None").tag(MuscleGroup?.none)
                        ForEach(MuscleGroup.allCases.filter { $0 != primaryMuscle }) { Text($0.displayName).tag(Optional($0)) }
                    }
                }
            }
            .navigationTitle("Custom Exercise")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        let primary = primaryMuscle.map { [$0] } ?? []
                        let secondary = secondaryMuscle.flatMap { $0 == primaryMuscle ? nil : [$0] } ?? []
                        let v = LiftVariant(UUID().uuidString, name.trimmingCharacters(in: .whitespacesAndNewlines),
                                            "Other", equipment, measure, aliases: alias.isEmpty ? [] : [alias],
                                            primaryMuscles: primary, secondaryMuscles: secondary)
                        dismiss()
                        save(v)
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.count > 120 || alias.count > 120)
                }
            }
        }
    }
}
