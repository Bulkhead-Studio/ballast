// TrainEditorTests — Calendar navigation, recurring sessions and prescription editing.
// INVARIANT: Programme dates are local day keys. Moving one occurrence preserves identity.
// WHY: Editing an agent-created week must leave other activities and copies intact.

import Foundation
import Testing
import BulkheadHealth
@testable import Ballast

@Test func trainingWeeksStartOnTheProgrammeAnchorAcrossYearBoundaries() {
    let block = TrainingProgram(name: "Winter", startDay: "2026-12-30", weeks: 8)
    let week = TrainWeek(day: "2027-01-05", program: block)
    #expect(week.number == 1)
    #expect(week.days.first == "2026-12-30")
    #expect(week.days.last == "2027-01-05")
    #expect(TrainWeek(day: "2027-01-06", program: block).number == 2)
    #expect(TrainWeek(day: "2026-12-29", program: block).days.first == "2026-12-23")
}

@Test func copyingAMixedWeekPreservesLocalTimesAndDistinctOccurrences() {
    let run = TrainingSlot(seriesID: UUID(), day: "2027-03-08", time: "07:00", timeZone: "America/New_York", title: "Easy")
    let lift = TrainingSlot(seriesID: UUID(), day: run.day, time: "18:00", timeZone: run.timeZone, title: "Lift",
                            activity: "strength_training", exercises: [StrengthExercise(name: "Row")])
    let copies = TrainWeek.copies(of: [run, lift], count: 7)
    #expect(copies.count == 14)
    #expect(Set(([run, lift] + copies).map(\.id)).count == 16)
    #expect(copies.filter { $0.day == "2027-03-15" }.map(\.time) == ["07:00", "18:00"])
    #expect(copies.allSatisfy { $0.timeZone == run.timeZone })
    #expect(copies.filter { $0.seriesID == lift.seriesID }.allSatisfy { $0.exercises == lift.exercises })
    #expect(copies.last?.day == "2027-04-26")
}

@Test func editingFutureRunsShiftsLocalDatesAndPreservesTheirIDs() {
    let run = TrainingSlot(seriesID: UUID(), day: "2026-12-31", time: "07:00", title: "Easy")
    let copy = TrainWeek.copies(of: [run], count: 1)[0]
    var edit = run
    edit.day = "2027-01-01"
    edit.title = "Intervals"
    let future = TrainWeek.replacing(copy, original: run, with: edit)
    #expect(future.id == copy.id)
    #expect(future.seriesID == run.seriesID)
    #expect(future.day == "2027-01-08")
    #expect(future.title == "Intervals")
}

@Test func runEditorPreservesStepDetailsAndRemovesObsoleteTargets() {
    let step = PlannedWorkoutStep(displayName: "Fast", goalKind: .distanceMeters, goalValue: 400,
                                  alertKind: .paceRangeSecondsPerKm, alertMin: 220, alertMax: 245)
    var edit = TrainStep(step)
    #expect(edit.value == step)
    edit.alert = nil
    edit.goal = .open
    #expect(edit.value == PlannedWorkoutStep(displayName: "Fast"))
}

@Test func editingAnExistingPrescriptionKeepsOrderGroupingAndUnits() {
    let lift = TrainingSlot(day: "2026-12-31", title: "Lower", activity: "strength_training", exercises: [
        StrengthExercise(name: "Squat", group: "A", sets: 4, minReps: 5, maxReps: 6, load: 100, unit: "lb", rpe: 7, restSeconds: 120),
        StrengthExercise(name: "Calf raise", group: "A")
    ])
    let run = TrainingSlot(day: lift.day, title: "Repeats", kind: .custom, warmup: PlannedWorkoutStep(), blocks: [
        PlannedIntervalBlock(iterations: 6, work: PlannedWorkoutStep(goalKind: .distanceMeters, goalValue: 400),
                             recovery: PlannedWorkoutStep(goalKind: .timeSeconds, goalValue: 90))
    ], cooldown: PlannedWorkoutStep(goalKind: .timeSeconds, goalValue: 300))
    #expect(TrainDraft(lift).value == lift)
    #expect(TrainDraft(run).value == run)
}

