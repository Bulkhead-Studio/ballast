// MuscleVolume — Anatomical muscle-group taxonomy and deterministic fractional set-volume math.
// INVARIANT: Warm-ups and skipped sets never count as working volume. Primary = 1.0, secondary = 0.5 sets.
// WHY: Apple Health does not store exercises, sets, or muscle groups; Ballast derives volume from lift records.

import Foundation

public enum MuscleGroup: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case chest
    case frontDelts = "front_delts"
    case sideDelts = "side_delts"
    case rearDelts = "rear_delts"
    case triceps
    case lats
    case upperBack = "upper_back"
    case traps
    case biceps
    case forearms
    case quads
    case hamstrings
    case glutes
    case adductors
    case calves
    case lowerBack = "lower_back"
    case core

    public var id: String { rawValue }

    public enum Region: String, CaseIterable, Codable, Hashable, Sendable {
        case push, pull, legs, core

        public var displayName: String {
            switch self {
            case .push: "Push"
            case .pull: "Pull"
            case .legs: "Legs"
            case .core: "Core"
            }
        }
    }

    public var region: Region {
        switch self {
        case .chest, .frontDelts, .sideDelts, .triceps: .push
        case .lats, .upperBack, .rearDelts, .traps, .biceps, .forearms: .pull
        case .quads, .hamstrings, .glutes, .adductors, .calves, .lowerBack: .legs
        case .core: .core
        }
    }

    public var displayName: String {
        switch self {
        case .chest: "Chest"
        case .frontDelts: "Front Delts"
        case .sideDelts: "Side Delts"
        case .rearDelts: "Rear Delts"
        case .triceps: "Triceps"
        case .lats: "Lats"
        case .upperBack: "Upper Back"
        case .traps: "Traps"
        case .biceps: "Biceps"
        case .forearms: "Forearms"
        case .quads: "Quads"
        case .hamstrings: "Hamstrings"
        case .glutes: "Glutes"
        case .adductors: "Adductors"
        case .calves: "Calves"
        case .lowerBack: "Lower Back"
        case .core: "Core"
        }
    }

    /// Search aliases so querying "shoulders", "back", "arms", "legs" or "abs" matches naturally.
    public var searchTokens: [String] {
        switch self {
        case .chest: ["chest", "pecs", "pectorals"]
        case .frontDelts: ["front delts", "shoulders", "delts", "anterior delts"]
        case .sideDelts: ["side delts", "lateral delts", "shoulders", "delts"]
        case .rearDelts: ["rear delts", "posterior delts", "shoulders", "delts"]
        case .triceps: ["triceps", "arms"]
        case .lats: ["lats", "back"]
        case .upperBack: ["upper back", "back", "rhomboids", "mid back"]
        case .traps: ["traps", "trapezius", "upper back"]
        case .biceps: ["biceps", "arms"]
        case .forearms: ["forearms", "grip", "arms"]
        case .quads: ["quads", "quadriceps", "legs"]
        case .hamstrings: ["hamstrings", "hams", "legs"]
        case .glutes: ["glutes", "legs", "hips"]
        case .adductors: ["adductors", "inner thigh", "legs"]
        case .calves: ["calves", "legs"]
        case .lowerBack: ["lower back", "erectors", "back"]
        case .core: ["core", "abs", "abdominals"]
        }
    }
}

public struct MuscleVolumeEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: MuscleGroup { muscle }
    public let muscle: MuscleGroup
    public let directSets: Int
    public let indirectSets: Int
    public let effectiveSets: Double
    public let hardSets: Double
    public let tonnageKg: Double

    public init(
        muscle: MuscleGroup,
        directSets: Int,
        indirectSets: Int,
        effectiveSets: Double,
        hardSets: Double = 0,
        tonnageKg: Double = 0
    ) {
        self.muscle = muscle
        self.directSets = directSets
        self.indirectSets = indirectSets
        self.effectiveSets = effectiveSets
        self.hardSets = hardSets
        self.tonnageKg = tonnageKg
    }
}

public struct WeeklyMuscleVolumeReport: Codable, Equatable, Sendable {
    public let fromDay: String
    public let throughDay: String
    public let performed: [MuscleVolumeEntry]
    public let planned: [MuscleVolumeEntry]
    public let totalPerformedSets: Int
    public let totalPlannedSets: Int

    public init(
        fromDay: String,
        throughDay: String,
        performed: [MuscleVolumeEntry],
        planned: [MuscleVolumeEntry],
        totalPerformedSets: Int,
        totalPlannedSets: Int
    ) {
        self.fromDay = fromDay
        self.throughDay = throughDay
        self.performed = performed
        self.planned = planned
        self.totalPerformedSets = totalPerformedSets
        self.totalPlannedSets = totalPlannedSets
    }
}

