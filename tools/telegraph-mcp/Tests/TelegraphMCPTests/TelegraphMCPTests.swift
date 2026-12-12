import Foundation
import Testing
import BulkheadHealth
@testable import TelegraphMCPCore

private func callMCP(_ server: TelegraphMCPServer, _ payload: String) async throws -> MCPResponse? {
    guard let out = await server.handleJSONData(Data(payload.utf8)) else { return nil }
    return try JSONDecoder().decode(MCPResponse.self, from: out)
}

@Test func mcpInitializeAndToolsListExposeAllBallastAndTelegraphTools() async throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("telegraph-mcp-list-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let store = CoordinatedContainerFileStore(rootURL: tempDir)
    _ = try BallastCommandRouter(store: store).updateConfig(.init(strengthScope: true, rawMacroMCPWriteScope: true))
    try await grantAccess(store)
    let server = TelegraphMCPServer(store: store)

    let initResp = try #require(await callMCP(server, #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#))
    #expect(initResp.error == nil)
    #expect(initResp.result?.objectValue?["protocolVersion"]?.stringValue == TelegraphMCPServer.protocolVersion)

    // Notification returns nil.
    let notifResp = try await callMCP(server, #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
    #expect(notifResp == nil)

    let listResp = try #require(await callMCP(server, #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#))
    let tools = try #require(listResp.result?.objectValue?["tools"]?.arrayValue)
    let names = Set(tools.compactMap { $0.objectValue?["name"]?.stringValue })
    #expect(names == [
        "get_training_change_status",
        "get_gram_targets",
        "set_gram_targets",
        "get_body_trends",
        "get_journal_entries",
        "remove_journal_tags",
        "get_cockpit_snapshot",
        "explain_recovery",
        "get_trends",
        "get_workouts",
        "get_daily_summary",
        "get_medications",
        "request_ballast_sync",
        "get_sync_status",
        "get_ballast_config",
        "set_ballast_config",
        "log_journal_entry",
        "get_journal_impacts",
        "get_training_context",
        "get_strength_context",
        "get_training_program",
        "preview_training_change",
        "apply_training_change",
        "schedule_watch_workout",
        "list_planned_workouts",
        "cancel_planned_workout",
        "log_gram_meal",
        "list_gram_meals",
        "cancel_gram_meal",
        "log_dietary_macros",
        "list_dietary_macros",
        "cancel_dietary_macros"
    ])
}

@Test func mcpReadToolsReturnWorkoutsWithLapsDailySummariesAndSyncStatus() async throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("telegraph-mcp-reads-\(UUID().uuidString)", isDirectory: true)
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
    let server = TelegraphMCPServer(store: store)

    // 1. get_workouts with segments
    let workoutsResp = try #require(await callMCP(
        server,
        #"{"jsonrpc":"2.0","id":10,"method":"tools/call","params":{"name":"get_workouts","arguments":{"activity_type":"running","include_segments":true}}}"#
    ))
    let workoutsText = try #require(workoutsResp.result?.objectValue?["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)
    let decodedWorkouts = try BulkheadHealthCodec.makeDecoder().decode([WorkoutDeltaRecord].self, from: Data(workoutsText.utf8))
    #expect(decodedWorkouts.count == 1)
    #expect(decodedWorkouts.first?.segments.count == 1)

    // 2. get_daily_summary by exact date
    let dailyResp = try #require(await callMCP(
        server,
        #"{"jsonrpc":"2.0","id":11,"method":"tools/call","params":{"name":"get_daily_summary","arguments":{"date":"2026-12-09"}}}"#
    ))
    let dailyText = try #require(dailyResp.result?.objectValue?["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)
    let decodedDaily = try BulkheadHealthCodec.makeDecoder().decode([DailyHealthSummary].self, from: Data(dailyText.utf8))
    #expect(decodedDaily.first?.bodyComposition?.weightKg == 75.8)
    #expect(decodedDaily.first?.nutrition?.proteinGrams == 180)

    // 3. get_sync_status
    let statusResp = try #require(await callMCP(
        server,
        #"{"jsonrpc":"2.0","id":12,"method":"tools/call","params":{"name":"get_sync_status","arguments":{}}}"#
    ))
    let statusText = try #require(statusResp.result?.objectValue?["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)
    #expect(statusText.contains("\"workoutsOnDisk\" : 1"))
    #expect(statusText.contains("\"dailyDaysOnDisk\" : 1"))
}

