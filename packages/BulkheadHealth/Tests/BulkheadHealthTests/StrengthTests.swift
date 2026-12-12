// StrengthTests — Bound inventory math, identity, execution order and rollback.
// INVARIANT: Guesses, substitutions and skipped targets are never performed reps.
// WHY: A partial attempt can invalidate progression even when other sets match.

import Testing
import Foundation
@testable import BulkheadHealth

@Test func finiteInventoryAndStableVariants() throws {
    let bar = GymStation(gym: "West", name: "Bar", kind: .barbell, weights: [20, 10, 2.5], base: 20)
    #expect(try bar.loads() == [20, 25, 40, 45, 60, 65, 80, 85])
    var stack = GymStation(gym: "West", name: "Cable", kind: .stack, base: 5, step: 5, limit: 16)
    #expect(try stack.loads() == [5, 10, 15])
    stack.step = 0
    #expect(throws: TrainingError.self) { try stack.loads() }
    let rack = GymStation(gym: "East", name: "Rack", kind: .dumbbell, weights: [20, 25])
    #expect(try rack.loads(pairTotal: true) == [40, 50])
    var library = StrengthLibrary()
    library.stations = [bar, rack]
    let custom = LiftVariant(UUID().uuidString, "Bay 2", "Pull", .stack, aliases: ["low row"])
    library.custom.append(custom)
    #expect(library.search("low row").first == custom)
    #expect(library.search("row", gym: "East").first?.kind == .dumbbell)
    #expect(library.search("rdl", gym: "West").first?.kind == .barbell)
    library.favorites.insert("row.stack")
    #expect(library.search("row").first?.id == "row.stack")
    let legacy = try JSONDecoder().decode(StrengthExercise.self, from: Data(#"{"name":"Row"}"#.utf8))
    #expect(legacy.variantID == nil)
    #expect(TrainingCalendar().suggestion(for: legacy) == nil)
}

@Test func supersetAndSwapKeepOriginalWork() throws {
    var a = try #require(StrengthLibrary().variant("pushup")?.prescription())
    var b = try #require(StrengthLibrary().variant("pullup")?.prescription())
    a.group = "A"
    b.group = "A"
    b.sets = 2
    let slot = TrainingSlot(day: "2027-02-01", title: "Pair", activity: "strength_training", exercises: [a, b])
    var calendar = TrainingCalendar()
    calendar.entries = [.init(slot: slot)]
    func apply(_ action: LiftAction) throws {
        try calendar.performLift(.init(sessionID: slot.id, revision: calendar.revision, action: action), now: Date())
    }
    try apply(.start)
    try apply(.record(.init(segments: [.init(count: 3)], warmup: true)))
    try apply(.record(.init(segments: [.init(count: 10)])))
    #expect(calendar.entries[0].lift?.next?.index == 1)
    try apply(.record(.init(segments: [.init(count: 8), .init(count: 4)])))
    try apply(.swap(b))
    try apply(.record(.init(segments: [.init(count: 0, misses: 1)])))
    try apply(.skip)
    #expect(calendar.entries[0].lift?.next?.round == 3)
    try apply(.undo)
    #expect(calendar.entries[0].lift?.next?.index == 1)
    try apply(.skip)
    try apply(.record(.init(segments: [.init(count: 6)])))
    try apply(.finish(effort: nil))
    let log = try #require(calendar.entries[0].lift)
    #expect(log.rows.map(\.exercise.variantID) == ["pushup", "pushup", "pullup", "pullup", "pullup", "pullup"])
    #expect(log.rows[2].performance?.segments.count == 2)
    #expect(log.rows[4].performance == nil)
    #expect(log.restUntil == nil)
    #expect(throws: TrainingError.self) { try apply(.record(.init(segments: [.init(count: 1)]))) }
}

@Test func effortAndLoadDirectionRemainSpecificToStationAndVariant() throws {
    let stack = GymStation(gym: "West", name: "Assist", kind: .assistance, base: 0, step: 2, limit: 50)
    let other = GymStation(gym: "East", name: "Assist", kind: .assistance, base: 0, step: 2, limit: 50)
    var library = StrengthLibrary()
    library.stations = [stack, other]
    var target = try #require(library.variant("pullup.assisted")?.prescription(at: stack))
    target.sets = 1
    target.load = 40
    target.rir = 2
    let lift = TrainingSlot(day: "2027-03-08", title: "Assisted", activity: "strength_training", exercises: [target])
    var calendar = TrainingCalendar()
    calendar.library = library
    calendar.entries = [.init(slot: lift)]
    func apply(_ action: LiftAction) throws {
        try calendar.performLift(.init(sessionID: lift.id, revision: calendar.revision, action: action), now: Date())
    }
    try apply(.start)
    #expect(throws: TrainingError.self) { try apply(.record(.init(segments: [.init(count: 0)]))) }
    #expect(throws: TrainingError.self) { try apply(.finish(effort: nil)) }
    let segment = SetSegment(load: 40, count: 10)
    try apply(.record(.init(segments: [segment])))
    try apply(.finish(effort: 6))
    #expect(calendar.suggestion(for: target)?.kind == .hold)
    let log = try #require(calendar.entries[0].lift)
    #expect(log.rows.first?.performance?.effort == nil)
    #expect(calendar.entries[0].strengthMetadata?.effortScore == 6)
    #expect(calendar.entries[0].strengthMetadata?.externalUUID == log.id)
    let id = try #require(log.rows.first?.id)
    try apply(.correct(id, .init(segments: [segment], effort: .rir(0))))
    #expect(calendar.suggestion(for: target)?.kind == .hold)
    try apply(.correct(id, .init(segments: [segment], effort: .rir(2))))
    #expect(calendar.suggestion(for: target)?.load == 38)
    var changed = target
    changed.rir = 4
    #expect(calendar.suggestion(for: changed)?.kind == .hold)
    changed = target
    changed.stationID = other.id
    #expect(calendar.previousWork(for: changed).isEmpty)
    changed.stationID = stack.id
    changed.variantID = "dip.assisted"
    #expect(calendar.previousWork(for: changed).isEmpty)
    try apply(.undo)
    #expect(calendar.suggestion(for: target)?.kind == .hold)
}

@Test func unilateralAndTimedWorkKeepTheirUnits() throws {
    let station = GymStation(gym: "West", name: "Rack", kind: .dumbbell, weights: [20, 21])
    var library = StrengthLibrary()
    library.stations = [station]
    var row = try #require(library.variant("row.db")?.prescription(at: station))
    row.sets = 1
    row.load = 20
    var timed = try #require(library.variant("plank")?.prescription())
    timed.sets = 1
    timed.seconds = 30
    let slot = TrainingSlot(day: "2027-03-10", title: "Row", activity: "strength_training", exercises: [row, timed])
    var calendar = TrainingCalendar()
    calendar.library = library
    calendar.entries = [.init(slot: slot)]
    func apply(_ action: LiftAction) throws {
        try calendar.performLift(.init(sessionID: slot.id, revision: calendar.revision, action: action), now: Date())
    }
    try apply(.start)
    #expect(throws: TrainingError.self) { try apply(.record(.init(segments: [.init(load: 20, count: 10)]))) }
    try apply(.record(.init(segments: [.init(load: 20, count: 10, side: .left),
                                        .init(load: 20, count: 8, side: .right)], effort: .rir(2))))
    #expect(throws: TrainingError.self) { try apply(.record(.init(segments: [.init(count: 30, partials: 1)]))) }
    try apply(.record(.init(segments: [.init(count: 30)], effort: .rpe(8.5))))
    try apply(.finish(effort: nil))
    #expect(calendar.suggestion(for: row)?.count == 9)
    #expect(calendar.suggestion(for: timed)?.kind == .hold)
    #expect(calendar.previousWork(for: timed).first?.performance?.effort == .rpe(8.5))
}

@Test func inventoryChangesBlockNewTargetsButPreserveMoves() throws {
    var library = StrengthLibrary()
    let rack = GymStation(gym: "West", name: "Rack", kind: .dumbbell, weights: [20, 25])
    library.stations = [rack]
    var exercise = try #require(library.variant("bench.db")?.prescription(at: rack))
    exercise.load = 20
    let slot = TrainingSlot(day: "2027-02-10", title: "Press", activity: "strength_training", exercises: [exercise])
    var calendar = TrainingCalendar()
    calendar.library = library
    calendar.entries = [.init(slot: slot)]
    calendar.library?.stations[0].weights = [25]
    let move = try calendar.reschedule(slot.id, to: "2027-02-12", shiftRemaining: false)
    #expect(move == [.move(slot.id, day: "2027-02-12", time: nil)])
    var new = slot
    new.id = UUID()
    #expect(throws: TrainingError.self) {
        try calendar.applying(.init(id: UUID(), baseRevision: 0, actions: [.put(new)]), agentID: "coach", now: Date())
    }
}

@Test func skippingSpecificWarmupsAndFutureWorkNeverChangesThePrescription() throws {
    var press = try #require(StrengthLibrary().variant("bench.db")?.prescription())
    press.load = 20
    press.sets = 2
    press.group = "A"
    press.transitionSeconds = 0
    press.warmups = [.init(count: 8, load: 10, restSeconds: 45), .init(count: 4, load: 15)]
    var row = try #require(StrengthLibrary().variant("row.stack")?.prescription())
    row.group = "A"
    row.sets = 2
    row.restSeconds = 120
    let template = TrainingSlot(day: "2027-02-01", title: "Pair", activity: "strength_training", exercises: [press, row])
    var nextWeek = template
    nextWeek.id = UUID()
    nextWeek.day = "2027-02-08"
    var calendar = TrainingCalendar()
    calendar.entries = [.init(slot: template), .init(slot: nextWeek)]
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    func perform(_ action: LiftAction) throws {
        let op = LiftOperation(sessionID: template.id, revision: calendar.revision, action: action)
        try calendar.performLift(op, now: start)
        try calendar.performLift(op, now: start.addingTimeInterval(60))
    }
    try perform(.start)
    let pending = try #require(calendar.entries.first?.lift?.remaining)
    #expect(pending.map(\.index) == [0, 0, 0, 1, 0, 1])
    #expect(pending[0].exercise.load == 10 && pending[0].exercise.minReps == 8)
    try perform(.skip)
    let skipped = try #require(calendar.entries.first?.lift?.rows.first)
    #expect(skipped.isWarmup && skipped.performance == nil)
    #expect(calendar.entries[0].lift?.next == pending[1])
    try perform(.undo)
    try perform(.record(.init(segments: [.init(load: 10, count: 8)], warmup: true)))
    let deadline = start.addingTimeInterval(45)
    #expect(calendar.entries[0].lift?.restUntil == deadline)
    try perform(.skipSet(pending[4].id))
    #expect(calendar.entries[0].lift?.restUntil == deadline)
    #expect(throws: TrainingError.self) { try perform(.skipSet(pending[4].id)) }
    try perform(.skipSet(pending[1].id))
    let data = try BulkheadHealthCodec.makeEncoder().encode(calendar)
    calendar = try BulkheadHealthCodec.makeDecoder().decode(TrainingCalendar.self, from: data)
    #expect(calendar.entries[0].lift?.next == pending[2])
    #expect(throws: TrainingError.self) { try perform(.record(.init(segments: [.init(count: 0)]))) }
    try perform(.record(.init(segments: [.init(load: 20, count: 0, misses: 1)])))
    #expect(calendar.entries[0].lift?.restUntil == nil)
    try perform(.record(.init(segments: [.init(load: 40, count: 8)])))
    #expect(calendar.entries[0].lift?.restUntil == start.addingTimeInterval(120))
    #expect(calendar.entries[0].lift?.next == pending[5])
    let workSkip = try #require(calendar.entries[0].lift?.rows[1])
    try perform(.restoreSkip(workSkip.id))
    #expect(calendar.entries[0].lift?.next == pending[4])
    try perform(.skip)
    try perform(.skip)
    try perform(.finish(effort: nil))
    let finished = try #require(calendar.entries[0].lift)
    #expect(finished.plan == template.exercises && finished.matches(calendar.entries[0]))
    #expect(finished.rows.filter { $0.isWarmup && $0.performance == nil }.count == 1)
    #expect(finished.rows.filter { $0.performance == nil }.count == 3)
    #expect(finished.rows.filter { $0.performance?.segments.first?.misses == 1 }.count == 1)
    #expect(calendar.entries.map(\.slot) == [template, nextWeek])
    #expect(throws: TrainingError.self) { try perform(.restoreSkip(workSkip.id)) }
}

@Test func plannedWarmupsUseTheSameStationAndUnits() throws {
    var library = StrengthLibrary()
    let rack = GymStation(gym: "East", name: "Dumbbells", kind: .dumbbell, weights: [10, 20])
    library.stations = [rack]
    var press = try #require(library.variant("bench.db")?.prescription(at: rack))
    press.warmups = [.init(count: 5, load: 15)]
    #expect(throws: TrainingError.self) { try library.validate(press) }
    press.warmups = [.init(count: 5, load: 10)]
    try library.validate(press)
    press.warmups = [.init(count: 0)]
    #expect(throws: TrainingError.self) { try library.validate(press) }
}

@Test func swappingCannotSilentlyEraseASkippedWarmup() throws {
    let library = StrengthLibrary()
    var press = try #require(library.variant("pushup")?.prescription())
    press.warmups = [.init(count: 3), .init(count: 5)]
    let slot = TrainingSlot(day: "2027-02-01", title: "Pair", activity: "strength_training", exercises: [press])
    var calendar = TrainingCalendar()
    calendar.entries = [.init(slot: slot)]
    func perform(_ action: LiftAction) throws {
        try calendar.performLift(.init(sessionID: slot.id, revision: calendar.revision, action: action), now: Date())
    }
    try perform(.start)
    try perform(.skip)
    let skip = try #require(calendar.entries.first?.lift?.rows.first)
    try perform(.swap(try #require(library.variant("pullup")?.prescription())))
    #expect(throws: TrainingError.self) { try perform(.restoreSkip(skip.id)) }
    #expect(calendar.entries.first?.lift?.rows == [skip])
    try perform(.undo)
    try perform(.restoreSkip(skip.id))
    #expect(calendar.entries.first?.lift?.next?.isWarmup == true)
}

@Test func targetingAnotherRowAndFinishingEarlyPreservePlannedAndActualValues() throws {
    let exercise = try #require(StrengthLibrary().variant("pushup")?.prescription())
    let slot = TrainingSlot(day: "2027-04-03", title: "Lift", activity: "strength_training", exercises: [exercise])
    var calendar = TrainingCalendar()
    calendar.entries = [.init(slot: slot)]
    func apply(_ action: LiftAction) throws {
        let op = LiftOperation(sessionID: slot.id, revision: calendar.revision, action: action)
        try calendar.performLift(op, now: .now)
        try calendar.performLift(op, now: .now)
    }
    try apply(.start)
    let third = try #require(calendar.entries[0].lift?.remaining.last)
    let result = SetPerformance(segments: [.init(count: 0, misses: 1)])
    try apply(.recordSet(third.id, result))
    #expect(throws: TrainingError.self) { try apply(.recordSet(third.id, result)) }
    #expect(calendar.entries[0].lift?.next?.round == 1)
    try apply(.finishEarly(effort: 6))
    let saved = try #require(calendar.entries[0].lift)
    #expect(saved.rows.count == 3 && saved.rows.compactMap(\.performance) == [result])
    #expect(saved.plan == slot.exercises && saved.matches(calendar.entries[0]))
    #expect(calendar.comparableWork(for: exercise) == [saved.rows])
}

@Test func aSkippedPartnerChangesTheRoundTimerWithoutRestartingIt() throws {
    var push = try #require(StrengthLibrary().variant("pushup")?.prescription())
    push.group = "A"
    push.restSeconds = 120
    push.transitionSeconds = 10
    var pull = try #require(StrengthLibrary().variant("pullup")?.prescription())
    pull.group = "A"
    let slot = TrainingSlot(day: "2027-04-03", title: "Lift", activity: "strength_training", exercises: [push, pull])
    var calendar = TrainingCalendar()
    calendar.entries = [.init(slot: slot)]
    let start = Date()
    func apply(_ action: LiftAction, delay: Double = 0) throws {
        try calendar.performLift(.init(sessionID: slot.id, revision: calendar.revision, action: action),
                                 now: start.addingTimeInterval(delay))
    }
    try apply(.start)
    let first = try #require(calendar.entries[0].lift?.next)
    #expect(calendar.entries[0].lift?.restSeconds(after: first) == 10)
    try apply(.recordSet(first.id, .init(segments: [.init(count: 8)])))
    #expect(calendar.entries[0].lift?.restUntil == start.addingTimeInterval(10))
    try apply(.skip, delay: 1)
    #expect(calendar.entries[0].lift?.restUntil == start.addingTimeInterval(120))
    let row = try #require(calendar.entries[0].lift?.rows.last)
    try apply(.restoreSkip(row.id), delay: 2)
    #expect(calendar.entries[0].lift?.restUntil == start.addingTimeInterval(10))
    try apply(.endRest)
    try apply(.record(.init(segments: [.init(count: 8)])), delay: 3)
    try apply(.undo)
    try apply(.skip, delay: 4)
    #expect(calendar.entries[0].lift?.restUntil == nil)
}

@Test func settingAsideALostWatchNeverTransfersOwnership() throws {
    let item = try #require(StrengthLibrary().variant("pushup")?.prescription())
    let slot = TrainingSlot(day: "2027-04-03", title: "Lift", activity: "strength_training", exercises: [item])
    var later = slot
    later.id = UUID()
    later.day = "2027-04-05"
    var calendar = TrainingCalendar()
    calendar.entries = [.init(slot: slot), .init(slot: later)]
    var wrist = WatchJournal()
    func apply(_ id: UUID, _ action: LiftAction) throws {
        try calendar.performLift(.init(sessionID: id, revision: calendar.revision, action: action), now: .now)
    }
    try apply(slot.id, .prepareWatch(wrist.watchID))
    try wrist.accept(try #require(WatchOffer(calendar.entries[0], library: .init())))
    try apply(slot.id, .setWatchAside)
    #expect(throws: TrainingError.self) { try apply(slot.id, .start) }
    #expect(throws: TrainingError.self) { try apply(later.id, .prepareWatch(wrist.watchID)) }
    try apply(later.id, .start)
    let new = calendar.entries[1]
    try wrist.record(.start)
    let target = try #require(wrist.log?.next)
    try wrist.record(.recordSet(target.id, .init(segments: [.init(count: 5)])))
    try calendar.receive(try #require(wrist.pending))
    #expect(calendar.entries[0].lift?.rows.count == 1 && calendar.entries[0].lift?.active == false)
    #expect(calendar.entries[1] == new)
}

@Test func multiPacketReconnectRejectsChangedPayloadsAndSurvivesLostReplies() throws {
    var item = try #require(StrengthLibrary().variant("pushup")?.prescription())
    item.sets = 40
    let slot = TrainingSlot(day: "2027-04-03", title: "Lift", activity: "strength_training", exercises: [item])
    var calendar = TrainingCalendar()
    calendar.entries = [.init(slot: slot)]
    var wrist = WatchJournal()
    let command = LiftOperation(sessionID: slot.id, revision: 0, action: .prepareWatch(wrist.watchID))
    try calendar.performLift(command, now: .now)
    try wrist.accept(try #require(WatchOffer(calendar.entries[0], library: .init())))
    try wrist.record(.start)
    while let target = wrist.log?.next {
        try wrist.record(.recordSet(target.id, .init(segments: [.init(count: target.round)])))
    }
    try wrist.record(.finish(effort: nil))
    var packets = 0
    while let batch = wrist.pending {
        let wire = try JSONEncoder().encode(batch)
        let received = try JSONDecoder().decode(WatchBatch.self, from: wire)
        try calendar.receive(received)
        calendar = try BulkheadHealthCodec.makeDecoder().decode(TrainingCalendar.self,
            from: BulkheadHealthCodec.makeEncoder().encode(calendar))
        let saved = calendar
        try calendar.receive(received)
        let first = try #require(received.events.first)
        let wrong = WatchBatch(watchID: wrist.watchID, execution: received.execution, sessionID: slot.id,
                               first: received.first, events: [.init(id: first.id, at: first.at, action: .endRest)])
        #expect(throws: TrainingError.self) { try calendar.receive(wrong) }
        #expect(calendar == saved)
        wrist = try JSONDecoder().decode(WatchJournal.self, from: JSONEncoder().encode(wrist))
        try wrist.accept(try #require(WatchOffer(calendar.entries[0], library: .init())))
        packets += 1
        try #require(packets <= 4)
    }
    #expect(packets == 4)
    #expect(calendar.entries[0].lift?.rows.compactMap { $0.performance?.segments.first?.count } == Array(1...40))
    #expect(calendar.entries[0].status == .completed)
}
