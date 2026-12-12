// CalendarCommitTests — Assert that a returned lift is the durable calendar after a fresh read.
// INVARIANT: Reusing a decoded lift cannot hide a new owner, a grant change or a damaged file.
// WHY: Cloud writes may replace the file even when the programme revision stays the same.

import Foundation
import Testing
@testable import BulkheadHealth

@Test func calendarUpgradePreservesOtherLiftsAndRunsThroughEveryCommit() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = CoordinatedContainerFileStore(rootURL: root)
    let router = BallastCommandRouter(store: store)
    let owner = UUID()
    let writer = WorkoutInboxProcessor(store: store, scheduler: LiveWorkoutKitScheduler(), deviceID: owner)
    let now = Date(timeIntervalSince1970: 1_781_555_000)
    let marker = #"🔥 "entries":[] },[\n \tail"#
    var target = try #require(StrengthLibrary().variant("pushup")?.prescription())
    target.sets = 1
    let record = LiftAction.record(.init(segments: [.init(count: 8)]))
    var expected = TrainingCalendar()
    expected.authorization = marker
    for _ in 0..<100 {
        let slot = TrainingSlot(day: "2026-06-10", title: marker, activity: "strength", exercises: [target])
        expected.entries.append(.init(slot: slot))
        for action: LiftAction in [.start, record, .finishEarly(effort: 6)] {
            try expected.performLift(.init(sessionID: slot.id, revision: expected.revision, action: action), now: now)
        }
    }
    let lift = TrainingSlot(day: "2026-06-15", title: marker, activity: "strength", exercises: [target])
    expected.entries.insert(.init(slot: lift), at: 50)
    expected.entries.append(.init(slot: .init(day: "2026-06-16", title: marker)))
    try store.writeJSON(expected, to: root.appendingPathComponent("training/calendar.json"))
    for action: LiftAction in [.start, .discardEmpty, .start, record, .undo, record, .finish(effort: nil)] {
        let op = LiftOperation(sessionID: lift.id, revision: expected.revision, action: action)
        try expected.performLift(op, now: now)
        let committed = try await writer.performLift(op, now: now)
        expected.ownerID = owner
        #expect(committed == expected)
        #expect(try router.trainingCalendar() == committed)
    }
}

@Test func committedLiftMatchesColdReadAfterEditsRetriesAndExternalChanges() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = CoordinatedContainerFileStore(rootURL: root)
    let router = BallastCommandRouter(store: store)
    let writer = WorkoutInboxProcessor(store: store, scheduler: LiveWorkoutKitScheduler(), deviceID: UUID())
    let date = Date(timeIntervalSince1970: 1_781_555_000.875)
    let id = UUID()
    let start = LiftOperation(sessionID: id, revision: 0, action: .startEmpty(timeZone: "UTC", health: false))
    let first = try await writer.performLift(start, now: date)
    #expect(try router.trainingCalendar() == first)
    var target = try #require(StrengthLibrary().variant("pushup")?.prescription())
    target.restSeconds = 90
    let edit = LiftOperation(sessionID: id, revision: 1, action: .exercise(index: nil, target: target, library: nil))
    let edited = try await writer.performLift(edit, now: date)
    #expect(try router.trainingCalendar() == edited)
    let record = LiftOperation(sessionID: id, revision: 2, action: .record(.init(segments: [.init(count: 7)])))
    let logged = try await writer.performLift(record, now: date)
    #expect(try router.trainingReviewSnapshot().0 == logged)
    #expect(logged.entries.first?.lift?.restUntil != nil)
    #expect(try await writer.performLift(record) == logged)

    let previous = try #require(try router.calendarData())
    var external = logged
    external.statusAccessGrantedAt = ["coach": Date(timeIntervalSince1970: 1_781_555_000)]
    try router.persist(external)
    #expect(throws: TrainingError.self) { try router.persistLift(LiftCommit(logged, reusing: nil), replacing: previous) }
    #expect(try await writer.performLift(record) == external)
    let next = LiftOperation(sessionID: id, revision: 3, action: .skip)
    let result = try await writer.performLift(next)
    #expect(result.statusAccessGrantedAt == external.statusAccessGrantedAt)
    #expect(try router.trainingCalendar() == result)

    _ = try router.updateConfig(.init(features: .init(strength: false)))
    await #expect(throws: TrainingError.self) { try await writer.performLift(next) }
    _ = try router.updateConfig(.init(features: .init()))
    var newOwner = result
    newOwner.ownerID = UUID()
    try router.persist(newOwner)
    await #expect(throws: TrainingError.self) { try await writer.performLift(next) }
    #expect(try router.trainingCalendar() == newOwner)

    let broken = Data("{".utf8)
    try broken.write(to: root.appendingPathComponent("training/calendar.json"), options: .atomic)
    await #expect(throws: DecodingError.self) { try await writer.performLift(next) }
    #expect(try router.calendarData() == broken)
}
