import Foundation
import Testing
import BulkheadHealth
@testable import BallastMCPCore

private func callMCP(_ server: BallastMCPServer, _ payload: String) async throws -> MCPResponse? {
    guard let out = await server.handleJSONData(Data(payload.utf8)) else { return nil }
    return try JSONDecoder().decode(MCPResponse.self, from: out)
}

@Test func mcpInitializesWithOnlyHealthSyncAndWorkoutKitTools() async throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ballast-mcp-list-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let store = CoordinatedContainerFileStore(rootURL: tempDir)
    _ = try BallastCommandRouter(store: store).updateConfig(.init(strengthScope: true))
    try await grantAccess(store)
    let server = BallastMCPServer(store: store)

    let initResp = try #require(await callMCP(server, #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#))
    #expect(initResp.error == nil)
    #expect(initResp.result?.objectValue?["protocolVersion"]?.stringValue == BallastMCPServer.protocolVersion)

    // Notification returns nil.
    let notifResp = try await callMCP(server, #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
    #expect(notifResp == nil)

    let listResp = try #require(await callMCP(server, #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#))
    let tools = try #require(listResp.result?.objectValue?["tools"]?.arrayValue)
    let names = Set(tools.compactMap { $0.objectValue?["name"]?.stringValue })
    #expect(names == [
        "read_health", "get_workouts", "get_sync_status", "request_ballast_sync",
        "read_training", "preview_training_change", "apply_training_change"
    ])
    #expect(tools.count == 7)
    // Compact definitions across the original 18 tools totaled 28,412 bytes.
    let bytes = try tools.reduce(0) { try $0 + JSONEncoder().encode($1).count }
    #expect(bytes <= 14_206)
    let old = try #require(await callMCP(server,
        #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"schedule_watch_workout","arguments":{}}}"#))
    #expect(old.error?.code == -32602)
}

@Test func mcpReadToolsReturnWorkoutsWithLapsDailySummariesAndSyncStatus() async throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ballast-mcp-reads-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let store = CoordinatedContainerFileStore(rootURL: tempDir)
    let now = Date()
    let run = WorkoutDeltaRecord(
        externalUUID: UUID(),
        activityType: "running",
        brandName: "Tempo 4x1K",
        start: now.addingTimeInterval(-3600),
        end: now.addingTimeInterval(-1800),
        durationSeconds: 1800,
        distanceMeters: 5200,
        averageHeartRateBPM: 162,
        effortScore: 7,
        segments: [
            WorkoutSegmentRecord(
                activityType: "running",
                start: now.addingTimeInterval(-3600),
                end: now.addingTimeInterval(-3360),
                durationSeconds: 240,
                distanceMeters: 1000,
                averageHeartRateBPM: 166
            )
        ]
    )
    try store.saveWorkout(run)
    try store.saveDailySummary(DailyHealthSummary(
        day: "2026-12-09",
        updatedAt: now,
        sleep: SleepSummary(totalHours: 7.4, deepHours: 1.5, remHours: 1.8, coreHours: 4.1),
        recovery: RecoverySummary(hrvSDNNMs: 65, restingHeartRateBPM: 50),
        bodyComposition: BodyCompositionSummary(weightKg: 75.8, sourceName: "Tare"),
        nutrition: NutritionSummary(energyKcal: 2400, proteinGrams: 180)
    ))
    try store.saveSyncStatus(SyncStatusRecord(
        lastSuccessAt: now,
        workoutsSyncedCount: 1,
        dailyDaysSyncedCount: 1,
        backgroundDeliveryEnabled: true
    ))

    try await grantAccess(store)
    let server = BallastMCPServer(store: store)

    // 1. get_workouts with segments
    let workoutsResp = try #require(await callMCP(
        server,
        #"{"jsonrpc":"2.0","id":10,"method":"tools/call","params":{"name":"get_workouts","arguments":{"activity_type":"running","include_segments":true}}}"#
    ))
    let workoutsText = try #require(workoutsResp.result?.objectValue?["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)
    let decodedWorkouts = try BulkheadHealthCodec.makeDecoder().decode([WorkoutDeltaRecord].self, from: Data(workoutsText.utf8))
    #expect(decodedWorkouts.count == 1)
    #expect(decodedWorkouts.first?.segments.count == 1)
    for execution in [run.externalUUID, UUID()] {
        let response = try #require(await callMCP(server,
            #"{"jsonrpc":"2.0","id":101,"method":"tools/call","params":{"name":"get_workouts","arguments":{"execution_id":"\#(execution)"}}}"#))
        let items = try #require(response.result?.objectValue?["structuredContent"]?.objectValue?["items"]?.arrayValue)
        #expect(items.count == (execution == run.externalUUID ? 1 : 0))
    }

    // 2. read_health by exact date
    let dailyResp = try #require(await callMCP(
        server,
        #"{"jsonrpc":"2.0","id":11,"method":"tools/call","params":{"name":"read_health","arguments":{"date":"2026-12-09"}}}"#
    ))
    let items = try #require(dailyResp.result?.objectValue?["structuredContent"]?.objectValue?["items"])
    let decodedDaily = try BulkheadHealthCodec.makeDecoder().decode([DailyHealthSummary].self, from: JSONEncoder().encode(items))
    #expect(decodedDaily.first?.bodyComposition?.weightKg == 75.8)
    #expect(decodedDaily.first?.nutrition?.proteinGrams == 180)

    // 3. get_sync_status
    let statusResp = try #require(await callMCP(
        server,
        #"{"jsonrpc":"2.0","id":12,"method":"tools/call","params":{"name":"get_sync_status","arguments":{}}}"#
    ))
    let status = try #require(statusResp.result?.objectValue?["structuredContent"]?.objectValue)
    #expect(status["workoutsOnDisk"] == .int(1))
    #expect(status["dailyDaysOnDisk"] == .int(1))
    #expect(status["snapshotAvailable"] == .bool(true))
    #expect(status["config"] == nil)
    let empty = BallastMCPServer(store: store, hasHealth: false)
    let unavailable = try #require(await callMCP(empty,
        #"{"jsonrpc":"2.0","id":13,"method":"tools/call","params":{"name":"get_sync_status","arguments":{"include_config":true}}}"#))
    let fields = try #require(unavailable.result?.objectValue?["structuredContent"]?.objectValue)
    #expect(fields["snapshotAvailable"] == .bool(false))
    #expect(fields["config"]?.objectValue != nil)
    #expect(fields["lastSuccessAt"] == nil && fields["workoutsOnDisk"] == nil)
}