@Test func mcpWriteToolsValidateScheduleListAndCancelWatchWorkouts() async throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("telegraph-mcp-writes-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let store = CoordinatedContainerFileStore(rootURL: tempDir)
    try await grantAccess(store)
    let server = TelegraphMCPServer(store: store)
    let planID = UUID()

    // 1. Valid custom interval workout queues for review without editing the phone calendar.
    let schedResp = try #require(await callMCP(
        server,
        """
        {
          "jsonrpc": "2.0",
          "id": 20,
          "method": "tools/call",
          "params": {
            "name": "schedule_watch_workout",
            "arguments": {
              "id": "\(planID.uuidString)",
              "kind": "custom",
              "activity_type": "running",
              "display_name": "8x200m Repeats",
              "warmup": {"display_name": "Jog", "goal_kind": "timeSeconds", "goal_value": 600},
              "blocks": [
                {
                  "iterations": 8,
                  "work": {"display_name": "Fast 200m", "goal_kind": "distanceMeters", "goal_value": 200},
                  "recovery": {"display_name": "Walk", "goal_kind": "timeSeconds", "goal_value": 90}
                }
              ],
              "cooldown": {"display_name": "Easy", "goal_kind": "timeSeconds", "goal_value": 300}
            }
          }
        }
        """
    ))
    #expect(schedResp.result?.objectValue?["isError"]?.boolValue == false)

    // 2. Invalid workout (unknown activity) fails WorkoutKit validation and does NOT write file.
    let badResp = try #require(await callMCP(
        server,
        """
        {
          "jsonrpc": "2.0",
          "id": 21,
          "method": "tools/call",
          "params": {
            "name": "schedule_watch_workout",
            "arguments": {
              "kind": "custom",
              "activity_type": "couch_surfing",
              "display_name": "Invalid",
              "blocks": [{"iterations": 1, "work": {"goal_kind": "timeSeconds", "goal_value": 60}}]
            }
          }
        }
        """
    ))
    #expect(badResp.result?.objectValue?["isError"]?.boolValue == true)

    // 3. list_planned_workouts returns only the valid workout.
    let listResp = try #require(await callMCP(
        server,
        #"{"jsonrpc":"2.0","id":22,"method":"tools/call","params":{"name":"list_planned_workouts","arguments":{"status":"pending"}}}"#
    ))
    let listText = try #require(listResp.result?.objectValue?["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)
    let plans = try BulkheadHealthCodec.makeDecoder().decode([PlannedWatchWorkout].self, from: Data(listText.utf8))
    #expect(plans.count == 1)
    #expect(plans.first?.id == planID)

    // 4. Pending requests remain immutable until the phone reviews them.
    let cancelResp = try #require(await callMCP(
        server,
        """
        {"jsonrpc":"2.0","id":23,"method":"tools/call","params":{"name":"cancel_planned_workout","arguments":{"id":"\(planID.uuidString)"}}}
        """
    ))
    #expect(cancelResp.result?.objectValue?["isError"]?.boolValue == true)
    #expect(try store.loadPlannedWorkouts().isEmpty)

    // 5. Never let a hard delete orphan a scheduled workout.
    let deleteResp = try #require(await callMCP(
        server,
        """
        {"jsonrpc":"2.0","id":24,"method":"tools/call","params":{"name":"cancel_planned_workout","arguments":{"id":"\(planID.uuidString)","hard_delete":true}}}
        """
    ))
    #expect(deleteResp.result?.objectValue?["isError"]?.boolValue == true)
    #expect(try store.loadPlannedWorkouts().isEmpty)
}

