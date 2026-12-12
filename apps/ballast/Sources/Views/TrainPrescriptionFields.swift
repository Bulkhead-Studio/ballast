// TrainPrescriptionFields — Goal, interval, pacer and planned strength inputs.
// INVARIANT: Goals use metres and seconds. A single goal never offers an unsupported alert.
// WHY: Keep the schedule form small and open step or exercise details only when needed.

import SwiftUI
import BulkheadHealth

struct TrainRunFields: View {
    @Binding var draft: TrainDraft

    var body: some View {
        Section {
            Toggle("Indoor", isOn: $draft.slot.indoor)
            Picker("Workout", selection: $draft.slot.kind) {
                Text("Goal").tag(WorkoutPlanKind.singleGoal)
                Text("Intervals").tag(WorkoutPlanKind.custom)
                Text("Pacer").tag(WorkoutPlanKind.pacer)
            }
            .pickerStyle(.segmented)
        }
        switch draft.slot.kind {
        case .singleGoal:
            Section { TrainGoalFields(step: $draft.goal) }
        case .custom:
            intervals
        case .pacer:
            Section("Target") {
                TrainNumber(label: "Distance (m)", value: $draft.distance)
                TrainDuration(label: "Target Time", seconds: $draft.duration)
            }
        }
    }

    @ViewBuilder private var intervals: some View {
        Section {
            Toggle("Warm-up", isOn: $draft.hasWarmup)
            if draft.hasWarmup { stepLink("Warm-up", step: $draft.warmup) }
        }
        Section("Intervals") {
            ForEach($draft.blocks) { $block in
                NavigationLink {
                    Form {
                        Stepper("Repeats · \(block.iterations)", value: $block.iterations, in: 1...100)
                        stepLink("Work", step: $block.work)
                        Toggle("Recovery", isOn: $block.hasRecovery)
                        if block.hasRecovery { stepLink("Recovery", step: $block.recovery) }
                    }
                    .navigationTitle("Interval")
                    .navigationBarTitleDisplayMode(.inline)
                } label: {
                    Text("\(block.iterations) × \(block.work.value.trainLabel)")
                }
            }
            .onDelete { draft.blocks.remove(atOffsets: $0) }
            .onMove { draft.blocks.move(fromOffsets: $0, toOffset: $1) }
            Button("Add Interval", systemImage: "plus") {
                draft.blocks.append(TrainBlock(PlannedIntervalBlock(
                    iterations: 1, work: PlannedWorkoutStep(goalKind: .distanceMeters, goalValue: 400),
                    recovery: PlannedWorkoutStep(goalKind: .timeSeconds, goalValue: 90)
                )))
            }
            .disabled(draft.blocks.count >= 64)
        }
        Section {
            Toggle("Cooldown", isOn: $draft.hasCooldown)
            if draft.hasCooldown { stepLink("Cooldown", step: $draft.cooldown) }
        }
    }

    private func stepLink(_ title: String, step: Binding<TrainStep>) -> some View {
        NavigationLink {
            Form {
                Section {
                    TextField("Step name", text: step.name)
                    TrainGoalFields(step: step)
                }
                Section { TrainAlertFields(step: step) }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
        } label: {
            LabeledContent(title, value: step.wrappedValue.value.trainLabel)
        }
    }
}

private struct TrainGoalFields: View {
    @Binding var step: TrainStep

    var body: some View {
        Picker("Goal", selection: $step.goal) {
            Text("Open").tag(PlannedWorkoutStep.GoalKind.open)
            Text("Time").tag(PlannedWorkoutStep.GoalKind.timeSeconds)
            Text("Distance").tag(PlannedWorkoutStep.GoalKind.distanceMeters)
            Text("Energy").tag(PlannedWorkoutStep.GoalKind.energyKcal)
        }
        .onChange(of: step.goal) { _, goal in
            switch goal {
            case .open: step.amount = 0
            case .timeSeconds: step.amount = 600
            case .distanceMeters: step.amount = 1000
            case .energyKcal: step.amount = 200
            }
        }
        switch step.goal {
        case .open: EmptyView()
        case .timeSeconds: TrainDuration(label: "Duration", seconds: $step.amount)
        case .distanceMeters: TrainNumber(label: "Distance (m)", value: $step.amount)
        case .energyKcal: TrainNumber(label: "Energy (kcal)", value: $step.amount)
        }
    }
}

private struct TrainAlertFields: View {
    @Binding var step: TrainStep
    typealias Alert = PlannedWorkoutStep.AlertKind

    var body: some View {
        Picker("Alert", selection: $step.alert) {
            Text("None").tag(Alert?.none)
            Text("Heart Rate Zone").tag(Optional(Alert.heartRateZone))
            Text("Heart Rate Range").tag(Optional(Alert.heartRateRange))
            Text("Pace").tag(Optional(Alert.paceRangeSecondsPerKm))
            Text("Power").tag(Optional(Alert.powerRangeWatts))
            Text("Cadence").tag(Optional(Alert.cadenceRange))
        }
        .onChange(of: step.alert) { _, alert in
            let limits: (Double, Double) = switch alert {
            case .heartRateZone: (2, 0)
            case .heartRateRange: (120, 150)
            case .paceRangeSecondsPerKm: (300, 360)
            case .powerRangeWatts: (180, 210)
            case .cadenceRange: (160, 180)
            case nil: (0, 0)
            }
            step.low = limits.0
            step.high = limits.1
        }
        switch step.alert {
        case .heartRateZone:
            Stepper("Zone \(step.low.formatted())", value: $step.low, in: 1...5)
        case .heartRateRange: range("bpm")
        case .paceRangeSecondsPerKm:
            TrainDuration(label: "Fastest / km", seconds: $step.low)
            TrainDuration(label: "Slowest / km", seconds: $step.high)
        case .powerRangeWatts: range("W")
        case .cadenceRange: range("per min")
        case nil: EmptyView()
        }
    }