@Test func singleRunDraftSurvivesWorkerTurnoverWithoutDoubleSubmitting() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = CoordinatedContainerFileStore(rootURL: root)
    try await grantAccess(store)
    let drafts = TrainingDrafts()
    // Each menu call constructs a new server, sharing only the active Mac session's drafts.
    func call(_ name: String, _ args: String, fails: Bool = false) async throws -> ToolFields {
        let server = BallastMCPServer(store: store, drafts: drafts)
        let response = try #require(await callMCP(server,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"\#(name)","arguments":\#(args)}}"#))
        let result = try #require(response.result?.objectValue)
        #expect(result["isError"] == .bool(fails))
        return try #require(result["structuredContent"]?.objectValue)
    }
    let session = UUID(), change = UUID()
    let day = BulkheadHealthCodec.dayString(from: Date().addingTimeInterval(86400))
    let batch = """
    {"change_id":"\(change)","base_revision":0,"actions":[{"kind":"put","slot":{
        "id":"\(session)","title":"8x200m Repeats","day":"\(day)","time":"08:00","time_zone":"UTC",
        "kind":"custom","activity":"running",
        "warmup":{"display_name":"Jog","goal_kind":"timeSeconds","goal_value":600},
        "blocks":[{"iterations":8,"work":{"goal_kind":"distanceMeters","goal_value":200},
                  "recovery":{"goal_kind":"timeSeconds","goal_value":90}}],
        "cooldown":{"display_name":"Easy","goal_kind":"timeSeconds","goal_value":300}
    }}]}
    """
    _ = try await call("preview_training_change", batch.replacingOccurrences(of: "running", with: "couch_surfing"), fails: true)
    let draft = try await call("preview_training_change", batch)
    let id = try #require(draft["draft_id"]?.stringValue)
    let router = BallastCommandRouter(store: store)
    #expect(try router.pendingTraining(agentID: "local").isEmpty)
    let args = #"{"draft_id":"\#(id)"}"#
    _ = try await call("apply_training_change", #"{"draft_id":"\#(id)","actions":[]}"#, fails: true)
    let submitted = try await call("apply_training_change", args)
    let replay = try await call("apply_training_change", args)
    #expect(submitted["id"] == .string(change.uuidString))
    #expect(submitted["status"] == .string("queued"))
    #expect(replay == submitted)
    let grant = try #require(router.agentGrant(agentID: "local"))
    #expect(try router.recentActivity(for: grant).map(\.id) == ["apply_training_change." + change.uuidString])
    let pending = try await call("read_training", #"{"view":"pending","status":"pending"}"#)
    let workouts = try #require(pending["workouts"]?.arrayValue)
    #expect(workouts.count == 1)
    #expect(workouts.first?.objectValue?["id"] == .string(session.uuidString))
    // A pending request is immutable until the phone processes it.
    for extra in ["", #","hard_delete":true"#] {
        let cancel = #"{"change_id":"\#(UUID())","base_revision":0,"actions":[{"kind":"cancel","id":"\#(session)"\#(extra)}]}"#
        _ = try await call("preview_training_change", cancel, fails: true)
    }
    #expect(try router.pendingTraining(agentID: "local").count == 1)
    #expect(try store.loadPlannedWorkouts().isEmpty)
}

@Test func mcpReadsRecoveryAndMedicationsWithoutJournal() async throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ballast-mcp-ballast-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let store = CoordinatedContainerFileStore(rootURL: tempDir)
    let now = Date()
    try store.saveDailySummary(DailyHealthSummary(
        day: "2026-12-09",
        updatedAt: now,
        sleep: SleepSummary(totalHours: 7.8, deepHours: 1.7, remHours: 1.9, coreHours: 4.2, awakeHours: 0.2),
        recovery: RecoverySummary(hrvSDNNMs: 68, hrvRMSSDMs: 64, hrvSampleContext: "sleep_rmssd", restingHeartRateBPM: 50, daytimeAverageHeartRateBPM: 70),
        activity: DailyActivitySummary(steps: 10_200, activeEnergyKcal: 650, exerciseMinutes: 50)
    ))

    try await grantAccess(store)
    let server = BallastMCPServer(store: store)

    _ = try BallastCommandRouter(store: store).updateConfig(.init(sleepGoalHours: 8))
    try store.saveJournalEntry(.init(day: "2026-12-09", tags: [.init(tag: "hidden")]))

    let cockpitResp = try #require(await callMCP(
        server,
        #"{"jsonrpc":"2.0","id":42,"method":"tools/call","params":{"name":"read_health","arguments":{"view":"cockpit","date":"2026-12-09"}}}"#
    ))
    #expect(cockpitResp.result?.objectValue?["isError"]?.boolValue == false)
    let cockpitText = try #require(cockpitResp.result?.objectValue?["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)
    let cockpit = try BulkheadHealthCodec.makeDecoder().decode(BallastCockpitSnapshot.self, from: Data(cockpitText.utf8))
    #expect(cockpit.day == "2026-12-09")
    #expect(cockpit.recovery != nil)
    #expect(cockpit.sleep?.targetNeedHours == 8.0)
    #expect(!cockpit.timeline.contains { $0.kind == .journal })

    let explainResp = try #require(await callMCP(
        server,
        #"{"jsonrpc":"2.0","id":43,"method":"tools/call","params":{"name":"read_health","arguments":{"view":"recovery","date":"2026-12-09"}}}"#
    ))
    #expect(explainResp.result?.objectValue?["isError"]?.boolValue == false)

    // Medication data always requires an explicit request.
    try store.saveMedicationsSnapshot(MedicationsSnapshot(
        updatedAt: Date(),
        medications: [MedicationRecord(displayName: "Vitamin D3", generalForm: "capsule", isArchived: false, hasSchedule: true)],
        recentDoses: [MedicationDoseRecord(medicationName: "Vitamin D3", loggedAt: Date(), scheduleType: "scheduled", status: "taken", doseQuantity: 2000, scheduledDoseQuantity: 2000, unit: "IU")]
    ))
    let medsResp = try #require(await callMCP(
        server,
        #"{"jsonrpc":"2.0","id":47,"method":"tools/call","params":{"name":"read_health","arguments":{"view":"medications","include_archived":false,"dose_days":30}}}"#
    ))
    #expect(medsResp.result?.objectValue?["isError"]?.boolValue == false)
    let medsText = try #require(medsResp.result?.objectValue?["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)
    let meds = try BulkheadHealthCodec.makeDecoder().decode(MedicationsSnapshot.self, from: Data(medsText.utf8))
    #expect(meds.medications.count == 1)
    #expect(meds.recentDoses.count == 1)
}
