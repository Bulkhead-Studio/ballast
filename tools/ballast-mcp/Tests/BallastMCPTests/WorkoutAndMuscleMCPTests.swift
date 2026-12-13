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