    @ViewBuilder private func range(_ unit: String) -> some View {
        TrainNumber(label: "Minimum (\(unit))", value: $step.low)
        TrainNumber(label: "Maximum (\(unit))", value: $step.high)
    }
}

struct TrainStrengthFields: View {
    @Binding var exercises: [TrainExercise]

    var body: some View {
        Section("Exercises") {
            ForEach($exercises) { $item in
                DisclosureGroup {
                    TrainExerciseFields(exercise: $item.target)
                } label: {
                    LabeledContent(item.target.name.isEmpty ? "New Exercise" : item.target.name,
                                   value: item.target.trainReps)
                }
            }
            .onDelete { exercises.remove(atOffsets: $0) }
            .onMove { exercises.move(fromOffsets: $0, toOffset: $1) }
            Button("Add Exercise", systemImage: "plus") {
                exercises.append(TrainExercise(target: StrengthExercise(name: "")))
            }
            .disabled(exercises.count >= 64)
        }
    }
}

private struct TrainExerciseFields: View {
    @Binding var exercise: StrengthExercise

    var body: some View {
        TextField("Exercise Name", text: $exercise.name)
        Stepper("Sets · \(exercise.sets)", value: $exercise.sets, in: 1...100)
        Stepper("Min reps · \(exercise.minReps)", value: $exercise.minReps, in: 1...1000)
            .onChange(of: exercise.minReps) { _, reps in exercise.maxReps = max(reps, exercise.maxReps) }
        Stepper("Max reps · \(exercise.maxReps)", value: $exercise.maxReps, in: exercise.minReps...1000)
        TextField("Group (optional)", text: Binding(
            get: { exercise.group ?? "" }, set: { exercise.group = $0.isEmpty ? nil : $0 }
        ))
        HStack {
            TextField("Load", value: $exercise.load, format: .number).keyboardType(.decimalPad)
            Picker("Unit", selection: $exercise.unit) {
                Text("kg").tag("kg")
                Text("lb").tag("lb")
            }
            .labelsHidden()
        }
        LabeledContent("Effort") {
            TextField("RPE 1–10", value: $exercise.rpe, format: .number)
                .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
        }
        LabeledContent("Rest") {
            TextField("Seconds", value: $exercise.restSeconds, format: .number)
                .keyboardType(.numberPad).multilineTextAlignment(.trailing)
        }
    }
}

private struct TrainDuration: View {
    let label: String
    @Binding var seconds: Double

    var body: some View {
        LabeledContent(label) {
            HStack(spacing: 4) {
                TextField("Minutes", value: Binding(
                    get: { (seconds / 60).rounded(.down) },
                    set: { seconds = $0 * 60 + seconds.truncatingRemainder(dividingBy: 60) }
                ), format: .number.grouping(.never))
                .keyboardType(.numberPad)
                .accessibilityLabel("\(label), minutes")
                Text("min")
                TextField("Seconds", value: Binding(
                    get: { seconds.truncatingRemainder(dividingBy: 60) },
                    set: { seconds = (seconds / 60).rounded(.down) * 60 + $0 }
                ), format: .number)
                .keyboardType(.decimalPad)
                .accessibilityLabel("\(label), seconds")
                Text("sec")
            }
            .monospacedDigit()
            .multilineTextAlignment(.trailing)
        }
    }
}

private struct TrainNumber: View {
    let label: String
    @Binding var value: Double

    var body: some View {
        LabeledContent(label) {
            TextField(label, value: $value, format: .number)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
        }
    }
}

extension PlannedWorkoutStep {
    var trainAlert: String? {
        guard let alertKind, let low = alertMin ?? alertMax else { return nil }
        if alertKind == .heartRateZone { return "Heart rate zone \(low.formatted())" }
        guard let high = alertMax else { return nil }
        let limits = low.formatted() + "–" + high.formatted()
        switch alertKind {
        case .heartRateRange: return "\(limits) bpm"
        case .powerRangeWatts: return "\(limits) W"
        case .cadenceRange: return "\(limits) per minute"
        case .paceRangeSecondsPerKm:
            func pace(_ seconds: Double) -> String {
                guard let s = Int(exactly: seconds.rounded()) else { return seconds.formatted() }
                return String(format: "%d:%02d", s / 60, s % 60)
            }
            return pace(min(low, high)) + "–" + pace(max(low, high)) + " /km"
        case .heartRateZone: return nil
        }
    }

    var trainLabel: String {
        let amount = (goalValue ?? 0).formatted()
        switch goalKind {
        case .open: return "Open"
        case .timeSeconds:
            guard let seconds = Int(exactly: goalValue ?? 0), seconds >= 60 else { return "\(amount) sec" }
            let minutes = seconds / 60
            return seconds % 60 == 0 ? "\(minutes) min" : String(format: "%d:%02d", minutes, seconds % 60)
        case .distanceMeters:
            guard let metres = goalValue, metres >= 1000 else { return "\(amount) m" }
            return "\((metres / 1000).formatted()) km"
        case .energyKcal: return "\(amount) kcal"
        }
    }
}

extension StrengthExercise {
    var trainReps: String {
        minReps == maxReps ? "\(sets) × \(minReps)" : "\(sets) × \(minReps)–\(maxReps)"
    }
}