public enum MuscleVolumeEngine: Sendable {
    private static let poundsToKilograms = 0.45359237
    public static let secondarySetWeight = 0.5

    /// Epley 1RM estimate for weighted rep sets (1–30 reps). Returns nil for invalid or zero loads.
    public static func estimatedOneRM(load: Double, reps: Int) -> Double? {
        guard load > 0, (1...30).contains(reps) else { return nil }
        if reps == 1 { return load }
        return (load * (1.0 + Double(reps) / 30.0) * 10.0).rounded() / 10.0
    }

    /// Computes primary (1.0) and secondary (0.5) working set volume for one completed or active lift.
    public static func workoutVolume(lift: LiftRecord, library: StrengthLibrary) -> [MuscleVolumeEntry] {
        volume(of: workingSets(lift: lift, library: library))
    }

    /// Computes primary (1.0) and secondary (0.5) working set volume for one Hevy logged workout.
    public static func workoutVolume(
        hevy: HevyWorkoutRecord,
        templates: [String: HevyExerciseTemplate] = [:],
        library: StrengthLibrary = StrengthLibrary()
    ) -> [MuscleVolumeEntry] {
        volume(of: workingSets(hevy: hevy, templates: templates, library: library))
    }

    private static func volume(of sets: [WorkingSet]) -> [MuscleVolumeEntry] {
        var accumulator = Accumulator()
        for set in sets { accumulator.add(set) }
        return accumulator.sortedEntries()
    }

    public static func plannedVolume(
        slot: TrainingSlot,
        library: StrengthLibrary = StrengthLibrary()
    ) -> [MuscleVolumeEntry] {
        guard slot.isStrength else { return [] }
        var accumulator = Accumulator()
        for exercise in slot.exercises {
            guard let variant = library.variant(exercise.variantID)
                ?? HevyExerciseMatcher.matchVariant(title: exercise.name, library: library) else { continue }
            let hard = isHardPrescription(exercise)
            accumulator.add(primary: variant.primaryMuscles, secondary: variant.secondaryMuscles,
                            sets: exercise.sets, hard: hard, tonnageKg: 0)
        }
        return accumulator.sortedEntries()
    }

    /// Computes planned and performed muscle-group set volume across civil days `[fromDay, throughDay]`.
    /// Merges native legacy lifts and synced Hevy workouts without double-counting linked sessions.
    public static func weeklyVolume(
        calendar: TrainingCalendar,
        hevyWorkouts: [HevyWorkoutRecord] = [],
        hevyTemplates: [String: HevyExerciseTemplate] = [:],
        fromDay: String,
        throughDay: String,
        programID: UUID? = nil,
        timeZone: TimeZone = .current
    ) -> WeeklyMuscleVolumeReport {
        let library = calendar.strengthLibrary
        var performed = Accumulator()
        var planned = Accumulator()
        var performedCount = 0
        var plannedCount = 0
        for entry in calendar.entries where entry.status != .cancelled && entry.status != .skipped && entry.slot.isStrength {
            guard entry.slot.day >= fromDay, entry.slot.day <= throughDay else { continue }
            if let programID, entry.slot.programID != programID { continue }
            for exercise in entry.slot.exercises {
                plannedCount += exercise.sets
                guard let variant = library.variant(exercise.variantID)
                    ?? HevyExerciseMatcher.matchVariant(title: exercise.name, library: library) else { continue }
                planned.add(primary: variant.primaryMuscles, secondary: variant.secondaryMuscles,
                            sets: exercise.sets, hard: isHardPrescription(exercise), tonnageKg: 0)
            }
        }
        forEachWorkout(calendar: calendar, hevyWorkouts: hevyWorkouts, hevyTemplates: hevyTemplates,
                       fromDay: fromDay, throughDay: throughDay, programID: programID, timeZone: timeZone) { _, sets in
            performedCount += sets.count
            for set in sets { performed.add(set) }
        }

        return WeeklyMuscleVolumeReport(
            fromDay: fromDay,
            throughDay: throughDay,
            performed: performed.sortedEntries(),
            planned: planned.sortedEntries(),
            totalPerformedSets: performedCount,
            totalPlannedSets: plannedCount
        )
    }

    /// A log adapter emits one value per confirmed set, even when the anatomy is unknown.
    struct WorkingSet {
        struct Result {
            let variant: String
            let weightKg: Double
            let reps: Int
        }
        let name: String
        let primary: [MuscleGroup]
        let secondary: [MuscleGroup]
        let hard: Bool
        let tonnageKg: Double
        let result: Result?
    }

