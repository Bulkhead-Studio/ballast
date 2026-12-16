// PerformedStrength — Train's read-only projections of logged lifts and prescribed sets.
// INVARIANT: Count each set once for totals, then weight its primary and assisting muscles separately.
// WHY: Pins, anatomy and exercise details must explain the same logged work across recording apps.

import Foundation

public struct PerformedStrength: Sendable, Equatable {
    public struct Day: Sendable, Equatable {
        public fileprivate(set) var sets = 0
        public fileprivate(set) var volumeKg: Double?
    }

    public struct Point: Sendable, Equatable {
        public let day: String
        public let reps: Int
    }

    public struct Highlight: Sendable, Equatable {
        public let name: String
        public let weightKg: Double
        public let points: [Point]
    }

    public struct Contribution: Sendable, Hashable {
        public let day: String
        public let exercise: String
        public let assisting: Bool
        public var weight: Double { assisting ? MuscleVolumeEngine.secondarySetWeight : 1 }
    }

    public struct Anatomy: Sendable, Equatable {
        public private(set) var sets = 0
        public private(set) var mapped = 0
        public private(set) var breakdown: [MuscleGroup: [Contribution: Int]] = [:]
        public private(set) var scores: [MuscleGroup: Double] = [:]

        fileprivate init() {}

        /// A single prescription remains inspectable after completion or skipping.
        public init(slot: TrainingSlot, library: StrengthLibrary) {
            addPlan(slot, library: library)
        }

        fileprivate mutating func addPlan(_ slot: TrainingSlot, library: StrengthLibrary) {
            guard slot.isStrength else { return }
            for exercise in slot.exercises {
                let variant = library.variant(exercise.variantID)
                    ?? HevyExerciseMatcher.matchVariant(title: exercise.name, library: library)
                add(day: slot.day, exercise: exercise.name, primary: variant?.primaryMuscles ?? [],
                    secondary: variant?.secondaryMuscles ?? [], count: exercise.sets)
            }
        }

        fileprivate mutating func add(day: String, exercise: String, primary: [MuscleGroup],
                                      secondary: [MuscleGroup], count: Int) {
            guard count > 0 else { return }
            sets += count
            let direct = Set(primary)
            let assisting = Set(secondary).subtracting(direct)
            guard !direct.isEmpty || !assisting.isEmpty else { return }
            mapped += count
            for group in direct.union(assisting) {
                let key = Contribution(day: day, exercise: exercise, assisting: assisting.contains(group))
                breakdown[group, default: [:]][key, default: 0] += count
                scores[group, default: 0] += Double(count) * key.weight
            }
        }
    }

    public let throughDay: String
    public let days: [String: Day]
    public let week: Anatomy
    public let planned: Anatomy
    public let highlight: Highlight?
    public var weekSets: Int { week.sets }
    public var mappedSets: Int { week.mapped }

    public init(calendar: TrainingCalendar, hevyWorkouts: [HevyWorkoutRecord] = [],
                hevyTemplates: [String: HevyExerciseTemplate] = [:], fromDay: String,
                throughDay: String, timeZone: TimeZone = .current) {
        self.init(calendar: calendar, hevyWorkouts: hevyWorkouts, hevyTemplates: hevyTemplates,
                  fromDay: fromDay, throughDay: throughDay, timeZone: timeZone, programID: nil)
    }

    /// A program week includes the accepted targets, even on completed days.
    /// Match logged lifts only by linked session ID and the actual start in the program's zone.
    public init?(program: TrainingProgram, week: Int, calendar: TrainingCalendar,
                 hevyWorkouts: [HevyWorkoutRecord] = [], hevyTemplates: [String: HevyExerciseTemplate] = [:]) {
        guard (1...52).contains(week), week <= program.weeks,
              let start = TrainingDay.date(program.startDay), let zone = TimeZone(identifier: program.timeZone) else { return nil }
        var scoped = calendar
        scoped.entries = calendar.entries.filter {
            $0.slot.programID == program.id && $0.slot.isStrength && ($0.status == .planned || $0.status == .completed)
        }
        self.init(calendar: scoped, hevyWorkouts: hevyWorkouts, hevyTemplates: hevyTemplates,
                  fromDay: TrainingDay.shift(start, by: 7 * (week - 1)), throughDay: TrainingDay.shift(start, by: 7 * week - 1),
                  timeZone: zone, programID: program.id)
    }

    private init(calendar: TrainingCalendar, hevyWorkouts: [HevyWorkoutRecord],
                 hevyTemplates: [String: HevyExerciseTemplate], fromDay: String, throughDay: String,
                 timeZone: TimeZone, programID: UUID?) {
        self.throughDay = throughDay
        var civil = Calendar(identifier: .gregorian)
        civil.timeZone = timeZone
        let first = BulkheadHealthCodec.date(fromDayString: throughDay, timeZone: timeZone)
            .flatMap { civil.date(byAdding: .day, value: -6, to: $0) }
            .map { BulkheadHealthCodec.dayString(from: $0, timeZone: timeZone) } ?? throughDay
        var week = Anatomy(), planned = Anatomy()
        var days: [String: Day] = [:]
        var best: [Comparison: [String: Int]] = [:]
        MuscleVolumeEngine.forEachWorkout(calendar: calendar, hevyWorkouts: hevyWorkouts, hevyTemplates: hevyTemplates,
                                          fromDay: fromDay, throughDay: throughDay, programID: programID, timeZone: timeZone) { day, sets in
            var totals = days[day, default: Day()]
            totals.sets += sets.count
            for set in sets {
                if set.tonnageKg > 0 { totals.volumeKg = (totals.volumeKg ?? 0) + set.tonnageKg }
                if day >= first {
                    week.add(day: day, exercise: set.name, primary: set.primary, secondary: set.secondary, count: 1)
                }
                if let lift = set.result {
                    let key = Comparison(variant: lift.variant, name: set.name, weightKg: lift.weightKg)
                    let previous = best[key]?[day] ?? 0
                    if lift.reps > previous { best[key, default: [:]][day] = lift.reps }
                }
            }
            days[day] = totals
        }
        let library = calendar.strengthLibrary
        let plannedStart = programID == nil ? throughDay : fromDay
        for entry in calendar.entries where (plannedStart...throughDay).contains(entry.slot.day) {
            guard entry.status == .planned || (programID != nil && entry.status == .completed) else { continue }
            planned.addPlan(entry.slot, library: library)
        }
        self.days = days
        self.week = week
        self.planned = planned
        self.highlight = Self.comparison(best.filter { $0.value.keys.contains { $0 >= first } })
    }

    private struct Comparison: Hashable {
        let variant: String
        let name: String
        let weightKg: Double
    }

    // Compare only the same exercise variant at the same load on different days.
    private static func comparison(_ history: [Comparison: [String: Int]]) -> Highlight? {
        let candidates = history.filter { $0.value.count > 1 }
        guard let (key, daily) = candidates.max(by: { left, right in
            let a = left.value.keys.max() ?? "", b = right.value.keys.max() ?? ""
            if a != b { return a < b }
            if left.value.count != right.value.count { return left.value.count < right.value.count }
            if left.key.weightKg != right.key.weightKg { return left.key.weightKg < right.key.weightKg }
            if left.key.name != right.key.name { return left.key.name > right.key.name }
            return left.key.variant > right.key.variant
        }) else { return nil }
        let points = daily.map { Point(day: $0.key, reps: $0.value) }.sorted { $0.day < $1.day }
        return .init(name: key.name, weightKg: key.weightKg, points: points)
    }
}
