// PerformedStrengthTests — Fixtures for the Train map, trend pins and same-load highlights.
// INVARIANT: Replaying the same workout must never add sets, including when it has two IDs.
// WHY: Keep muscle attribution auditable down to a dated exercise.

import Foundation
import Testing
@testable import BulkheadHealth

private func session(_ id: String, _ day: String, _ exercises: [HevyLoggedExercise],
                     health: UUID? = nil, updated: Date? = nil) throws -> HevyWorkoutRecord {
    let start = try #require(BulkheadHealthCodec.parseISO8601("\(day)T12:00:00Z"))
    return .init(id: id, title: "Lift", startTime: start, endTime: start.addingTimeInterval(3600),
                 updatedAt: updated, exercises: exercises, linkedHealthWorkoutID: health)
}

private func movement(_ title: String, _ reps: [Int], kg: Double = 80) -> HevyLoggedExercise {
    .init(index: 0, title: title, exerciseTemplateId: title, sets: reps.enumerated().map {
        HevyLoggedSet(index: $0.offset, weightKg: kg, reps: $0.element)
    })
}

@Test func weekAndMusclesCountEachConfirmedSetOnce() throws {
    let health = UUID()
    let movements = [
        movement("Barbell bench press", [7, 6, 6, 6]),
        movement("Incline bench press", [10, 10, 9], kg: 24),
        movement("Triceps pressdown", [12, 12, 11], kg: 25)
    ]
    let current = try session("1", "2026-12-11", movements, health: health,
                              updated: .init(timeIntervalSince1970: 1_900_000_000))
    let copy = try session("copy", "2026-12-11", movements, health: health)
    let earlier = try session("1", "2026-12-11", [movement("Barbell bench press", [2])], health: health)
    let previous = try session("old", "2026-12-08", [movement("Barbell bench press", [6, 5])])
    let unrelated = try session("2", "2026-12-11", [movement("Unknown exercise", [8])])
    let logs = [copy, previous, unrelated, earlier, current, current]
    let read = PerformedStrength(calendar: .init(), hevyWorkouts: logs, fromDay: "2026-12-01",
                                 throughDay: "2026-12-15", timeZone: .gmt)
    #expect(read.weekSets == 11)
    #expect(read.mappedSets == 10)
    #expect(read.week.scores[.triceps] == 6.5)
    #expect(read.week.breakdown[.triceps]?.count == 3)
    #expect(read.days["2026-12-11"]?.volumeKg == 4211)
    let highlight = try #require(read.highlight)
    #expect(highlight.weightKg == 80)
    #expect(highlight.points.map(\.reps) == [6, 7])
    let report = MuscleVolumeEngine.weeklyVolume(calendar: .init(), hevyWorkouts: logs,
                                                 fromDay: "2026-12-09", throughDay: "2026-12-15", timeZone: .gmt)
    #expect(report.totalPerformedSets == read.weekSets)
    #expect(report.performed.first { $0.muscle == .triceps }?.effectiveSets == 6.5)
}

@Test func incompleteRecordsAndPrescriptionsStayOutOfLoggedValues() throws {
    var calendar = TrainingCalendar()
    let bench = try #require(calendar.strengthLibrary.variant("bench.bar")?.prescription())
    let entry = TrainingEntry(slot: .init(day: "2026-12-15", title: "Press", activity: "strength_training", exercises: [bench]))
    calendar.entries = [entry]
    let log = try session("1", "2026-12-15", [
        .init(index: 0, title: "Barbell bench press", exerciseTemplateId: "bench", sets: [
            .init(index: 0, type: .warmup, weightKg: 40, reps: 10),
            .init(index: 1, weightKg: 90, reps: 0)
        ]),
        .init(index: 1, title: "Plank", exerciseTemplateId: "core", sets: [.init(index: 0, durationSeconds: 30)])
    ])
    let read = PerformedStrength(calendar: calendar, hevyWorkouts: [log], fromDay: "2026-12-09",
                                 throughDay: "2026-12-15", timeZone: .gmt)
    #expect(log.workingSetCount == 1)
    #expect(read.weekSets == 1)
    #expect(read.days["2026-12-15"]?.volumeKg == nil)
    #expect(read.week.scores[.chest] == nil)
    #expect(read.planned.scores[.chest] == Double(bench.sets))
    #expect(read.week.scores[.core] == 1)
    #expect(read.highlight == nil)
    #expect(HevyExerciseMatcher.mapHevyMuscle("abductors").isEmpty)
    #expect(HevyExerciseMatcher.mapHevyMuscle("adductors") == [.adductors])
}

