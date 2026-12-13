// TrainStrengthFields — One compact row per prescription and an optional gym inventory.
// INVARIANT: Changing an implement clears incompatible loads and tracking choices.
// WHY: Keep schedule edits short while preserving plan intent for the live logger.

import SwiftUI
import BulkheadHealth

struct TrainStrengthFields: View {
    @Binding var exercises: [TrainExercise]
    @Binding var library: StrengthLibrary
    let calendar: TrainingCalendar
    @State private var adding = false

    var body: some View {
        Section("Exercises") {
            ForEach($exercises) { $item in
                NavigationLink {
                    LiftPrescription(exercise: $item.target, library: $library, calendar: calendar)
                } label: {
                    VStack(alignment: .leading) {
                        Text(item.target.name).font(.headline)
                        Text(item.target.summary(library)).foregroundStyle(.secondary).font(.caption)
                    }
                }
            }
            .onDelete { exercises.remove(atOffsets: $0) }
            .onMove { exercises.move(fromOffsets: $0, toOffset: $1) }
            Button("Add Exercise", systemImage: "plus") { adding = true }
                .disabled(exercises.count >= 64)
                .sheet(isPresented: $adding) {
                    ExercisePicker(library: $library, calendar: calendar, remainingSlots: max(1, 64 - exercises.count)) { added in
                        exercises.append(contentsOf: added.map { TrainExercise(target: $0) })
                    }
                }
        }
    }
}

extension StrengthExercise {
    mutating func clearLoads() {
        load = nil
        warmups = warmups?.map { WarmupSet(count: $0.count, restSeconds: $0.restSeconds) }
    }

    func basis(_ library: StrengthLibrary) -> String {
        switch library.variant(variantID)?.kind {
        case .dumbbell: pairTotal == true ? "pair total" : "each"
        case .barbell: "incl. bar"
        case .assistance: "assistance"
        default: ""
        }
    }

    func weight(_ amount: Double, _ library: StrengthLibrary) -> String {
        ["\(amount.formatted())", unit, basis(library)].filter { !$0.isEmpty }.joined(separator: " ")
    }

    func warmupLabel(_ set: WarmupSet, _ library: StrengthLibrary) -> String {
        let count = "\(set.count)" + (seconds == nil ? " reps" : " sec")
        return [count, set.load.map { weight($0, library) }, set.restSeconds.map { "Rest \($0) sec" }]
            .compactMap { $0 }.joined(separator: " · ")
    }

    func compactTarget(_ library: StrengthLibrary) -> String {
        let result: [String?] = [
            trainReps + (library.variant(variantID)?.measure == .eachSide ? " per side" : ""),
            load.map { weight($0, library) }, rir.map { "\($0.formatted()) RIR" }, rpe.map { "RPE \($0.formatted())" }
        ]
        return result.compactMap { $0 }.joined(separator: " · ")
    }

    func summary(_ library: StrengthLibrary) -> String {
        let station = library.station(stationID)
        let items: [String?] = [
            trainReps + (library.variant(variantID)?.measure == .eachSide ? " per side" : ""),
            load.map { weight($0, library) }, station.map { "\($0.gym) · \($0.name)" },
            rir.map { "\($0.formatted()) RIR" }, rpe.map { "RPE \($0.formatted())" },
            restSeconds.map { "Rest \($0) sec" }, group.map { "Group \($0)" },
            transitionSeconds.map { "Transition \($0) sec" },
            warmups.flatMap { items in
                guard !items.isEmpty else { return nil }
                return "Warm-up · " + items.map { warmupLabel($0, library) }.joined(separator: ", ")
            }
        ]
        return items.compactMap { $0 }.joined(separator: " · ")
    }
}

struct LiftPrescription: View {
    @Binding var exercise: StrengthExercise
    @Binding var library: StrengthLibrary
    let calendar: TrainingCalendar
    var targetOnly = false
    @State private var editingRange = false
    @State private var picking = false
    @State private var adding = false
    private var variant: LiftVariant? { library.variant(exercise.variantID) }

