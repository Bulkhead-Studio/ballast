// ExercisePicker — Search, shortlist and create variants inside a Train draft.
// INVARIANT: Identity is selected explicitly. Custom definitions commit with the session.
// WHY: The equipment mark, station and one distinguishing cue work without any media asset.

import SwiftUI
import BulkheadUI
import BulkheadHealth

struct ExercisePicker: View {
    @Binding var library: StrengthLibrary
    let calendar: TrainingCalendar
    var canCreate = true
    let choose: (StrengthExercise) -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage("ballast.exerciseList") private var useList = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var query = ""
    @State private var gym: String?
    @State private var family: String?
    @State private var creating = false
    @State private var editing: GymStation?

    private var gyms: [String] { Set(library.stations.map(\.gym)).sorted() }

    var body: some View {
        let recent = calendar.recentVariants(gym: gym)
        let matches = library.search(query, gym: gym, recent: recent).filter { family == nil || $0.family == family }
        NavigationStack {
            let grid = !useList && typeSize < .xxxLarge
            ScrollView {
                families.padding(.bottom, 12)
                if canCreate && !query.isEmpty {
                    Button("Create “\(query)”", systemImage: "plus") { creating = true }
                        .frame(minHeight: 44)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: grid ? 2 : 1),
                          alignment: .leading, spacing: grid ? 18 : 10) {
                    ForEach(matches) { variant in
                        tile(variant, grid: grid, recent: recent)
                    }
                }
                if matches.isEmpty { ContentUnavailableView.search(text: query) }
            }
            .contentMargins(.horizontal, 20, for: .scrollContent)
            .navigationTitle(canCreate ? "Exercises" : "Swap Remaining Sets")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "Name, muscle, alias or equipment")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button(useList ? "Grid" : "List", systemImage: useList ? "square.grid.2x2" : "list.bullet") {
                        useList.toggle()
                    }
                }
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
                if canCreate {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Create Exercise", systemImage: "plus") { creating = true }
                    }
                }
            }
            .sheet(isPresented: $creating) {
                NewVariant(name: query) { variant in
                    library.custom.append(variant)
                    pick(variant)
                }
            }
            .sheet(item: $editing) { station in
                StationEditor(station: station, existing: library.station(station.id) != nil) { new in
                    library.stations.removeAll { $0.id == new.id }
                    library.stations.append(new)
                    gym = new.gym
                }
            }
        }
        .onAppear { if gyms.count == 1 { gym = gyms.first } }
    }

    private var families: some View {
        ScrollView(.horizontal) {
            HStack {
                ForEach(["All", "Push", "Pull", "Squat", "Hinge", "Core", "Other"], id: \.self) { name in
                    let selected = name == (family ?? "All")
                    Button(name) { family = name == "All" ? nil : name }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(selected ? Color(uiColor: .systemBackground) : .primary)
                        .padding(.horizontal, 14).frame(minHeight: 40)
                        .background(selected ? Color.primary : Color.secondary.opacity(0.12), in: Capsule())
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
        let layout = grid ? AnyLayout(VStackLayout(alignment: .leading, spacing: 7))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            NavigationLink {
                ExerciseDetail(exercise: variant.prescription(at: station), library: library,
                               calendar: calendar, add: { pick(variant) })
            } label: {
                ExercisePortrait(variant: variant, library: library)
                    .frame(width: grid ? nil : 88, height: grid ? 128 : 72)
                    .clipShape(.rect(cornerRadius: grid ? 20 : 14))
                    .contentShape(Rectangle())
                    .overlay(alignment: .topTrailing) {
                        if favorite { Image(systemName: "star.fill").foregroundStyle(.yellow).padding(8) }
                    }
            }
            .accessibilityLabel("About \(variant.name)")
            Button { pick(variant) } label: {
                HStack(spacing: 4) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(variant.name).font(grid ? .subheadline.bold() : .headline).foregroundStyle(.primary)
                        Text(subtitle(variant, station, recent)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "plus.circle.fill").font(.title2).symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.tint)
                }.frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(variant.name)
            .accessibilityValue(subtitle(variant, station, recent))
        }
        .buttonStyle(.plain)
        .contextMenu {
            if canCreate {
                Button(favorite ? "Unfavorite" : "Favorite", systemImage: favorite ? "star.slash" : "star") {
                    if favorite { library.favorites.remove(variant.id) }
                    else { library.favorites.insert(variant.id) }
                }
            }
        }
    }

    private func preferredStation(_ variant: LiftVariant) -> GymStation? {
        let matches = library.stations.filter { $0.kind == variant.kind && $0.gym == gym }
        return matches.count == 1 ? matches.first : nil
    }

    private func subtitle(_ v: LiftVariant, _ station: GymStation?, _ recent: [String]) -> String {
        let basis = v.measure == .eachSide ? "Each side" : v.measure == .seconds ? "Timed" : v.family
        return [station?.name ?? v.kind.rawValue.capitalized, basis, recent.contains(v.id) ? "Recent" : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private func pick(_ variant: LiftVariant) {
        let station = preferredStation(variant)
        var target = variant.prescription(at: station)
        if let previous = calendar.previousWork(for: target).last {
            target = previous.exercise
            target.group = nil
        }
        choose(target)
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
                Color(white: 0.047)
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
                    TrainEquipmentGlyph(kind: kind, width: 42).foregroundStyle(.white)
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
