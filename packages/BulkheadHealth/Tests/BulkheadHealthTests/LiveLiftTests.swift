// LiveLiftTests — Exercise the same calendar commands sent from a phone on the gym floor.
// INVARIANT: Pinned programmes, delivered runs and completed rows survive local edits and retries.
// WHY: Starting empty must not require a synthetic prescription or round-trip to the editor.

import Foundation
import Testing
import WorkoutKit
@testable import BulkheadHealth

@Suite struct LiveLiftTests {
    private let now = Date(timeIntervalSince1970: 1_781_555_000)

    @Test func unplannedLiftSurvivesEditsRelaunchAndRetry() throws {
        var calendar = TrainingCalendar()
        let fixed = TrainingEntry(slot: .init(day: "2026-06-19", title: "Fixed run"))
        calendar.entries = [fixed]
        let session = UUID()
        func perform(_ action: LiftAction) throws {
            try calendar.performLift(.init(sessionID: session, revision: calendar.revision, action: action), now: now)
        }
        let start = LiftOperation(sessionID: session, revision: 0, action: .startEmpty(timeZone: "UTC", health: true))
        try calendar.performLift(start, now: now)
        try calendar.performLift(start, now: now)
        #expect(calendar.entries.count == 2)
        #expect(calendar.entries[1].pinned)
        #expect(calendar.entries[1].lift?.recordsHealth == true)
        #expect(calendar.entries[1].lift?.next == nil)
        #expect(throws: TrainingError.self) { try perform(.finish(effort: nil)) }
        var press = try #require(StrengthLibrary().variant("pushup")?.prescription())
        press.restSeconds = 90
        press.sets = 2
        try perform(.exercise(index: nil, target: press, library: nil))
        let result = SetPerformance(segments: [.init(count: 7)])
        try perform(.record(result))
        let row = try #require(calendar.entries[1].lift?.rows.first)
        #expect(calendar.entries[1].lift?.restUntil == now.addingTimeInterval(90))
        press.sets = 3
        try perform(.exercise(index: 0, target: press, library: nil))
        var pull = try #require(StrengthLibrary().variant("pullup")?.prescription())
        pull.sets = 1
        try perform(.exercise(index: nil, target: pull, library: nil))
        try perform(.reorder([1, 0]))
        try perform(.skip)
        var summary = try #require(calendar.entries[1].lift)
        #expect(summary.rows.last?.exercise.name == "Pull-up")
        #expect(summary.next?.round == 2)
        calendar = try JSONDecoder().decode(TrainingCalendar.self, from: JSONEncoder().encode(calendar))
        summary = try #require(calendar.entries[1].lift)
        #expect(summary.matches(calendar.entries[1]))
        #expect(summary.rows.first == row)
        #expect(summary.remaining.count == 2)
        #expect(summary.executionOrder == [1, 0])
        #expect(summary.restUntil == now.addingTimeInterval(90))
        try perform(.record(result))
        let finish = LiftOperation(sessionID: session, revision: calendar.revision, action: .finishEarly(effort: 7))
        try calendar.performLift(finish, now: now.addingTimeInterval(150))
        let saved = calendar
        try calendar.performLift(finish, now: now.addingTimeInterval(250))
        #expect(saved == calendar)
        #expect(saved.entries[1].lift?.rows.count == 4)
        #expect(saved.entries[1].lift?.rows.first == row)
        #expect(saved.entries[1].lift?.finishedAt == now.addingTimeInterval(150))
        #expect(saved.entries[1].strengthMetadata?.externalUUID == start.id)
        #expect(saved.entries.first == fixed)
        #expect(throws: TrainingError.self) { try perform(.exercise(index: nil, target: pull, library: nil)) }
        #expect(throws: TrainingError.self) { try perform(.finish(effort: nil)) }
    }