@Test func movingFutureSessionsDoesNotFlattenProgression() {
    let original = TrainingSlot(seriesID: UUID(), day: "2026-12-14", title: "Easy",
                                goal: PlannedWorkoutStep(goalKind: .timeSeconds, goalValue: 1800))
    var longer = TrainWeek.copies(of: [original], count: 1)[0]
    longer.goal = PlannedWorkoutStep(goalKind: .timeSeconds, goalValue: 2400)
    var moved = original
    moved.day = "2026-12-16"
    let future = TrainWeek.replacing(longer, original: original, with: moved)
    #expect(future.day == "2026-12-23")
    #expect(future.goal == longer.goal)
}

@Test func trainingTargetsUseReadableMinutesAndPreserveSubminuteDurations() {
    let easy = PlannedWorkoutStep(goalKind: .timeSeconds, goalValue: 1800)
    let jog = PlannedWorkoutStep(goalKind: .timeSeconds, goalValue: 90)
    let short = PlannedWorkoutStep(goalKind: .timeSeconds, goalValue: 30)
    #expect(easy.trainLabel == "30 min")
    #expect(jog.trainLabel == "1:30")
    #expect(short.trainLabel == "30 sec")
}

@Test func programmeOverviewCountsOnlyPlannedWorkAndTimedRuns() {
    let program = TrainingProgram(name: "Winter", startDay: "2027-03-10", timeZone: "America/New_York", weeks: 8)
    func entry(_ day: String) -> TrainingSlot {
        TrainingSlot(programID: program.id, day: day, timeZone: program.timeZone, title: "Run")
    }
    var intervals = entry("2027-03-16")
    intervals.kind = .custom
    intervals.warmup = .init(goalKind: .timeSeconds, goalValue: 240)
    intervals.blocks = [.init(iterations: 4, work: .init(goalKind: .timeSeconds, goalValue: 120),
                              recovery: .init(goalKind: .timeSeconds, goalValue: 60))]
    intervals.cooldown = .init(goalKind: .timeSeconds, goalValue: 240)
    var mixed = intervals
    mixed.id = UUID()
    mixed.cooldown = .init(goalKind: .distanceMeters, goalValue: 400)
    var pacer = entry("2027-03-17")
    pacer.kind = .pacer
    pacer.durationSeconds = 1800
    pacer.distanceMeters = 5000
    var outside = entry("2027-03-09")
    outside.goal = .init(goalKind: .timeSeconds, goalValue: 600)
    let block = TrainProgramme(program: program, entries: [intervals, mixed, pacer, outside].map(TrainingEntry.init))
    #expect(block.weeks.count == 8)
    #expect(block.weeks[0].seconds == 1200 && block.weeks[0].runs == 2 && block.weeks[0].untimed == 1)
    #expect(block.weeks[1].start == "2027-03-17" && block.weeks[1].seconds == 1800)
}

@Test func plannedTargetsNeverMergeNamesGymsOrLoadConventions() throws {
    let program = TrainingProgram(name: "Base", startDay: "2027-03-01", weeks: 6)
    var first = try #require(StrengthLibrary().variant("bench.db")?.prescription())
    first.stationID = UUID()
    first.warmups = [.init(count: 3)]
    var pair = first
    pair.pairTotal = true
    var other = first
    other.stationID = UUID()
    let legacy = StrengthExercise(name: first.name)
    let slot = TrainingSlot(programID: program.id, day: program.startDay, title: "Press", activity: "strength_training",
                            exercises: [first, pair, other, legacy, legacy])
    let rows = [slot] + TrainWeek.copies(of: [slot], count: 2)
    let block = TrainProgramme(program: program, entries: rows.map(TrainingEntry.init))
    #expect(block.weeks.map(\.sets) == [15,15,15,0,0,0])
    #expect(Set(block.targets.map(\.key)).count == 9)
    #expect(block.targets.filter { $0.key == block.targets[0].key }.map(\.week) == [1,2,3])
}
