// TrainDraft — Calendar weeks and editable prescriptions for Train.
// INVARIANT: Date keys are civil days. Copies get new identities and retain local times.
// WHY: The editor works on value copies until the entire change can be committed.

import Foundation
import BulkheadHealth

struct TrainWeek {
    let days: [String]
    let number: Int?

    // UTC is only a carrier for DatePicker and date arithmetic. The slot owns its zone.
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    init(day: String, program: TrainingProgram?, firstWeekday: Int = Calendar.current.firstWeekday) {
        let start: String
        if let program {
            let offset = Self.distance(from: program.startDay, to: day)
            let remainder = (offset % 7 + 7) % 7
            number = (offset - remainder) / 7 + 1
            start = Self.shift(day, by: -remainder)
        } else {
            let weekday = Self.calendar.component(.weekday, from: Self.date(day))
            start = Self.shift(day, by: -((weekday - firstWeekday + 7) % 7))
            number = nil
        }
        days = (0..<7).map { Self.shift(start, by: $0) }
    }

    static func date(_ key: String) -> Date {
        BulkheadHealthCodec.date(fromDayString: key, timeZone: .gmt) ?? .now
    }

    static func key(_ date: Date) -> String {
        BulkheadHealthCodec.dayString(from: date, timeZone: .gmt)
    }

    static func shift(_ day: String, by count: Int) -> String {
        calendar.date(byAdding: .day, value: count, to: date(day)).map(key) ?? day
    }

    private static func distance(from first: String, to last: String) -> Int {
        calendar.dateComponents([.day], from: date(first), to: date(last)).day ?? 0
    }

    static func copies(of slots: [TrainingSlot], count: Int) -> [TrainingSlot] {
        (0..<count).flatMap { week in
            slots.map { original in
                var copy = original
                copy.id = UUID()
                copy.seriesID = original.seriesID ?? original.id
                copy.day = shift(original.day, by: (week + 1) * 7)
                return copy
            }
        }
    }

    static func replacing(_ copy: TrainingSlot, original: TrainingSlot, with edit: TrainingSlot) -> TrainingSlot {
        // Preserve progression on future dates when the user only changed scheduling.
        var result = copy
        result.day = shift(copy.day, by: distance(from: original.day, to: edit.day))
        if edit.time != original.time { result.time = edit.time }
        if edit.programID != original.programID { result.programID = edit.programID }
        if edit.timeZone != original.timeZone { result.timeZone = edit.timeZone }
        if edit.title != original.title { result.title = edit.title }
        if edit.indoor != original.indoor { result.indoor = edit.indoor }
        if edit.notes != original.notes { result.notes = edit.notes }
        let kindChanged = edit.kind != original.kind
        if kindChanged { result.kind = edit.kind }
        if kindChanged || edit.goal != original.goal { result.goal = edit.goal }
        if kindChanged || edit.warmup != original.warmup { result.warmup = edit.warmup }
        if kindChanged || edit.cooldown != original.cooldown { result.cooldown = edit.cooldown }
        if kindChanged || edit.blocks != original.blocks { result.blocks = edit.blocks }
        if kindChanged || edit.distanceMeters != original.distanceMeters { result.distanceMeters = edit.distanceMeters }
        if kindChanged || edit.durationSeconds != original.durationSeconds { result.durationSeconds = edit.durationSeconds }
        if edit.exercises != original.exercises { result.exercises = edit.exercises }
        return result
    }
}

struct TrainStep {
    var name: String
    var goal: PlannedWorkoutStep.GoalKind
    var amount: Double
    var alert: PlannedWorkoutStep.AlertKind?
    var low: Double
    var high: Double

    init(_ step: PlannedWorkoutStep?) {
        name = step?.displayName ?? ""
        goal = step?.goalKind ?? .open
        amount = step?.goalValue ?? 0
        alert = step?.alertKind
        low = step?.alertMin ?? step?.alertMax ?? 0
        high = step?.alertMax ?? 0
    }

    var value: PlannedWorkoutStep {
        PlannedWorkoutStep(
            displayName: name.trimmed,
            goalKind: goal, goalValue: goal == .open ? nil : amount,
            alertKind: alert, alertMin: alert == nil ? nil : low,
            alertMax: alert == nil || alert == .heartRateZone ? nil : high
        )
    }
}

struct TrainBlock: Identifiable {
    let id = UUID()
    var iterations: Int
    var work: TrainStep
    var recovery: TrainStep
    var hasRecovery: Bool

    init(_ block: PlannedIntervalBlock) {
        iterations = block.iterations
        work = TrainStep(block.work)
        recovery = TrainStep(block.recovery ?? PlannedWorkoutStep(goalKind: .timeSeconds, goalValue: 90))
        hasRecovery = block.recovery != nil
    }

    var value: PlannedIntervalBlock {
        PlannedIntervalBlock(iterations: iterations, work: work.value, recovery: hasRecovery ? recovery.value : nil)
    }
}

struct TrainExercise: Identifiable {
    let id = UUID()
    var target: StrengthExercise
}

struct TrainDraft {
    var slot: TrainingSlot
    var goal: TrainStep
    var warmup: TrainStep
    var cooldown: TrainStep
    var hasWarmup: Bool
    var hasCooldown: Bool
    var blocks: [TrainBlock]
    var exercises: [TrainExercise]
    var distance: Double
    var duration: Double
    var notes: String

    init(_ slot: TrainingSlot) {
        self.slot = slot
        goal = TrainStep(slot.goal)
        warmup = TrainStep(slot.warmup ?? PlannedWorkoutStep(goalKind: .timeSeconds, goalValue: 600))
        cooldown = TrainStep(slot.cooldown ?? PlannedWorkoutStep(goalKind: .timeSeconds, goalValue: 300))
        hasWarmup = slot.warmup != nil
        hasCooldown = slot.cooldown != nil
        blocks = slot.blocks.map(TrainBlock.init)
        exercises = slot.exercises.map { TrainExercise(target: $0) }
        distance = slot.distanceMeters ?? 5000
        duration = slot.durationSeconds ?? 1800
        notes = slot.notes ?? ""
    }

    var value: TrainingSlot {
        var result = slot
        result.title = slot.title.trimmingCharacters(in: .whitespacesAndNewlines)
        result.notes = notes.trimmed
        let intervals = slot.kind == .custom
        let goalValue = goal.value
        result.goal = !slot.isStrength && slot.kind == .singleGoal && (slot.goal != nil || goalValue != PlannedWorkoutStep()) ? goalValue : nil
        result.warmup = intervals && hasWarmup ? warmup.value : nil
        result.cooldown = intervals && hasCooldown ? cooldown.value : nil
        result.blocks = intervals ? blocks.map(\.value) : []
        result.distanceMeters = slot.kind == .pacer ? distance : nil
        result.durationSeconds = slot.kind == .pacer ? duration : nil
        result.exercises = exercises.map(\.target)
        return result
    }
}

private extension String {
    var trimmed: String? {
        let text = trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}
