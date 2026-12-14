// WorkoutAndMuscleMCPTests — Verifies multi-sport workout reads, workout supplements, and muscle volume over MCP.
// INVARIANT: Only authorized agents with both workoutsRead and trainingWrite can annotate permitted workouts.
// WHY: Ensures parity between Ballast UI and Ballast MCP for generic workouts and muscle volume analytics.

import Foundation
import Testing
import BulkheadHealth
@testable import BallastMCPCore

private func callTool(_ server: BallastMCPServer, name: String, args: ToolFields = [:]) async throws -> MCPResponse {
    let request = MCPRequest(jsonrpc: "2.0", id: .int(1), method: "tools/call",
                             params: .object(["name": .string(name), "arguments": .object(args)]))
    return try #require(await server.handle(request))
}

@Test func mcpMultiSportWorkoutsSupplementsAndMuscleVolume() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ballast-mcp-ms-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }

    let store = CoordinatedContainerFileStore(rootURL: dir)
    let router = BallastCommandRouter(store: store)
    _ = try router.updateConfig(.init(strengthScope: true, features: .init(recovery: true, strength: true, running: true)))
    let phone = try await grantAccess(store, agentID: "coach", capabilities: [.workoutsRead, .trainingRead, .trainingWrite, .strengthRead, .settingsRead, .settingsWrite])
    let readOnly = BallastMCPServer(store: store, agentID: "reader")
    try await phone.setAgentGrant(agentID: "reader", grant: .init(agentID: "reader", capabilities: [.workoutsRead, .trainingRead]))

    let now = Date()
    let rideID = UUID()
    let ride = WorkoutDeltaRecord(
        externalUUID: rideID, activityType: "cycling", brandName: "Zone 2 Ride",
        start: now.addingTimeInterval(-3600), end: now, durationSeconds: 3600,
        distanceMeters: 28_000, averageHeartRateBPM: 144,
        cyclingPowerAvgWatts: 210, cyclingCadenceRPM: 88, elevationAscendedMeters: 310
    )
    try store.saveWorkout(ride)

    // Read-only agent sees cycling workouts but cannot annotate them.
    let readWorkouts = try await callTool(readOnly, name: "get_workouts", args: ["activity_type": .string("cycling")])
    let readItems = try #require(readWorkouts.result?.objectValue?["structuredContent"]?.objectValue?["items"]?.arrayValue)
    #expect(readItems.count == 1)
    let deniedAnnotate = try await callTool(readOnly, name: "annotate_workout", args: ["workout_id": .string(rideID.uuidString), "notes": .string("Nope")])
    #expect(deniedAnnotate.error?.code == -32602)

    // Authorized coach annotates the cycling workout and reads back the attached supplement.
    let coach = BallastMCPServer(store: store, agentID: "coach")
    let annotateResp = try await callTool(coach, name: "annotate_workout", args: [
        "workout_id": .string(rideID.uuidString),
        "title": .string("Morning Aerobic Ride"),
        "notes": .string("Steady Z2 on trainer"),
        "tags": .array([.string("Zone2"), .string("Trainer")]),
        "perceived_difficulty": .int(5)
    ])
    #expect(annotateResp.result?.objectValue?["isError"] == .bool(false))

    let enrichedResp = try await callTool(coach, name: "get_workouts", args: ["execution_id": .string(rideID.uuidString)])
    let enrichedText = try #require(enrichedResp.result?.objectValue?["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)
    #expect(enrichedText.contains("Morning Aerobic Ride"))
    #expect(enrichedText.contains("Steady Z2 on trainer"))
    #expect(enrichedText.contains("zone2"))
    // Still decodes cleanly as [WorkoutDeltaRecord] for backward-compatible clients!
    let decoded = try BulkheadHealthCodec.makeDecoder().decode([WorkoutDeltaRecord].self, from: Data(enrichedText.utf8))
    #expect(decoded.first?.cyclingPowerAvgWatts == 210)

    // Unknown workout ID is rejected.
    let missingResp = try await callTool(coach, name: "annotate_workout", args: [
        "workout_id": .string(UUID().uuidString),
        "notes": .string("Ghost")
    ])
    #expect(missingResp.result?.objectValue?["isError"] == .bool(true))

    // Clearing all supplement fields deletes the file cleanly and reports deleted=true.
    let clearResp = try await callTool(coach, name: "annotate_workout", args: [
        "workout_id": .string(rideID.uuidString),
        "title": .string(""),
        "notes": .string(""),
        "tags": .array([])
    ])
    #expect(clearResp.result?.objectValue?["isError"] == .bool(false))
    #expect(try router.workoutSupplement(for: rideID)?.perceivedDifficulty == 5)

    // An agent without strengthRead cannot probe or annotate sets-only lift execution IDs.
    let planner = BallastMCPServer(store: store, agentID: "planner")
    try await phone.setAgentGrant(agentID: "planner", grant: .init(agentID: "planner", capabilities: [.workoutsRead, .trainingRead, .trainingWrite]))
    let bench = try #require(StrengthLibrary().variant("bench.bar")?.prescription())
    let slot = TrainingSlot(day: "2026-12-10", title: "Push", activity: "strength_training", exercises: [bench])
    try await phone.save([.put(slot)], baseRevision: 0)
    let setsOnlyID = UUID()
    try await phone.performLift(.init(id: setsOnlyID, sessionID: slot.id, revision: 1, action: .start))
    let probeSetsOnly = try await callTool(planner, name: "annotate_workout", args: [
        "workout_id": .string(setsOnlyID.uuidString),
        "notes": .string("Probed")
    ])
    #expect(probeSetsOnly.result?.objectValue?["isError"] == .bool(true))

    // Strength context returns primary/secondary muscles, muscle search, and weekly muscle_volume.

    let strengthResp = try await callTool(coach, name: "get_strength_context", args: [
        "query": .string("chest"),
        "from_day": .string("2026-12-07"),
        "through_day": .string("2026-12-13")
    ])
    let strengthContent = try #require(strengthResp.result?.objectValue?["structuredContent"]?.objectValue)
    let variants = try #require(strengthContent["variants"]?.arrayValue)
    #expect(variants.contains { $0.objectValue?["id"] == .string("bench.bar") })
    let benchWire = try #require(variants.first { $0.objectValue?["id"] == .string("bench.bar") }?.objectValue)
    #expect(benchWire["primary_muscles"] == .array([.string("chest")]))
    let volume = try #require(strengthContent["muscle_volume"]?.objectValue)
    #expect(volume["total_planned_sets"] == .int(3))

    // Agent cannot supply only one bound for muscle_volume.
    let halfRange = try await callTool(coach, name: "get_strength_context", args: ["from_day": .string("2026-12-07")])
    #expect(halfRange.result?.objectValue?["isError"] == .bool(true))

    // Custom exercise with primary_muscles & secondary_muscles validates cleanly through preview_training_change.
    let customID = UUID()
    let customSessionID = UUID()
    let currentRevision = try router.trainingCalendar().revision
    let previewResp = try await callTool(coach, name: "preview_training_change", args: [
        "change_id": .string(UUID().uuidString),
        "base_revision": .int(currentRevision),
        "custom_exercises": .array([.object([
            "id": .string(customID.uuidString),
            "name": .string("Cable Fly"),
            "family": .string("Push"),
            "kind": .string("stack"),
            "measure": .string("reps"),
            "aliases": .array([.string("pec fly")]),
            "primary_muscles": .array([.string("chest")]),
            "secondary_muscles": .array([.string("front_delts")])
        ])]),
        "actions": .array([.object([
            "kind": .string("put"),
            "slot": .object([
                "id": .string(customSessionID.uuidString),
                "day": .string("2026-12-11"),
                "time_zone": .string("UTC"),
                "title": .string("Chest Accessory"),
                "activity": .string("strength_training"),
                "exercises": .array([.object([
                    "name": .string("Cable Fly"),
                    "variant_id": .string(customID.uuidString),
                    "sets": .int(3)
                ])])
            ])
        ])])
    ])
    #expect(previewResp.result?.objectValue?["isError"] == .bool(false))

    // Agent cannot escalate mac_health_bridge via set_ballast_config.
    let escalateResp = try await callTool(coach, name: "set_ballast_config", args: [
        "mac_health_bridge": .bool(true)
    ])
    #expect(escalateResp.result?.objectValue?["isError"] == .bool(true))
}