@Test(arguments: [TrainingStatus.skipped, .completed])
func sessionMapKeepsOnlyItsPrescribedWorkingSets(_ status: TrainingStatus) throws {
    var calendar = TrainingCalendar()
    let library = calendar.strengthLibrary
    let day = "2026-12-15"
    var top = try #require(library.variant("bench.bar")?.prescription())
    top.sets = 1
    top.load = 90
    top.warmups = [.init(count: 10, load: 40), .init(count: 5, load: 60)]
    let backoff = StrengthExercise(name: top.name, sets: 2, load: 75)
    let custom = StrengthExercise(name: "Unmapped movement", sets: 4)
    var selected = TrainingEntry(slot: .init(day: day, title: "Press", activity: "strength_training",
                                             exercises: [top, backoff, custom]))
    selected.status = status
    let other = TrainingEntry(slot: .init(day: day, title: "Legs", activity: "strength_training",
                                          exercises: [.init(name: "Back squat", sets: 5)]))
    calendar.entries = [selected, other]
    let today = PerformedStrength(calendar: calendar, fromDay: day, throughDay: day, timeZone: .gmt)
    #expect(today.planned.sets == 5)
    #expect(today.planned.scores[.quads] == 5)

    let map = PerformedStrength.Anatomy(slot: selected.slot, library: library)
    #expect(map.sets == 7)
    #expect(map.mapped == 3)
    #expect(map.scores == [.chest: 3, .triceps: 1.5, .frontDelts: 1.5])
    #expect(map.breakdown[.triceps] == [.init(day: day, exercise: top.name, assisting: true): 3])
}

@Test func unmappedPrescriptionRetainsWorkingSetCount() {
    let slot = TrainingSlot(day: "2026-12-15", title: "Custom", activity: "strength_training",
                            exercises: [.init(name: "Unmapped movement", sets: 2)])
    let map = PerformedStrength.Anatomy(slot: slot, library: .init())
    #expect(map.sets == 2)
    #expect(map.mapped == 0)
    #expect(map.scores.isEmpty)
}

@Test func linkedLegacyRowsAndImportedResultsRemainOneLift() throws {
    var calendar = TrainingCalendar()
    let bench = try #require(calendar.strengthLibrary.variant("bench.bar")?.prescription())
    let slot = TrainingSlot(day: "2026-12-11", title: "Bench", activity: "strength_training", exercises: [bench])
    calendar.entries = [.init(slot: slot)]
    let date = try #require(BulkheadHealthCodec.date(fromDayString: slot.day, timeZone: .gmt))
    try calendar.performLift(.init(sessionID: slot.id, revision: 0, action: .start), now: date)
    let target = try #require(calendar.entries[0].lift?.next)
    try calendar.performLift(.init(sessionID: slot.id, revision: calendar.revision,
                                   action: .recordSet(target.id, .init(segments: [.init(load: 80, count: 6)]))), now: date)
    var linked = try session("1", slot.day, [movement("Barbell bench press", [6])])
    linked.linkedSessionID = slot.id
    let read = PerformedStrength(calendar: calendar, hevyWorkouts: [linked], fromDay: "2026-12-09",
                                 throughDay: "2026-12-15", timeZone: .gmt)
    #expect(read.weekSets == 1)
    #expect(read.days[slot.day]?.volumeKg == 480)
    #expect(read.week.scores[.triceps] == 0.5)
}

@Test func assistanceIsNotWeightLiftedAndOldWorkoutsCannotWinThisWeek() throws {
    let exercise = movement("Assisted pull-up", [8], kg: 20)
    let logs = try ["2026-12-07","2026-12-08"].map { try session($0, $0, [exercise]) }
    for kind in ["assisted_bodyweight_reps", "bodyweight_assisted_reps"] {
        let template = HevyExerciseTemplate(id: exercise.exerciseTemplateId, title: exercise.title, type: kind)
        let templates = [template.id: template]
        let snapshot = PerformedStrength(calendar: .init(), hevyWorkouts: logs, hevyTemplates: templates,
                                         fromDay: "2026-12-01", throughDay: "2026-12-08", timeZone: .gmt)
        #expect(snapshot.weekSets == 2 && snapshot.highlight == nil)
        #expect(snapshot.days["2026-12-08"]?.volumeKg == nil)
        #expect(logs[0].totalTonnageKg(templates: templates) == 0)
    }
    let stale = PerformedStrength(calendar: .init(), hevyWorkouts: logs, fromDay: "2026-12-01",
                                  throughDay: "2026-12-15", timeZone: .gmt)
    #expect(stale.highlight == nil)
}