    static func forEachWorkout(
        calendar: TrainingCalendar, hevyWorkouts: [HevyWorkoutRecord],
        hevyTemplates: [String: HevyExerciseTemplate], fromDay: String, throughDay: String,
        programID: UUID? = nil, timeZone: TimeZone, consume: (String, [WorkingSet]) -> Void
    ) {
        let library = calendar.strengthLibrary
        var sessions = Set<UUID>()
        var health = Set<UUID>()
        let programSessions = programID.map { pid in Set(calendar.entries.filter { $0.slot.programID == pid }.map(\.id)) }
        for entry in calendar.entries where entry.status != .cancelled && entry.status != .skipped && entry.slot.isStrength {
            guard let lift = entry.lift else { continue }
            let day = BulkheadHealthCodec.dayString(from: lift.startedAt, timeZone: timeZone)
            guard day >= fromDay, day <= throughDay else { continue }
            if let programID, entry.slot.programID != programID { continue }
            guard !sessions.contains(entry.id), !health.contains(lift.id),
                  entry.workoutID.map({ !health.contains($0) }) ?? true else { continue }
            let sets = workingSets(lift: lift, library: library)
            guard !sets.isEmpty else { continue }
            sessions.insert(entry.id)
            health.insert(lift.id)
            if let id = entry.workoutID { health.insert(id) }
            consume(day, sets)
        }

        // INVARIANT: A revision supersedes its older log even if the workout moved outside the requested dates.
        var remoteIDs = Set<String>()
        let newestFirst = hevyWorkouts.sorted {
            let a = $0.updatedAt ?? $0.endTime, b = $1.updatedAt ?? $1.endTime
            return a == b ? $0.id < $1.id : a > b
        }
        for workout in newestFirst {
            guard remoteIDs.insert(workout.id).inserted else { continue }
            let day = BulkheadHealthCodec.dayString(from: workout.startTime, timeZone: timeZone)
            guard day >= fromDay, day <= throughDay else { continue }
            if let sid = workout.linkedSessionID, sessions.contains(sid) { continue }
            if let hid = workout.linkedHealthWorkoutID, health.contains(hid) { continue }
            if let programSessions {
                guard let sid = workout.linkedSessionID, programSessions.contains(sid) else { continue }
            }
            let sets = workingSets(hevy: workout, templates: hevyTemplates, library: library)
            guard !sets.isEmpty else { continue }
            if let sid = workout.linkedSessionID { sessions.insert(sid) }
            if let hid = workout.linkedHealthWorkoutID { health.insert(hid) }
            consume(day, sets)
        }
    }

    private static func workingSets(lift: LiftRecord, library: StrengthLibrary) -> [WorkingSet] {
        lift.rows.compactMap { row in
            guard !row.isWarmup, let perf = row.performance, perf.segments.contains(where: { $0.count > 0 }) else { return nil }
            let exercise = row.exercise
            let variant = library.variant(exercise.variantID)
            let kg = variant.map { setTonnageKg(exercise: exercise, performance: perf, variant: $0) } ?? 0
            var result: WorkingSet.Result?
            if let variant, variant.measure == .reps, perf.setKind == .normal, kg > 0, perf.segments.count == 1,
               let seg = perf.segments.first, let load = seg.load {
                let key = "native/\(variant.id)/\(exercise.stationID?.uuidString ?? "")/\(exercise.pairTotal == true)"
                result = .init(variant: key, weightKg: load * (exercise.unit == "lb" ? poundsToKilograms : 1), reps: seg.count)
            }
            return WorkingSet(name: exercise.name, primary: variant?.primaryMuscles ?? [],
                              secondary: variant?.secondaryMuscles ?? [],
                              hard: isHardEffort(perf.effort, setKind: perf.setKind), tonnageKg: kg, result: result)
        }
    }

    private static func workingSets(
        hevy: HevyWorkoutRecord, templates: [String: HevyExerciseTemplate], library: StrengthLibrary
    ) -> [WorkingSet] {
        var result: [WorkingSet] = []
        for exercise in hevy.exercises {
            let (primary, secondary) = resolveMuscles(for: exercise, templates: templates, library: library)
            let templateID = exercise.exerciseTemplateId
            let assisted = templates[templateID]?.usesAssistance == true
            for set in exercise.sets where set.isPerformed {
                var best: WorkingSet.Result?
                if set.type == .normal, let reps = set.reps, reps > 0, let weight = set.weightKg, weight > 0,
                   !templateID.isEmpty, !assisted {
                    best = .init(variant: "hevy/\(templateID)", weightKg: weight, reps: reps)
                }
                result.append(WorkingSet(name: exercise.title, primary: primary, secondary: secondary,
                                         hard: set.type == .failure || (set.rpe ?? 0) >= 7,
                                         tonnageKg: assisted ? 0 : set.tonnageKg, result: best))
            }
        }
        return result
    }