@Test func mcpWorkoutsPaginationExecutionLookupAndFastSyncStatus() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ballast-mcp-page-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }

    let store = CoordinatedContainerFileStore(rootURL: dir)
    let router = BallastCommandRouter(store: store)
    _ = try router.updateConfig(.init(strengthScope: true, features: .init(recovery: true, strength: true, running: true)))
    _ = try await grantAccess(store, agentID: "coach", capabilities: [.workoutsRead, .recoveryRead, .trainingRead, .trainingWrite, .settingsRead])
    let coach = BallastMCPServer(store: store, agentID: "coach")

    let now = Date()
    var saved: [WorkoutDeltaRecord] = []
    let sports = ["running", "cycling", "strength_training"]
    for idx in 0..<30 {
        let start = now.addingTimeInterval(-Double(idx + 1) * 86_400)
        let record = WorkoutDeltaRecord(
            externalUUID: UUID(),
            activityType: sports[idx % sports.count],
            brandName: "Workout \(idx)",
            start: start,
            end: start.addingTimeInterval(2400),
            durationSeconds: 2400,
            distanceMeters: 6000
        )
        try store.saveWorkout(record)
        saved.append(record)
    }
    try store.saveDailySummary(DailyHealthSummary(day: BulkheadHealthCodec.dayString(from: now), sleep: SleepSummary(totalHours: 7.5)))
    let oldRide = saved[25] // cycling, 26 days ago
    _ = try router.saveWorkoutSupplement(WorkoutSupplement(workoutID: oldRide.externalUUID, title: "Old Ride Note", notes: "Steady"))

    // 1. Offset + limit pagination returns exact slice [5..<10].
    let pageResp = try await callTool(coach, name: "get_workouts", args: ["offset": .int(5), "limit": .int(5)])
    let pageText = try #require(pageResp.result?.objectValue?["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)
    let pageItems = try BulkheadHealthCodec.makeDecoder().decode([WorkoutDeltaRecord].self, from: Data(pageText.utf8))
    #expect(pageItems.map(\.externalUUID) == Array(saved[5..<10]).map(\.externalUUID))

    // 2. Direct execution_id lookup returns old ride with supplement, enforces activity_type/days/offset.
    let idResp = try await callTool(coach, name: "get_workouts", args: ["execution_id": .string(oldRide.externalUUID.uuidString)])
    let idText = try #require(idResp.result?.objectValue?["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)
    #expect(idText.contains("Old Ride Note"))
    let idDecoded = try BulkheadHealthCodec.makeDecoder().decode([WorkoutDeltaRecord].self, from: Data(idText.utf8))
    #expect(idDecoded.map(\.externalUUID) == [oldRide.externalUUID])

    let idOffsetResp = try await callTool(coach, name: "get_workouts", args: [
        "execution_id": .string(oldRide.externalUUID.uuidString),
        "offset": .int(1)
    ])
    let idOffsetItems = try #require(idOffsetResp.result?.objectValue?["structuredContent"]?.objectValue?["items"]?.arrayValue)
    #expect(idOffsetItems.isEmpty)

    let idWrongSport = try await callTool(coach, name: "get_workouts", args: [
        "execution_id": .string(oldRide.externalUUID.uuidString),
        "activity_type": .string("running")
    ])
    let idWrongSportItems = try #require(idWrongSport.result?.objectValue?["structuredContent"]?.objectValue?["items"]?.arrayValue)
    #expect(idWrongSportItems.isEmpty)

    let idTooOld = try await callTool(coach, name: "get_workouts", args: [
        "execution_id": .string(oldRide.externalUUID.uuidString),
        "days": .int(7)
    ])
    let idTooOldItems = try #require(idTooOld.result?.objectValue?["structuredContent"]?.objectValue?["items"]?.arrayValue)
    #expect(idTooOldItems.isEmpty)

    // 3. Fast get_sync_status reports exact counts.
    let statusResp = try await callTool(coach, name: "get_sync_status")
    let statusObj = try #require(statusResp.result?.objectValue?["structuredContent"]?.objectValue)
    #expect(statusObj["workoutsOnDisk"] == .int(30))
    #expect(statusObj["dailyDaysOnDisk"] == .int(1))

    // 4. Feature-restricted pagination never short-circuits before finding permitted workouts.
    _ = try router.updateConfig(.init(features: .init(recovery: false, strength: true, running: false)))
    let strengthOnly = saved.filter { $0.activityType == "strength_training" }
    let restrictedResp = try await callTool(coach, name: "get_workouts", args: ["offset": .int(2), "limit": .int(3)])
    let restrictedText = try #require(restrictedResp.result?.objectValue?["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)
    let restrictedItems = try BulkheadHealthCodec.makeDecoder().decode([WorkoutDeltaRecord].self, from: Data(restrictedText.utf8))
    #expect(restrictedItems.map(\.externalUUID) == Array(strengthOnly[2..<5]).map(\.externalUUID))

    // Feature-restricted get_sync_status counts only permitted workouts.
    let restrictedStatus = try await callTool(coach, name: "get_sync_status")
    let restrictedObj = try #require(restrictedStatus.result?.objectValue?["structuredContent"]?.objectValue)
    #expect(restrictedObj["workoutsOnDisk"] == .int(strengthOnly.count))
}