    var body: some View {
        Form {
            if targetOnly {
                Section {
                    Text(exercise.name).font(.headline)
                    if let station = library.station(exercise.stationID) {
                        Text("\(station.gym) · \(station.name)").foregroundStyle(.secondary)
                    }
                }
            } else {
                identity
            }
            targets
            warmups
            if variant != nil {
                progression
                NavigationLink("Exercise Details") {
                    ExerciseDetail(exercise: exercise, library: library, calendar: calendar)
                }
            }
        }
        .navigationTitle(targetOnly ? "Edit Target" : exercise.name)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $adding) {
            if let variant {
                StationEditor(station: GymStation(gym: "", name: "", kind: variant.kind, unit: exercise.unit),
                              existing: false, fixedKind: true) { station in
                    library.stations.append(station)
                    if exercise.unit != station.unit { exercise.clearLoads() }
                    exercise.stationID = station.id
                    exercise.unit = station.unit
                }
            }
        }
    }

    private var identity: some View {
        Section {
            Button(variant == nil ? "Identify Exercise" : "Replace Exercise", systemImage: "arrow.triangle.2.circlepath") {
                picking = true
            }
            .sheet(isPresented: $picking) {
                ExercisePicker(library: $library, calendar: calendar) { selected in
                    if variant == nil {
                        exercise.name = selected.name
                        exercise.variantID = selected.variantID
                        exercise.seconds = selected.seconds
                        if library.variant(selected.variantID)?.kind == .bodyweight { exercise.clearLoads() }
                        if selected.seconds != nil { exercise.warmups = nil }
                    } else {
                        exercise = selected
                    }
                }
            }
            if let variant { equipment(variant) }
        }
    }

    private var targets: some View {
        Section("Target") {
            Stepper("Sets · \(exercise.sets)", value: $exercise.sets, in: 1...100)
            if exercise.seconds != nil {
                TextField("Seconds", value: $exercise.seconds, format: .number).keyboardType(.numberPad)
            } else if targetOnly && !editingRange && exercise.minReps == exercise.maxReps {
                Stepper("Reps · \(exercise.minReps)", value: Binding(
                    get: { exercise.minReps }, set: { exercise.minReps = $0; exercise.maxReps = $0 }
                ), in: 1...1000)
                Button("Use Rep Range") { editingRange = true }.font(.subheadline)
            } else {
                Stepper("Min reps · \(exercise.minReps)", value: $exercise.minReps, in: 1...1000)
                    .onChange(of: exercise.minReps) { _, reps in exercise.maxReps = max(reps, exercise.maxReps) }
                Stepper("Max reps · \(exercise.maxReps)", value: $exercise.maxReps, in: exercise.minReps...1000)
            }
            if variant?.kind != .bodyweight {
                HStack {
                    TextField("Load", value: $exercise.load, format: .number).keyboardType(.decimalPad)
                    Text(exercise.basis(library)).foregroundStyle(.secondary)
                    Picker("Unit", selection: $exercise.unit) {
                        Text("kg").tag("kg")
                        Text("lb").tag("lb")
                    }
                    .labelsHidden().disabled(exercise.stationID != nil)
                }
                if variant?.kind == .dumbbell && variant?.measure != .eachSide {
                    Toggle("Pair total", isOn: Binding(get: { exercise.pairTotal == true }, set: { pair in
                        exercise.pairTotal = pair
                        exercise.load = exercise.load.map { pair ? $0 * 2 : $0 / 2 }
                        exercise.warmups = exercise.warmups?.map { item in
                            var warm = item
                            warm.load = item.load.map { pair ? $0 * 2 : $0 / 2 }
                            return warm
                        }
                    }))
                }
            }
            Picker("Target effort", selection: effort) {
                Text("None").tag(0)
                Text("RIR").tag(1)
                Text("RPE").tag(2)
            }
            if exercise.rir != nil { TextField("RIR 0–10", value: $exercise.rir, format: .number).keyboardType(.decimalPad) }
            if exercise.rpe != nil { TextField("RPE 1–10", value: $exercise.rpe, format: .number).keyboardType(.decimalPad) }
            TextField("Superset group", text: Binding(
                get: { exercise.group ?? "" }, set: {
                    exercise.group = $0.isEmpty ? nil : $0
                    if exercise.group == nil { exercise.transitionSeconds = nil }
                }
            ))
            if exercise.group != nil {
                LabeledContent("Between exercises") {
                    TextField("Rest in seconds", value: $exercise.transitionSeconds, format: .number)
                        .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                }
            }
            LabeledContent(exercise.group == nil ? "After working sets" : "After round") {
                TextField("Rest in seconds", value: $exercise.restSeconds, format: .number)
                    .keyboardType(.numberPad).multilineTextAlignment(.trailing)
            }
        }
    }

    private var warmups: some View {
        let sets = Binding(get: { exercise.warmups ?? [] }, set: { exercise.warmups = $0.isEmpty ? nil : $0 })
        return Section {
            ForEach(sets.wrappedValue.indices, id: \.self) { index in
                let set = sets[index]
                DisclosureGroup("Warm-up \(index + 1) · \(exercise.warmupLabel(set.wrappedValue, library))") {
                    LabeledContent(exercise.seconds == nil ? "Reps" : "Seconds") {
                        TextField("Count", value: set.count, format: .number)
                            .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                    }
                    if variant?.kind != .bodyweight {
                        LabeledContent("\(exercise.unit) \(exercise.basis(library))") {
                            TextField("Warm-up load", value: set.load, format: .number)
                                .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                        }
                    }
                    LabeledContent("After warm-up") {
                        TextField("Rest in seconds", value: set.restSeconds, format: .number)
                            .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                    }
                }
            }
            .onDelete { sets.wrappedValue.remove(atOffsets: $0) }
            .onMove { sets.wrappedValue.move(fromOffsets: $0, toOffset: $1) }
            Button("Add Warm-Up", systemImage: "plus") {
                sets.wrappedValue.append(WarmupSet(count: exercise.seconds ?? exercise.minReps))
            }.disabled(sets.wrappedValue.count >= 12)
        } footer: {
            if exercise.warmups != nil || exercise.group != nil {
                Text("Rest is in seconds. Blank uses the working rest. Set 0 to turn it off.")
            }
        }
    }

    private var effort: Binding<Int> {
        Binding(get: { exercise.rir != nil ? 1 : exercise.rpe != nil ? 2 : 0 }, set: {
            exercise.rir = $0 == 1 ? 2 : nil
            exercise.rpe = $0 == 2 ? 8 : nil
        })
    }

    @ViewBuilder private func equipment(_ variant: LiftVariant) -> some View {
        let matchingStations = library.stations.filter { $0.kind == variant.kind }
        if !matchingStations.isEmpty || exercise.stationID != nil {
            Picker("Gym Equipment", selection: Binding(get: { exercise.stationID }, set: { id in
                exercise.stationID = id
                if let station = library.station(id) {
                    if station.unit != exercise.unit { exercise.clearLoads() }
                    exercise.unit = station.unit
                }
            })) {
                Text("Standard").tag(UUID?.none)
                ForEach(matchingStations) { station in
                    Text("\(station.gym) · \(station.name)").tag(Optional(station.id))
                }
            }
        }
        DisclosureGroup("Gym Inventory (Optional)") {
            Button("Add Station", systemImage: "plus") { adding = true }
        }
    }

    private var progression: some View {
        Section {
            Toggle("Suggest progression", isOn: Binding(
                get: { exercise.policy != nil }, set: { exercise.policy = $0 ? LiftPolicy() : nil }
            ))
            if let policy = Binding($exercise.policy) {
                if variant?.kind != .bodyweight {
                    Stepper("Max step · \(policy.wrappedValue.maxJumpPercent)%", value: policy.maxJumpPercent, in: 0...100)
                }
                if exercise.seconds == nil { Toggle("Add reps within range", isOn: policy.allowMoreReps) }
                if let next = calendar.suggestion(for: exercise) {
                    Text(next.reason).foregroundStyle(.secondary)
                    if next.kind != .hold {
                        Button(next.kind == .reps ? "Set minimum to \(next.count) reps" : "Use \(exercise.weight(next.load ?? 0, library))") {
                            if next.kind == .reps { exercise.minReps = next.count }
                            exercise.load = next.load
                        }
                    }
                } else if variant?.kind != .bodyweight && exercise.stationID == nil {
                    Text("Choose a station to compare loads.").foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct StationEditor: View {
    @State var station: GymStation
    let existing: Bool
    var fixedKind = false
    let save: (GymStation) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var weights = ""
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            Form {
                TextField("Gym", text: $station.gym).disabled(existing)
                TextField("Station name", text: $station.name)
                Picker("Equipment", selection: $station.kind) {
                    ForEach(LiftEquipment.allCases, id: \.self) { Text($0.rawValue.capitalized) }
                }.disabled(existing || fixedKind)
                if station.kind != .bodyweight {
                    Picker("Unit", selection: $station.unit) {
                        Text("kg").tag("kg")
                        Text("lb").tag("lb")
                    }.disabled(existing)
                    switch station.kind {
                    case .barbell, .dumbbell:
                        if station.kind == .barbell { number("Bar", $station.base) }
                        Section(station.kind == .barbell ? "One weight per plate pair" : "Available dumbbell pairs · each") {
                            TextField("Separate with spaces", text: $weights, axis: .vertical)
                                .keyboardType(.numbersAndPunctuation)
                        }
                    default:
                        number("First weight", $station.base)
                        number("Step", $station.step)
                        number("Last weight", $station.limit)
                    }
                }
                if let failure { Text(failure).foregroundStyle(.red) }
            }
            .navigationTitle("Gym Equipment")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("Done") { commit() }
                    .disabled(station.gym.trimmingCharacters(in: .whitespaces).isEmpty ||
                              station.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .onAppear { weights = station.weights.map { $0.formatted(.number.grouping(.never)) }.joined(separator: " ") }
        }
    }

    private func number(_ title: String, _ value: Binding<Double>) -> some View {
        LabeledContent(title) {
            TextField(title, value: value, format: .number).multilineTextAlignment(.trailing).keyboardType(.decimalPad)
        }
    }

    private func commit() {
        do {
            station.weights = try weights.split(whereSeparator: \.isWhitespace).map {
                try Double(String($0), format: .number.grouping(.never), lenient: false)
            }
            _ = try station.loads()
            save(station)
            dismiss()
        } catch { failure = error.localizedDescription }
    }
}

extension StrengthExercise {
    func inventoryNote(_ library: StrengthLibrary) -> String? {
        guard let policy, let load, load > 0, let station = library.station(stationID),
              let values = try? station.loads(pairTotal: pairTotal == true),
              let next = station.kind == .assistance ? values.last(where: { $0 < load }) : values.first(where: { $0 > load })
        else { return nil }
        let jump = abs(next - load) * 100 / load
        guard jump > Double(policy.maxJumpPercent) + 1e-9 else { return nil }
        let percent = jump.formatted(.number.precision(.fractionLength(0...2)))
        return "Next at \(station.gym) · \(weight(next, library)) is a \(percent)% step. Limit \(policy.maxJumpPercent)%."
    }
}