    private static func resolveMuscles(
        for exercise: HevyLoggedExercise,
        templates: [String: HevyExerciseTemplate],
        library: StrengthLibrary
    ) -> (primary: [MuscleGroup], secondary: [MuscleGroup]) {
        if let variant = HevyExerciseMatcher.matchVariant(title: exercise.title, library: library) {
            return (variant.primaryMuscles, variant.secondaryMuscles)
        }
        if let template = templates[exercise.exerciseTemplateId] {
            let primary = HevyExerciseMatcher.muscleGroups(fromHevySlug: template.primaryMuscleGroup)
            let secondary = template.secondaryMuscleGroups.flatMap { HevyExerciseMatcher.muscleGroups(fromHevySlug: $0) }
            if !primary.isEmpty || !secondary.isEmpty {
                return (primary, secondary)
            }
        }
        return ([], [])
    }

    private static func isHardEffort(_ effort: SetEffort?, setKind: LiftSetKind = .normal) -> Bool {
        if setKind == .failure { return true }
        return switch effort {
        case .rpe(let value): value >= 7.0
        case .rir(let value): value <= 3.0
        case nil: false
        }
    }

    private static func isHardPrescription(_ exercise: StrengthExercise) -> Bool {
        if let rpe = exercise.rpe { return rpe >= 7.0 }
        if let rir = exercise.rir { return rir <= 3.0 }
        return false
    }

    private static func setTonnageKg(
        exercise: StrengthExercise,
        performance: SetPerformance,
        variant: LiftVariant
    ) -> Double {
        guard variant.measure != .seconds, variant.kind != .bodyweight, variant.kind != .assistance else { return 0 }
        let unitFactor = exercise.unit == "lb" ? poundsToKilograms : 1.0
        let pairMultiplier: Double = (variant.kind == .dumbbell && variant.measure == .reps && exercise.pairTotal != true) ? 2.0 : 1.0
        var total = 0.0
        for seg in performance.segments {
            guard let load = seg.load, load > 0, seg.count > 0 else { continue }
            total += load * unitFactor * pairMultiplier * Double(seg.count)
        }
        return total
    }

    private struct Bucket {
        var direct = 0
        var indirect = 0
        var hard = 0.0
        var tonnage = 0.0
    }

    private struct Accumulator {
        private var buckets: [MuscleGroup: Bucket] = [:]

        mutating func add(_ set: WorkingSet) {
            add(primary: set.primary, secondary: set.secondary, sets: 1, hard: set.hard, tonnageKg: set.tonnageKg)
        }

        mutating func add(
            primary: [MuscleGroup],
            secondary: [MuscleGroup],
            sets: Int,
            hard: Bool,
            tonnageKg: Double
        ) {
            guard sets > 0 else { return }
            let primarySet = Set(primary)
            for muscle in primarySet {
                var b = buckets[muscle, default: Bucket()]
                b.direct += sets
                if hard { b.hard += Double(sets) }
                b.tonnage += tonnageKg
                buckets[muscle] = b
            }
            for muscle in Set(secondary).subtracting(primarySet) {
                var b = buckets[muscle, default: Bucket()]
                b.indirect += sets
                if hard { b.hard += Double(sets) * MuscleVolumeEngine.secondarySetWeight }
                buckets[muscle] = b
            }
        }

        func sortedEntries() -> [MuscleVolumeEntry] {
            buckets.map { muscle, b in
                MuscleVolumeEntry(
                    muscle: muscle,
                    directSets: b.direct,
                    indirectSets: b.indirect,
                    effectiveSets: Double(b.direct) + Double(b.indirect) * MuscleVolumeEngine.secondarySetWeight,
                    hardSets: b.hard,
                    tonnageKg: (b.tonnage * 10.0).rounded() / 10.0
                )
            }
            .sorted { lhs, rhs in
                if lhs.effectiveSets != rhs.effectiveSets { return lhs.effectiveSets > rhs.effectiveSets }
                if lhs.directSets != rhs.directSets { return lhs.directSets > rhs.directSets }
                return lhs.muscle.rawValue < rhs.muscle.rawValue
            }
        }
    }
}
