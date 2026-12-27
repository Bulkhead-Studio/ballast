// WorkoutReadTests — Health workout pagination, source filtering and status counts.
// INVARIANT: Historical strength details and notes remain private on disk.
// WHY: A Health workout can have a matching Hevy workout without sharing its sets.

import Foundation
import Testing
import BulkheadHealth
@testable import BallastMCPCore

private func callTool(_ server: BallastMCPServer, name: String, args: ToolFields = [:]) async throws -> MCPResponse {
    let request = MCPRequest(jsonrpc: "2.0", id: .int(1), method: "tools/call",
                             params: .object(["name": .string(name), "arguments": .object(args)]))
    return try #require(await server.handle(request))
}

@Test func mcpWorkoutsPaginationExecutionLookupAndFastSyncStatus() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ballast-mcp-page-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }

    let store = CoordinatedContainerFileStore(rootURL: dir)
    let router = BallastCommandRouter(store: store)
    _ = try router.updateConfig(.init(features: .bridge))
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

    // 2. Direct execution_id lookup returns old ride without supplement, enforces activity_type/days/offset.
    let idResp = try await callTool(coach, name: "get_workouts", args: ["execution_id": .string(oldRide.externalUUID.uuidString)])
    let idText = try #require(idResp.result?.objectValue?["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)
    #expect(!idText.contains("Old Ride Note"))
    #expect(try router.workoutSupplement(for: oldRide.externalUUID)?.title == "Old Ride Note")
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
    #expect(statusObj["snapshotAvailable"] == .bool(true))
    #expect(statusObj["config"] == nil)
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

@Test func mcpReadsHealthStrengthWorkoutWithoutJoiningPrivateHevyLogs() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ballast-mcp-hevy-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }

    let store = CoordinatedContainerFileStore(rootURL: dir)
    let router = BallastCommandRouter(store: store)
    _ = try router.updateConfig(.init(features: .bridge))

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
    // Seed a legacy pre-split Hevy workout file on disk to prove MCP never reads or joins it.
    let legacyHevyDir = dir.appendingPathComponent("training/hevy/workouts", isDirectory: true)
    try FileManager.default.createDirectory(at: legacyHevyDir, withIntermediateDirectories: true)
    let legacyHevyJSON = """
    {"id":"hevy-1","title":"Upper Bench","startTime":"2026-12-14T13:00:00Z","endTime":"2026-12-14T13:50:00Z","linkedHealthWorkoutID":"\(hkID.uuidString)","exercises":[{"index":0,"title":"Bench Press (Barbell)","exerciseTemplateId":"tpl-bench","sets":[{"index":0,"type":"warmup","weightKg":40,"reps":8},{"index":1,"type":"normal","weightKg":90,"reps":6,"rpe":8.0}]}]}
    """
    try Data(legacyHevyJSON.utf8).write(to: legacyHevyDir.appendingPathComponent("2026-12-14_hevy-1.json"))

    try await grantAccess(store)
    let server = BallastMCPServer(store: store)
    let response = try await callTool(server, name: "get_workouts", args: ["execution_id": .string(hkID.uuidString)])
    let result = try #require(response.result?.objectValue)
    #expect(result["isError"] == .bool(false))
    let encoded = String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
    #expect(encoded.contains("strength_training"))
    for hidden in ["hevy_workout", "Upper Bench", "Bench Press", "tpl-bench", "hevy-1"] {
        #expect(!encoded.contains(hidden))
    }
}