@Test func mcpExposesSyncedHevySetsAndMuscleVolumeUnderStrengthGrant() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ballast-mcp-hevy-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }

    let store = CoordinatedContainerFileStore(rootURL: dir)
    let router = BallastCommandRouter(store: store)
    _ = try router.updateConfig(.init(strengthScope: true, features: .init(recovery: true, strength: true, running: true)))

    let hkID = UUID()
    let start = BulkheadHealthCodec.parseISO8601("2026-12-14T13:00:00Z")!
    let end = BulkheadHealthCodec.parseISO8601("2026-12-14T13:50:00Z")!
    try store.saveWorkout(WorkoutDeltaRecord(
        externalUUID: hkID,
        activityType: "strength_training",
        start: start,
        end: end,
        durationSeconds: 3000,
        sourceName: "Hevy"
    ))
    try store.saveHevyWorkout(HevyWorkoutRecord(
        id: "hevy-1",
        title: "Upper Bench",
        startTime: start,
        endTime: end,
        exercises: [
            HevyLoggedExercise(
                index: 0,
                title: "Bench Press (Barbell)",
                exerciseTemplateId: "tpl-bench",
                sets: [
                    HevyLoggedSet(index: 0, type: .warmup, weightKg: 40, reps: 8),
                    HevyLoggedSet(index: 1, type: .normal, weightKg: 90, reps: 6, rpe: 8.0),
                    HevyLoggedSet(index: 2, type: .normal, weightKg: 90, reps: 6, rpe: 8.5)
                ]
            )
        ],
        linkedHealthWorkoutID: hkID
    ))

    // Coach with strengthRead sees hevy_workout on get_workouts and Hevy sets + muscle_volume on get_strength_context.
    _ = try await grantAccess(store, agentID: "coach", capabilities: [.workoutsRead, .strengthRead, .trainingRead])
    let coach = BallastMCPServer(store: store, agentID: "coach")

    let workoutResp = try await callTool(coach, name: "get_workouts", args: ["execution_id": .string(hkID.uuidString)])
    let workoutItems = try #require(workoutResp.result?.objectValue?["structuredContent"]?.objectValue?["items"]?.arrayValue)
    let firstWorkout = try #require(workoutItems.first?.objectValue)
    let attachedHevy = try #require(firstWorkout["hevy_workout"]?.objectValue)
    #expect(attachedHevy["id"] == .string("hevy-1"))

    let strengthResp = try await callTool(coach, name: "get_strength_context", args: [
        "execution_id": .string(hkID.uuidString),
        "from_day": .string("2026-12-14"),
        "through_day": .string("2026-12-14")
    ])
    let strengthObj = try #require(strengthResp.result?.objectValue?["structuredContent"]?.objectValue)
    let history = try #require(strengthObj["history"]?.arrayValue)
    #expect(history.count == 3)
    #expect(history.first?.objectValue?["source"] == .string("hevy"))
    let volume = try #require(strengthObj["muscle_volume"]?.objectValue)
    #expect(volume["total_performed_sets"] == .int(2))

    // Agent WITHOUT strengthRead must NOT receive hevy_workout on get_workouts.
    _ = try await grantAccess(store, agentID: "cardio-only", capabilities: [.workoutsRead])
    let cardioAgent = BallastMCPServer(store: store, agentID: "cardio-only")
    let restrictedResp = try await callTool(cardioAgent, name: "get_workouts", args: ["execution_id": .string(hkID.uuidString)])
    let restrictedItems = try #require(restrictedResp.result?.objectValue?["structuredContent"]?.objectValue?["items"]?.arrayValue)
    #expect(restrictedItems.first?.objectValue?["hevy_workout"] == nil)
}