@Test func mcpGramMealToolsValidateLogUpsertListAndCancelMeals() async throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("telegraph-mcp-gram-meals-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let store = CoordinatedContainerFileStore(rootURL: tempDir)
    try await grantAccess(store)
    let server = TelegraphMCPServer(store: store)
    let mealID = UUID()

    // 1. Valid log_gram_meal writes to inbox/gram-meals/ and surfaces in get_sync_status.
    let logResp = try #require(await callMCP(
        server,
        """
        {
          "jsonrpc": "2.0",
          "id": 30,
          "method": "tools/call",
          "params": {
            "name": "log_gram_meal",
            "arguments": {
              "id": "\(mealID.uuidString)",
              "date": "2026-12-09",
              "label": "Steak + Potato",
              "protein_points": 1.5,
              "carb_points": 1,
              "fat_points": 1,
              "fiber_grams": 6,
              "water_milliliters": 500,
              "emoji": "🥩",
              "note": "Post-workout dinner"
            }
          }
        }
        """
    ))
    #expect(logResp.result?.objectValue?["isError"]?.boolValue == false)
    let saved = try #require(try store.loadGramMeal(id: mealID))
    #expect(saved.estimatedCalories == 620.0)
    #expect(saved.status == .pending)
    #expect(saved.emoji == "🥩")

    // 2. Idempotent upsert preserves createdAt and updates macros.
    let upsertResp = try #require(await callMCP(
        server,
        """
        {
          "jsonrpc": "2.0",
          "id": 31,
          "method": "tools/call",
          "params": {
            "name": "log_gram_meal",
            "arguments": {
              "id": "\(mealID.uuidString)",
              "date": "2026-12-09",
              "label": "Ribeye + Sweet Potato",
              "protein_points": 2.0,
              "carb_points": 1.0,
              "fat_points": 1.5
            }
          }
        }
        """
    ))
    #expect(upsertResp.result?.objectValue?["isError"]?.boolValue == false)
    let upserted = try #require(try store.loadGramMeal(id: mealID))
    #expect(upserted.label == "Ribeye + Sweet Potato")
    #expect(upserted.estimatedCalories == 780.0)
    #expect(upserted.createdAt == saved.createdAt)

    // 3. Validation failures return isError=true and do not write invalid meals.
    let negativeResp = try #require(await callMCP(
        server,
        #"{"jsonrpc":"2.0","id":32,"method":"tools/call","params":{"name":"log_gram_meal","arguments":{"id":"\#(UUID().uuidString)","label":"Bad","protein_points":-1}}}"#
    ))
    #expect(negativeResp.result?.objectValue?["isError"]?.boolValue == true)

    let zeroResp = try #require(await callMCP(
        server,
        #"{"jsonrpc":"2.0","id":33,"method":"tools/call","params":{"name":"log_gram_meal","arguments":{"id":"\#(UUID().uuidString)","label":"Empty"}}}"#
    ))
    #expect(zeroResp.result?.objectValue?["isError"]?.boolValue == true)

    let badDateResp = try #require(await callMCP(
        server,
        #"{"jsonrpc":"2.0","id":34,"method":"tools/call","params":{"name":"log_gram_meal","arguments":{"id":"\#(UUID().uuidString)","date":"2026-02-30","label":"Bad Date","protein_points":1}}}"#
    ))
    #expect(badDateResp.result?.objectValue?["isError"]?.boolValue == true)

    // 4. list_gram_meals returns only the valid pending meal, and get_sync_status counts it.
    let listResp = try #require(await callMCP(
        server,
        #"{"jsonrpc":"2.0","id":35,"method":"tools/call","params":{"name":"list_gram_meals","arguments":{"status":"pending"}}}"#
    ))
    let listText = try #require(listResp.result?.objectValue?["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)
    let meals = try BulkheadHealthCodec.makeDecoder().decode([PlannedGramMeal].self, from: Data(listText.utf8))
    #expect(meals.count == 1)
    #expect(meals.first?.id == mealID)

    let statusResp = try #require(await callMCP(
        server,
        #"{"jsonrpc":"2.0","id":36,"method":"tools/call","params":{"name":"get_sync_status","arguments":{}}}"#
    ))
    let statusText = try #require(statusResp.result?.objectValue?["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)
    #expect(statusText.contains("\"pendingGramMealsOnDisk\" : 1"))

    // 5. Soft cancel marks `.cancelled` for Gram removal.
    let softCancelResp = try #require(await callMCP(
        server,
        """
        {"jsonrpc":"2.0","id":37,"method":"tools/call","params":{"name":"cancel_gram_meal","arguments":{"id":"\(mealID.uuidString)"}}}
        """
    ))
    #expect(softCancelResp.result?.objectValue?["isError"]?.boolValue == false)
    #expect(try store.loadGramMeal(id: mealID)?.status == .cancelled)

    // The agent cannot delete the inbox record before Gram reconciles a cancellation.
    let hardDeleteResp = try #require(await callMCP(
        server,
        """
        {"jsonrpc":"2.0","id":38,"method":"tools/call","params":{"name":"cancel_gram_meal","arguments":{"id":"\(mealID.uuidString)","hard_delete":true}}}
        """
    ))
    #expect(hardDeleteResp.result?.objectValue?["isError"]?.boolValue == true)
    #expect(try store.loadGramMeal(id: mealID)?.status == .cancelled)
}