    @Test func occurrenceEditsDoNotEraseActualsOrChangeTheTemplate() throws {
        var calendar = TrainingCalendar()
        let first = try #require(StrengthLibrary().variant("pushup")?.prescription())
        let slot = TrainingSlot(day: "2026-06-21", title: "Upper", activity: "strength_training", exercises: [first])
        calendar.entries = [.init(slot: slot)]
        func perform(_ action: LiftAction) throws {
            try calendar.performLift(.init(sessionID: slot.id, revision: calendar.revision, action: action), now: now)
        }
        try perform(.start)
        #expect(throws: TrainingError.self) { try perform(.startEmpty(timeZone: "UTC", health: false)) }
        try perform(.record(.init(segments: [.init(count: 7)])))
        try perform(.skip)
        let initial = calendar
        var revised = first
        revised.sets = 1
        #expect(throws: TrainingError.self) { try perform(.exercise(index: 0, target: revised, library: nil)) }
        #expect(throws: TrainingError.self) { try perform(.reorder([0, 0])) }
        #expect(throws: TrainingError.self) { try perform(.reorder([])) }
        #expect(throws: TrainingError.self) { try perform(.reorder([-1])) }
        #expect(calendar == initial)
        revised.sets = 4
        try perform(.exercise(index: 0, target: revised, library: nil))
        let skipped = try #require(calendar.entries[0].lift?.rows.last)
        try perform(.restoreSkip(skipped.id))
        #expect(calendar.entries[0].lift?.remaining.count == 3)
        #expect(calendar.entries[0].slot == slot)
        #expect(calendar.entries[0].lift?.plan == slot.exercises)
        #expect(calendar.entries[0].lift?.rows.first?.exercise == first)
        #expect(calendar.entries[0].lift?.matches(calendar.entries[0]) == true)
    }