@Test func mcpBallastCockpitConfigJournalAndOptionBDietaryMacrosRoundTrip() async throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("telegraph-mcp-ballast-\(UUID().uuidString)", isDirectory: true)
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
    let server = TelegraphMCPServer(store: store)

    // 1. set_ballast_config + get_ballast_config
    let denied = try #require(await callMCP(server,
        #"{"jsonrpc":"2.0","id":39,"method":"tools/call","params":{"name":"set_ballast_config","arguments":{"raw_macro_mcp_write_scope":true,"ai_mode":"applePrivateCloudCompute"}}}"#))
    #expect(denied.result?.objectValue?["isError"] == .bool(true))
    _ = try BallastCommandRouter(store: store).updateConfig(.init(rawMacroMCPWriteScope: true))
    let cfgResp = try #require(await callMCP(
        server,
        #"{"jsonrpc":"2.0","id":40,"method":"tools/call","params":{"name":"set_ballast_config","arguments":{"sleep_goal_hours":8.0}}}"#
    ))
    #expect(cfgResp.result?.objectValue?["isError"]?.boolValue == false)
    let cfgText = try #require(cfgResp.result?.objectValue?["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)
    let decodedCfg = try BulkheadHealthCodec.makeDecoder().decode(BallastConfig.self, from: Data(cfgText.utf8))
    #expect(decodedCfg.scopes.rawMacroMCPWrite == true)
    #expect(decodedCfg.aiMode == .off)
    #expect(decodedCfg.sleepGoalHours == 8.0)

    // 2. log_journal_entry
    let journalResp = try #require(await callMCP(
        server,
        #"{"jsonrpc":"2.0","id":41,"method":"tools/call","params":{"name":"log_journal_entry","arguments":{"date":"2026-12-09","tags":["sauna",{"tag":"caffeine","value":200,"unit":"mg"}],"note":"Morning espresso + evening sauna"}}}"#
    ))
    #expect(journalResp.result?.objectValue?["isError"]?.boolValue == false)

    // 3. get_cockpit_snapshot + explain_recovery
    let cockpitResp = try #require(await callMCP(
        server,
        #"{"jsonrpc":"2.0","id":42,"method":"tools/call","params":{"name":"get_cockpit_snapshot","arguments":{"date":"2026-12-09"}}}"#
    ))
    #expect(cockpitResp.result?.objectValue?["isError"]?.boolValue == false)
    let cockpitText = try #require(cockpitResp.result?.objectValue?["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)
    let cockpit = try BulkheadHealthCodec.makeDecoder().decode(BallastCockpitSnapshot.self, from: Data(cockpitText.utf8))
    #expect(cockpit.day == "2026-12-09")
    #expect(cockpit.recovery != nil)
    #expect(cockpit.sleep?.targetNeedHours == 8.0)
    #expect(cockpit.timeline.contains { $0.kind == .journal })

    let explainResp = try #require(await callMCP(
        server,
        #"{"jsonrpc":"2.0","id":43,"method":"tools/call","params":{"name":"explain_recovery","arguments":{"date":"2026-12-09"}}}"#
    ))
    #expect(explainResp.result?.objectValue?["isError"]?.boolValue == false)

    // 4. Option B log_dietary_macros + list_dietary_macros + cancel_dietary_macros
    let entryID = UUID()
    let logMacroResp = try #require(await callMCP(
        server,
        """
        {"jsonrpc":"2.0","id":44,"method":"tools/call","params":{"name":"log_dietary_macros","arguments":{"id":"\(entryID.uuidString)","date":"2026-12-09","label":"Chicken Burrito Bowl","energy_kcal":740,"protein_grams":58,"carbohydrates_grams":72,"fat_grams":24}}}
        """
    ))
    #expect(logMacroResp.result?.objectValue?["isError"]?.boolValue == false)
    #expect(try store.loadDietaryEntry(id: entryID)?.energyKcal == 740)

    let listMacroResp = try #require(await callMCP(
        server,
        #"{"jsonrpc":"2.0","id":45,"method":"tools/call","params":{"name":"list_dietary_macros","arguments":{"status":"pending","date":"2026-12-09"}}}"#
    ))
    let listMacroText = try #require(listMacroResp.result?.objectValue?["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)
    let entries = try BulkheadHealthCodec.makeDecoder().decode([PlannedDietaryEntry].self, from: Data(listMacroText.utf8))
    #expect(entries.count == 1)

    let cancelMacroResp = try #require(await callMCP(
        server,
        """
        {"jsonrpc":"2.0","id":46,"method":"tools/call","params":{"name":"cancel_dietary_macros","arguments":{"id":"\(entryID.uuidString)"}}}
        """
    ))
    #expect(cancelMacroResp.result?.objectValue?["isError"]?.boolValue == false)
    #expect(try store.loadDietaryEntry(id: entryID)?.status == .cancelled)

    // 5. get_medications (Slice 3 iOS 26 read-only clinical confounder context)
    try store.saveMedicationsSnapshot(MedicationsSnapshot(
        updatedAt: Date(),
        medications: [MedicationRecord(displayName: "Vitamin D3", generalForm: "capsule", isArchived: false, hasSchedule: true)],
        recentDoses: [MedicationDoseRecord(medicationName: "Vitamin D3", loggedAt: Date(), scheduleType: "scheduled", status: "taken", doseQuantity: 2000, scheduledDoseQuantity: 2000, unit: "IU")]
    ))
    let medsResp = try #require(await callMCP(
        server,
        #"{"jsonrpc":"2.0","id":47,"method":"tools/call","params":{"name":"get_medications","arguments":{"include_archived":false,"dose_days":30}}}"#
    ))
    #expect(medsResp.result?.objectValue?["isError"]?.boolValue == false)
    let medsText = try #require(medsResp.result?.objectValue?["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)
    let meds = try BulkheadHealthCodec.makeDecoder().decode(MedicationsSnapshot.self, from: Data(medsText.utf8))
    #expect(meds.medications.count == 1)
    #expect(meds.recentDoses.count == 1)
}