    @Test func emptyDiscardAndCustomLibraryCommitAreAtomic() throws {
        var calendar = TrainingCalendar()
        let session = UUID()
        func perform(_ action: LiftAction) throws {
            try calendar.performLift(.init(sessionID: session, revision: calendar.revision, action: action), now: now)
        }
        try perform(.startEmpty(timeZone: "UTC", health: false))
        let variant = LiftVariant(UUID().uuidString, "New row", "Pull", .bodyweight)
        var library = StrengthLibrary()
        library.custom.append(variant)
        library.favorites = [variant.id, "pushup"]
        var invalid = variant.prescription()
        invalid.sets = 101
        #expect(throws: TrainingError.self) {
            try perform(.exercise(index: nil, target: invalid, library: .init(library)))
        }
        #expect(calendar.strengthLibrary.custom.isEmpty)
        let op = LiftOperation(sessionID: session, revision: calendar.revision,
                               action: .exercise(index: nil, target: variant.prescription(), library: .init(library)))
        try calendar.performLift(op, now: now)
        let replay = try JSONDecoder().decode(LiftOperation.self, from: JSONEncoder().encode(op))
        try calendar.performLift(replay, now: now)
        #expect(calendar.strengthLibrary == library)
        #expect(calendar.entries.first?.lift?.executionOrder == [0])
        try perform(.discardEmpty)
        #expect(calendar.entries.isEmpty)
    }

    @Test func setKindsSupportHevyStyleWarmupFailureAndDropSetsWithBackwardCompatibility() throws {
        var calendar = TrainingCalendar()
        var bench = try #require(StrengthLibrary().variant("bench.bar")?.prescription())
        bench.sets = 3
        bench.load = 80
        let slot = TrainingSlot(day: "2026-12-13", title: "Push", activity: "strength_training", exercises: [bench])
        calendar.entries = [.init(slot: slot)]
        func perform(_ action: LiftAction) throws {
            try calendar.performLift(.init(sessionID: slot.id, revision: calendar.revision, action: action), now: now)
        }
        try perform(.start)
        let pending = try #require(calendar.entries[0].lift?.remaining)
        #expect(pending.count == 3)

        // Tag set 1 as Warm-up, set 2 as Failure, set 3 as Drop Set before logging.
        try perform(.setKind(pending[0].id, .warmup))
        try perform(.setKind(pending[1].id, .failure))
        try perform(.setKind(pending[2].id, .dropSet))
        let tagged = try #require(calendar.entries[0].lift)
        #expect(tagged.pendingSetKind(for: pending[0]) == .warmup)
        #expect(tagged.pendingSetKind(for: pending[1]) == .failure)
        #expect(tagged.pendingSetKind(for: pending[2]) == .dropSet)

        // Log each set with its chosen kind; set 1 (warmup) consumes slot 1 cleanly.
        try perform(.recordSet(pending[0].id, .init(segments: [.init(load: 40, count: 10)], kind: .warmup)))
        try perform(.recordSet(pending[1].id, .init(segments: [.init(load: 80, count: 8)], kind: .failure)))
        try perform(.recordSet(pending[2].id, .init(segments: [.init(load: 80, count: 8), .init(load: 60, count: 6)], kind: .dropSet)))

        let log = try #require(calendar.entries[0].lift)
        #expect(log.remaining.isEmpty)
        #expect(log.rows.map(\.setKind) == [.warmup, .failure, .dropSet])
        #expect(log.rows[0].isWarmup)
        #expect(!log.rows[1].isWarmup)
        #expect(!log.rows[2].isWarmup)
        #expect(log.matches(calendar.entries[0]))

        // Muscle volume excludes warmup, counts failure + drop set as working sets, and counts failure as hard set.
        let volume = MuscleVolumeEngine.workoutVolume(lift: log, library: calendar.strengthLibrary)
        let chest = try #require(volume.first { $0.muscle == .chest })
        #expect(chest.directSets == 2)
        #expect(chest.hardSets == 1.0)

        // Switching set type on an already-logged set preserves slot ownership and round-trips through JSON.
        var flipped = try #require(log.rows[1].performance)
        flipped.setKind = .warmup
        try perform(.correct(log.rows[1].id, flipped))
        var reloaded = try JSONDecoder().decode(TrainingCalendar.self, from: JSONEncoder().encode(calendar))
        let afterFlip = try #require(reloaded.entries[0].lift)
        #expect(afterFlip.remaining.isEmpty)
        #expect(afterFlip.rows[1].setKind == .warmup)
        #expect(afterFlip.matches(reloaded.entries[0]))
        try reloaded.performLift(.init(sessionID: slot.id, revision: reloaded.revision, action: .undo), now: now)
        #expect(reloaded.entries[0].lift?.rows[1].setKind == .failure)

        // Legacy SetPerformance JSON without a "kind" key still decodes cleanly, and warm-up JSON omits "kind" for Build 14 wire compatibility.
        let legacyWarmup = try JSONDecoder().decode(SetPerformance.self, from: Data(#"{"segments":[{"count":10,"partials":0,"misses":0}],"warmup":true}"#.utf8))
        #expect(legacyWarmup.setKind == .warmup && legacyWarmup.warmup)
        let encodedWarmup = String(decoding: try JSONEncoder().encode(SetPerformance(segments: [.init(load: 40, count: 10)], kind: .warmup)), as: UTF8.self)
        #expect(!encodedWarmup.contains("\"kind\""))
        let legacyNormal = try JSONDecoder().decode(SetPerformance.self, from: Data(#"{"segments":[{"count":8,"partials":0,"misses":0}],"warmup":false}"#.utf8))
        #expect(legacyNormal.setKind == .normal && !legacyNormal.warmup && legacyNormal.kind == nil)
    }

    @Test func setKindUndoDisplayOrdinalsAndSwapWarmupAddSetAreConsistent() throws {
        let now = Date(timeIntervalSince1970: 1_800_001_000)
        var calendar = TrainingCalendar()
        var press = try #require(calendar.strengthLibrary.variant("bench.db")?.prescription())
        press.sets = 3
        press.warmups = [.init(count: 10, load: 12)]
        let alt = try #require(calendar.strengthLibrary.variant("pushup")?.prescription())
        let slot = TrainingSlot(day: "2026-12-13", title: "Upper", activity: "strength_training", exercises: [press])
        calendar.entries = [.init(slot: slot)]
        func perform(_ action: LiftAction) throws {
            try calendar.performLift(.init(sessionID: slot.id, revision: calendar.revision, action: action), now: now)
        }
        try perform(.start)

        // Marking set 1 as Failure and undoing restores Normal.
        let firstWork = try #require(calendar.entries[0].lift?.remaining.first { !$0.isWarmup })
        try perform(.setKind(firstWork.id, .failure))
        #expect(calendar.entries[0].lift?.pendingSetKind(for: firstWork) == .failure)
        try perform(.undo)
        #expect(calendar.entries[0].lift?.pendingSetKind(for: firstWork) == .normal)

        // Marking set 1 as Warm-up renumbers working sets consistently via display(for:).
        try perform(.setKind(firstWork.id, .warmup))
        let liftBefore = try #require(calendar.entries[0].lift)
        let remaining = liftBefore.remaining
        #expect(liftBefore.display(for: remaining[0]).label == "Warm-up 1 of 2")
        #expect(liftBefore.display(for: remaining[1]).label == "Warm-up 2 of 2")
        #expect(liftBefore.display(for: remaining[2]).label == "Set 1 of 2")
        #expect(liftBefore.display(for: remaining[2]).workingTotal == 2)

        // Logging a tagged Failure set and undoing restores the Failure badge on that slot.
        try perform(.setKind(remaining[2].id, .failure))
        try perform(.recordSet(remaining[2].id, .init(segments: [.init(load: 20, count: 8)], kind: .failure)))
        try perform(.undo)
        #expect(calendar.entries[0].lift?.pendingSetKind(for: remaining[2]) == .failure)

        // Skipping planned warm-up, swapping exercise, undoing swap restores pruned pending kinds, then swapping + adding a set succeeds.
        try perform(.skipSet(remaining[0].id))
        let taggedBeforeSwap = calendar.entries[0].lift?.pendingSetKind(for: remaining[1])
        #expect(taggedBeforeSwap == .warmup)
        try perform(.swap(alt))
        try perform(.undo)
        #expect(calendar.entries[0].lift?.pendingSetKind(for: remaining[1]) == .warmup)
        try perform(.swap(alt))
        var expanded = try #require(calendar.entries[0].lift?.orderedExercises.first)
        expanded.sets += 1
        try perform(.exercise(index: 0, target: expanded, library: nil))
        #expect(calendar.entries[0].lift?.orderedExercises.first?.sets == 4)
    }
}

private struct NoWatch: WatchWorkoutScheduling {
    let capacity = 0
    func isSupported() -> Bool { false }
    func authorizationState() async -> WatchSchedulerAuthState { .unsupported }
    func requestAuthorization() async -> WatchSchedulerAuthState { .unsupported }
    func scheduledPlans() async -> [ScheduledWatchPlanSummary] { [] }
    func schedule(_ plan: PlannedWatchWorkout) async throws -> WorkoutPlan { throw CocoaError(.featureUnsupported) }
    func remove(_ plan: PlannedWatchWorkout) async throws { throw CocoaError(.featureUnsupported) }
}

@Test func phoneRecordingOnlyLinksVerifiedHealthIdentity() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = CoordinatedContainerFileStore(rootURL: directory)
    let writer = WorkoutInboxProcessor(store: store, scheduler: NoWatch(), deviceID: UUID())
    let router = BallastCommandRouter(store: store)
    let now = Date()
    let id = UUID()
    let start = LiftOperation(sessionID: id, revision: 0, action: .startEmpty(timeZone: "UTC", health: true))
    try await writer.performLift(start, now: now)
    let exercise = try #require(StrengthLibrary().variant("pushup")?.prescription())
    try await writer.performLift(.init(sessionID: id, revision: 1, action: .exercise(index: nil, target: exercise, library: nil)))
    try await writer.performLift(.init(sessionID: id, revision: 2, action: .record(.init(segments: [.init(count: 9)]))))
    let finish = LiftOperation(sessionID: id, revision: 3, action: .finishEarly(effort: 7))
    let end = now.addingTimeInterval(600)
    try await writer.performLift(finish, now: end)
    try await writer.performLift(finish, now: end)
    #expect(try store.loadWorkouts().isEmpty)
    let metadata = StrengthWorkoutMetadataSeam(externalUUID: start.id)
    for identifier in ["mismatch", metadata.syncIdentifier] {
        try store.saveWorkout(.init(externalUUID: start.id, activityType: "strength_training", syncIdentifier: identifier,
                                    start: now, end: end, durationSeconds: 600))
        _ = try await writer.processInbox(now: end)
        let saved = try #require(router.trainingCalendar().entries.first)
        #expect(saved.workoutID == (identifier == metadata.syncIdentifier ? start.id : nil))
        #expect(saved.lift?.rows.compactMap(\.performance).count == 1)
    }
}
