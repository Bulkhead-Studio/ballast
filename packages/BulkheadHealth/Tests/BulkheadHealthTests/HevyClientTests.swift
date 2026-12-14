import Foundation
import Testing
@testable import BulkheadHealth

private final class RecordedHevyRequests: @unchecked Sendable {
    private let lock = NSLock()
    var requests: [(method: String, path: String, query: String, body: String)] = []

    func record(_ request: URLRequest) {
        lock.withLock {
            let method = request.httpMethod ?? "GET"
            let path = request.url?.path ?? ""
            let query = request.url?.query ?? ""
            let body = request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            requests.append((method, path, query, body))
        }
    }
}

private func httpResponse(url: URL, status: Int = 200) -> HTTPURLResponse {
    HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
}

@Test func hevyMergedStrengthExerciseGroupsBackoffSetsAndStopsOnSupersets() {
    var benchTop = StrengthExercise(
        name: "Barbell Bench Press",
        sets: 3,
        minReps: 6,
        maxReps: 8,
        load: 90,
        unit: "kg",
        rpe: 7.5,
        restSeconds: 210
    )
    benchTop.variantID = "bench.bar"
    benchTop.warmups = [WarmupSet(count: 8, load: 20), WarmupSet(count: 5, load: 60)]
    var benchBackoff = StrengthExercise(
        name: "Barbell Bench Press",
        sets: 1,
        minReps: 10,
        maxReps: 12,
        load: 60,
        unit: "kg",
        rpe: 8.0,
        restSeconds: 180
    )
    benchBackoff.variantID = "bench.bar"
    var chin = StrengthExercise(
        name: "Weighted Chin-Up",
        group: "A",
        sets: 3,
        minReps: 6,
        maxReps: 8,
        load: 15,
        unit: "kg",
        restSeconds: 120
    )
    chin.variantID = "pullup"
    var dip = StrengthExercise(
        name: "Weighted Dip",
        group: "A",
        sets: 3,
        minReps: 8,
        maxReps: 10,
        load: 15,
        unit: "kg",
        restSeconds: 120
    )
    dip.variantID = "dip.assisted"

    let merged = MergedStrengthExercise.group([benchTop, benchBackoff, chin, dip])
    #expect(merged.count == 3)
    #expect(merged[0].name == "Barbell Bench Press")
    #expect(merged[0].warmups.count == 2)
    #expect(merged[0].blocks.count == 2)
    #expect(merged[0].blocks[0].isBackoff == false)
    #expect(merged[0].blocks[1].isBackoff == true)
    #expect(merged[0].totalWorkingSets == 4)
    #expect(merged[1].name == "Weighted Chin-Up")
    #expect(merged[2].name == "Weighted Dip")
}

@Test func hevyRoutineSyncCreatesUpdatesSkipsByDigestAndNeverTouchesOtherFolders() async throws {
    let recorder = RecordedHevyRequests()
    let transport: HevyHTTPTransport = { request in
        recorder.record(request)
        guard let url = request.url else { throw HevyError.invalidEndpoint }
        #expect(request.value(forHTTPHeaderField: "api-key") == "test-key-123")

        switch (request.httpMethod ?? "GET", url.path) {
        case ("GET", "/v1/workouts/count"):
            return (Data(#"{"workout_count":42}"#.utf8), httpResponse(url: url))
        case ("GET", "/v1/exercise_templates"):
            let payload = #"""
            {"page":1,"page_count":1,"exercise_templates":[
              {"id":"tpl-bench","title":"Bench Press (Barbell)","type":"weight_reps","primary_muscle_group":"chest","secondary_muscle_groups":["triceps","shoulders"],"equipment":"barbell","is_custom":false},
              {"id":"tpl-row","title":"Bent Over Row (Barbell)","type":"weight_reps","primary_muscle_group":"upper_back","secondary_muscle_groups":["lats","biceps"],"equipment":"barbell","is_custom":false}
            ]}
            """#
            return (Data(payload.utf8), httpResponse(url: url))
        case ("GET", "/v1/routine_folders"):
            let payload = #"{"page":1,"page_count":1,"routine_folders":[{"id":10,"title":"My Custom Folder","index":0}]}"#
            return (Data(payload.utf8), httpResponse(url: url))
        case ("POST", "/v1/routine_folders"):
            let payload = #"{"routine_folder":{"id":77,"title":"Ballast","index":0}}"#
            return (Data(payload.utf8), httpResponse(url: url))
        case ("GET", "/v1/routines"):
            return (Data(#"{"page":1,"page_count":1,"routines":[]}"#.utf8), httpResponse(url: url))
        case ("POST", "/v1/routines"):
            let payload = #"{"routine":[{"id":"rtn-u2"}]}"#
            return (Data(payload.utf8), httpResponse(url: url))
        case ("PUT", "/v1/routines/rtn-u2"):
            let body = request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            #expect(!body.contains("folder_id"))
            return (Data(#"{"routine":{"id":"rtn-u2"}}"#.utf8), httpResponse(url: url))
        default:
            Issue.record("Unexpected Hevy request: \(request.httpMethod ?? "") \(url.path)")
            return (Data("{}".utf8), httpResponse(url: url, status: 404))
        }
    }

    let client = HevyClient(transport: transport)
    let count = try await client.validateAPIKey("test-key-123")
    #expect(count == 42)

    let now = BulkheadHealthCodec.parseISO8601("2026-12-14T10:00:00Z")!
    let slotID = UUID()
    var benchMain = StrengthExercise(
        name: "Barbell Bench Press",
        sets: 3, minReps: 6, maxReps: 8, load: 90, unit: "kg", rpe: 7.5, restSeconds: 210
    )
    benchMain.variantID = "bench.bar"
    benchMain.warmups = [WarmupSet(count: 8, load: 20)]
    var benchDrop = StrengthExercise(
        name: "Barbell Bench Press",
        sets: 1, minReps: 10, maxReps: 10, load: 60, unit: "kg", restSeconds: 180
    )
    benchDrop.variantID = "bench.bar"
    var slot = TrainingSlot(
        id: slotID,
        day: "2026-12-14",
        timeZone: "UTC",
        title: "U2 — Bench & Row",
        activity: "strength_training",
        exercises: [benchMain, benchDrop]
    )
    let entry = TrainingEntry(slot: slot)
    var state = HevySyncState()

    // First sync creates Ballast folder + 1 merged routine (4 working + 1 warmup = 5 sets in 1 exercise).
    let report1 = try await client.syncPlannedRoutines(
        apiKey: "test-key-123",
        entries: [entry],
        library: StrengthLibrary(),
        state: &state,
        now: now
    )
    #expect(report1.folderID == .int(77))
    #expect(report1.createdCount == 1)
    #expect(report1.updatedCount == 0)
    #expect(state.routineID(for: slotID) == "rtn-u2")
    let postReq = try #require(recorder.requests.first { $0.method == "POST" && $0.path == "/v1/routines" })
    #expect(postReq.body.contains("tpl-bench"))
    #expect(postReq.body.contains(#""type":"warmup""#))
    #expect(postReq.body.contains(#""folder_id":77"#))

    // Second sync with identical slot skips network PUT via digest match.
    let report2 = try await client.syncPlannedRoutines(
        apiKey: "test-key-123",
        entries: [entry],
        library: StrengthLibrary(),
        state: &state,
        now: now
    )
    #expect(report2.createdCount == 0)
    #expect(report2.updatedCount == 0)
    #expect(report2.unchangedCount == 1)

    // Updating load triggers PUT /v1/routines/rtn-u2 without folder_id.
    slot.exercises[0].load = 92.5
    let updatedEntry = TrainingEntry(slot: slot)
    let report3 = try await client.syncPlannedRoutines(
        apiKey: "test-key-123",
        entries: [updatedEntry],
        library: StrengthLibrary(),
        state: &state,
        now: now
    )
    #expect(report3.updatedCount == 1)
    #expect(recorder.requests.contains { $0.method == "PUT" && $0.path == "/v1/routines/rtn-u2" })
}

@Test func hevyWorkoutEventsDeltaSyncHealthMatchingAndMuscleVolume() async throws {
    let transport: HevyHTTPTransport = { request in
        guard let url = request.url else { throw HevyError.invalidEndpoint }
        if url.path == "/v1/workouts/events" {
            let payload = #"""
            {
              "page": 1,
              "page_count": 1,
              "events": [
                {
                  "type": "deleted",
                  "id": "w-deleted"
                },
                {
                  "type": "updated",
                  "workout": {
                    "id": "w-100",
                    "title": "U2 — Bench & Chins",
                    "start_time": "2026-12-14T13:00:00Z",
                    "end_time": "2026-12-14T13:52:00Z",
                    "exercises": [
                      {
                        "index": 0,
                        "title": "Bench Press (Barbell)",
                        "exercise_template_id": "tpl-bench",
                        "sets": [
                          {"index": 0, "type": "warmup", "weight_kg": 40, "reps": 8},
                          {"index": 1, "type": "normal", "weight_kg": 90, "reps": 6, "rpe": 7.5},
                          {"index": 2, "type": "normal", "weight_kg": 90, "reps": 6, "rpe": 8.0},
                          {"index": 3, "type": "normal", "weight_kg": 60, "reps": 10, "rpe": 8.0}
                        ]
                      }
                    ]
                  }
                }
              ]
            }
            """#
            return (Data(payload.utf8), httpResponse(url: url))
        }
        return (Data("{}".utf8), httpResponse(url: url, status: 404))
    }

    let client = HevyClient(transport: transport)
    var state = HevySyncState(
        lastEventCursor: "2026-12-14T12:00:00Z",
        cachedTemplates: [
            HevyExerciseTemplate(id: "tpl-bench", title: "Bench Press (Barbell)", primaryMuscleGroup: "chest", secondaryMuscleGroups: ["triceps", "shoulders"])
        ]
    )
    let now = BulkheadHealthCodec.parseISO8601("2026-12-14T14:00:00Z")!
    let delta = try await client.syncWorkouts(apiKey: "key", state: &state, now: now)
    #expect(delta.deletedIDs == ["w-deleted"])
    #expect(delta.upserted.count == 1)

    var hevyWorkout = try #require(delta.upserted.first)
    #expect(hevyWorkout.workingSetCount == 3)
    #expect(abs(hevyWorkout.totalTonnageKg - (90 * 6 + 90 * 6 + 60 * 10)) < 0.01)

    // 1:1 HealthKit matching within tolerance.
    let hkID = UUID()
    let hkWorkout = WorkoutDeltaRecord(
        externalUUID: hkID,
        activityType: "strength_training",
        start: BulkheadHealthCodec.parseISO8601("2026-12-14T13:00:25Z")!,
        end: BulkheadHealthCodec.parseISO8601("2026-12-14T13:52:10Z")!,
        durationSeconds: 3105,
        sourceName: "Hevy"
    )
    let matched = HevyClient.matchToHealthWorkouts(hevyWorkouts: [hevyWorkout], healthWorkouts: [hkWorkout])
    #expect(matched[hkID]?.id == "w-100")

    hevyWorkout.linkedHealthWorkoutID = hkID

    // Container roundtrip & MuscleVolumeEngine calculation.
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ballast-hevy-test-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    try store.saveHevyState(state)
    try store.saveHevyWorkout(hevyWorkout)

    let loaded = try store.loadHevyWorkout(linkedHealthWorkoutID: hkID)
    #expect(loaded?.id == "w-100")
    #expect(loaded?.workingSetCount == 3)

    let volume = MuscleVolumeEngine.weeklyVolume(
        calendar: TrainingCalendar(),
        hevyWorkouts: [hevyWorkout],
        hevyTemplates: state.templatesByID,
        fromDay: "2026-12-14",
        throughDay: "2026-12-14",
        timeZone: .gmt
    )
    #expect(volume.totalPerformedSets == 3)
    let chest = try #require(volume.performed.first { $0.muscle == .chest })
    #expect(chest.directSets == 3)
    #expect(chest.hardSets == 3.0)
    #expect(abs(chest.tonnageKg - 1680.0) < 0.1)

    // Enriched WorkoutFinish carries Hevy summary metadata without leaking vitals.
    let finish = try #require(WorkoutFinish(hkWorkout, hevy: hevyWorkout))
    #expect(finish.id == hkID)
    #expect(finish.hevyWorkoutID == "w-100")
    #expect(finish.workingSets == 3)
    #expect(finish.tonnageKg == 1680.0)

    // Reverse variant matching resolves canonical Hevy exercise titles to Ballast anatomy.
    let matchedVariant = try #require(HevyExerciseMatcher.matchVariant(title: "Bench Press (Barbell)", library: StrengthLibrary()))
    #expect(matchedVariant.id == "bench.bar")
    #expect(matchedVariant.primaryMuscles == [.chest])
}

@Test func hevyCustomTemplateAcceptsIntegerIDAndReusesExistingBallastRoutines() async throws {
    let recorder = RecordedHevyRequests()
    let transport: HevyHTTPTransport = { request in
        recorder.record(request)
        guard let url = request.url else { throw HevyError.invalidEndpoint }
        switch (request.httpMethod ?? "GET", url.path) {
        case ("GET", "/v1/exercise_templates"):
            let payload = #"""
            {"page":1,"page_count":1,"exercise_templates":[
              {"id":"tpl-rdl","title":"Single Leg Romanian Deadlift (Dumbbell)","type":"weight_reps","primary_muscle_group":"hamstrings","equipment":"dumbbell","is_custom":false},
              {"id":"tpl-pistol","title":"Assisted Pistol Squats","type":"bodyweight_assisted_reps","primary_muscle_group":"quadriceps","equipment":"none","is_custom":false},
              {"id":"tpl-revcurl","title":"Incline Reverse Curls (Dumbells)","type":"weight_reps","primary_muscle_group":"forearms","equipment":"dumbbell","is_custom":true},
              {"id":"tpl-trx","title":"TRX Hamstring Curl","type":"reps_only","primary_muscle_group":"hamstrings","equipment":"none","is_custom":true}
            ]}
            """#
            return (Data(payload.utf8), httpResponse(url: url))
        case ("GET", "/v1/routine_folders"):
            return (Data(#"{"page":1,"page_count":1,"routine_folders":[{"id":4367326,"title":"Ballast","index":0}]}"#.utf8), httpResponse(url: url))
        case ("GET", "/v1/routines"):
            // Routine already exists in Ballast folder (should reuse via PUT) + unrelated routine in another folder (never touched).
            let payload = #"""
            {"page":1,"page_count":1,"routines":[
              {"id":"rtn-other","title":"L1 — Lower","folder_id":999},
              {"id":"rtn-existing","title":"L1 — Lower","folder_id":4367326}
            ]}
            """#
            return (Data(payload.utf8), httpResponse(url: url))
        case ("POST", "/v1/exercise_templates"):
            // Hevy OpenAPI spec returns an integer id on POST /v1/exercise_templates.
            return (Data(#"{"id":987654}"#.utf8), httpResponse(url: url, status: 200))
        case ("PUT", "/v1/routines/rtn-existing"):
            let body = request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            #expect(body.contains(#""exercise_template_id":"tpl-rdl""#))
            #expect(body.contains(#""exercise_template_id":"tpl-pistol""#))
            #expect(body.contains(#""exercise_template_id":"tpl-revcurl""#))
            #expect(body.contains(#""exercise_template_id":"987654""#))
            #expect(!body.contains("tpl-trx"))
            return (Data(#"{"routine":{"id":"rtn-existing"}}"#.utf8), httpResponse(url: url))
        default:
            Issue.record("Unexpected Hevy request: \(request.httpMethod ?? "") \(url.path)")
            return (Data("{}".utf8), httpResponse(url: url, status: 404))
        }
    }

    let client = HevyClient(transport: transport)
    let now = BulkheadHealthCodec.parseISO8601("2026-12-14T10:00:00Z")!
    let slotID = UUID()
    let slot = TrainingSlot(
        id: slotID,
        day: "2026-12-15",
        timeZone: "UTC",
        title: "L1 — Lower",
        activity: "strength_training",
        exercises: [
            StrengthExercise(name: "Single-leg RDL (DB)", sets: 3, minReps: 8, maxReps: 10),
            StrengthExercise(name: "Assisted pistol squat", sets: 3, minReps: 6, maxReps: 8),
            StrengthExercise(name: "Incline reverse curl (DB)", sets: 3, minReps: 10, maxReps: 12),
            StrengthExercise(name: "Nordic hamstring curl", sets: 3, minReps: 5, maxReps: 8)
        ]
    )
    var state = HevySyncState()
    let report = try await client.syncPlannedRoutines(
        apiKey: "key",
        entries: [TrainingEntry(slot: slot)],
        library: StrengthLibrary(),
        state: &state,
        now: now
    )

    #expect(report.folderID == .int(4367326))
    #expect(report.createdCount == 0)
    #expect(report.updatedCount == 1)
    #expect(state.routineID(for: slotID) == "rtn-existing")
    // Only Nordic hamstring curl should create a custom exercise; the other 3 matched existing templates.
    let createdTemplates = recorder.requests.filter { $0.method == "POST" && $0.path == "/v1/exercise_templates" }
    #expect(createdTemplates.count == 1)
    #expect(createdTemplates[0].body.contains("Nordic hamstring curl"))
    // Never duplicated POST /v1/routines or touched rtn-other.
    #expect(!recorder.requests.contains { $0.method == "POST" && $0.path == "/v1/routines" })
    #expect(!recorder.requests.contains { $0.path.contains("rtn-other") })
}

@Test func hevyPostRoutineEmpty201FallsBackToLookupAndFractionalSetNumbersDecode() async throws {
    let transport: HevyHTTPTransport = { request in
        guard let url = request.url else { throw HevyError.invalidEndpoint }
        switch (request.httpMethod ?? "GET", url.path) {
        case ("GET", "/v1/exercise_templates"):
            return (Data(#"{"page":1,"page_count":1,"exercise_templates":[{"id":"tpl-b","title":"Bench Press (Barbell)","is_custom":false}]}"#.utf8), httpResponse(url: url))
        case ("GET", "/v1/routine_folders"):
            return (Data(#"{"page":1,"page_count":1,"routine_folders":[{"id":7,"title":"Ballast","index":0.0}]}"#.utf8), httpResponse(url: url))
        case ("POST", "/v1/routines"):
            // OpenAPI oneOf permits an empty {} 201 body on POST /v1/routines.
            return (Data("{}".utf8), httpResponse(url: url, status: 201))
        case ("GET", "/v1/routines"):
            return (Data(#"{"page":1,"page_count":1,"routines":[{"id":"rtn-found","title":"Push Day","folder_id":7}]}"#.utf8), httpResponse(url: url))
        default:
            return (Data("{}".utf8), httpResponse(url: url, status: 404))
        }
    }

    // Also verify fractional JSON numbers in WorkoutSet (OpenAPI type: number) decode without failing.
    let setJSON = Data(#"{"index":1.0,"type":"normal","weight_kg":82.5,"reps":8.0,"duration_seconds":45.5,"rpe":8.5}"#.utf8)
    let set = try JSONDecoder().decode(HevyLoggedSet.self, from: setJSON)
    #expect(set.index == 1)
    #expect(set.reps == 8)
    #expect(set.durationSeconds == 46)

    // Verify POST /v1/routines with empty {} falls back cleanly when slot is unmapped on initial empty GET -> POST -> lookup.
    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func next() -> Int { lock.withLock { count += 1; return count } }
    }
    let counter = Counter()
    let statefulTransport: HevyHTTPTransport = { request in
        if request.httpMethod == "GET", request.url?.path == "/v1/routines" {
            if counter.next() == 1 {
                return (Data(#"{"page":1,"page_count":1,"routines":[]}"#.utf8), httpResponse(url: request.url!))
            }
        }
        return try await transport(request)
    }

    let client = HevyClient(transport: statefulTransport)
    let now = BulkheadHealthCodec.parseISO8601("2026-12-14T10:00:00Z")!
    let slotID = UUID()
    let slot = TrainingSlot(
        id: slotID,
        day: "2026-12-15",
        timeZone: "UTC",
        title: "Push Day",
        activity: "strength_training",
        exercises: [StrengthExercise(name: "Barbell Bench Press", sets: 3, minReps: 6, maxReps: 8)]
    )
    var state = HevySyncState()
    let report = try await client.syncPlannedRoutines(
        apiKey: "key",
        entries: [TrainingEntry(slot: slot)],
        library: StrengthLibrary(),
        state: &state,
        now: now
    )
    #expect(report.createdCount == 1)
    #expect(state.routineID(for: slotID) == "rtn-found")
}

@Test func hevyDecodingErrorNamesEndpointAndFailingKey() async throws {
    let client = HevyClient { request in
        (Data(#"{"wrong_key":1}"#.utf8), httpResponse(url: request.url!))
    }
    do {
        _ = try await client.validateAPIKey("key")
        Issue.record("Expected decodingFailed")
    } catch HevyError.decodingFailed(let detail) {
        #expect(detail.contains("GET /v1/workouts/count"))
        #expect(detail.contains("workout_count"))
    }
}

@Test func hevyMatcherVetoesEquipmentAndModifierConflictsAndNormalizesMusclePlurals() {
    let templates: [HevyExerciseTemplate] = [
        HevyExerciseTemplate(id: "tpl-rdl-db", title: "Single Leg Romanian Deadlift (Dumbbell)", equipment: "dumbbell"),
        HevyExerciseTemplate(id: "tpl-inc-bench", title: "Incline Bench Press (Dumbbell)", equipment: "dumbbell"),
        HevyExerciseTemplate(id: "tpl-bicep", title: "Bicep Curl (Dumbbell)", equipment: "dumbbell"),
        HevyExerciseTemplate(id: "tpl-tricep", title: "Triceps Pushdown", equipment: "cable"),
        HevyExerciseTemplate(id: "tpl-rev-fly", title: "Chest Supported Reverse Fly (Dumbbell)", equipment: "dumbbell")
    ]
    let lib = StrengthLibrary()

    // Equipment conflict veto: Kettlebell / Barbell must NEVER match Dumbbell template.
    #expect(HevyExerciseMatcher.match(exercise: StrengthExercise(name: "Single-leg RDL (KB)"), library: lib, templates: templates) == nil)
    #expect(HevyExerciseMatcher.match(exercise: StrengthExercise(name: "Single-leg RDL (BB)"), library: lib, templates: templates) == nil)
    // Modifier conflict veto: Decline must NEVER match Incline.
    #expect(HevyExerciseMatcher.match(exercise: StrengthExercise(name: "Decline Bench Press (DB)"), library: lib, templates: templates) == nil)
    // Symmetric plural/singular muscle matching + equipment-unspecified match still work.
    #expect(HevyExerciseMatcher.match(exercise: StrengthExercise(name: "Biceps Curl (DB)"), library: lib, templates: templates)?.id == "tpl-bicep")
    #expect(HevyExerciseMatcher.match(exercise: StrengthExercise(name: "Tricep Pushdown"), library: lib, templates: templates)?.id == "tpl-tricep")
    #expect(HevyExerciseMatcher.match(exercise: StrengthExercise(name: "Chest-supported reverse fly"), library: lib, templates: templates)?.id == "tpl-rev-fly")
}

@Test func hevyCustomTemplateRejectsNonIDPayloadsAndDuplicateTitleSlotsNeverCollide() async throws {
    // 1. Non-ID responses (null, true, empty JSON string, HTML) must NOT poison cachedTemplates; self-heal refreshes instead.
    for bogus in ["null", "true", "\"\"", "<html>\n<body>502</body>\n</html>"] {
        let client = HevyClient { request in
            (Data(bogus.utf8), httpResponse(url: request.url!, status: 200))
        }
        do {
            _ = try await client.createCustomExerciseTemplate(apiKey: "key", title: "Nordic Curl")
            Issue.record("Expected decodingFailed for bogus payload: \(bogus)")
        } catch HevyError.decodingFailed {
            // Expected
        }
    }

    // 2. Leading-zero numeric hex IDs stay verbatim when returned by POST /v1/exercise_templates.
    let hexClient = HevyClient { request in
        (Data(#"{"id":"04829173"}"#.utf8), httpResponse(url: request.url!, status: 200))
    }
    let hexID = try await hexClient.createCustomExerciseTemplate(apiKey: "key", title: "Custom Hex")
    #expect(hexID == "04829173")

    // 3. Duplicate-title upcoming slots (slot1 mapped to 404 deleted routine, slot2 unmapped) must never collide on one routine ID.
    final class StateBox: @unchecked Sendable {
        private let lock = NSLock()
        var created = false
        func markCreated() { lock.withLock { created = true } }
        func isCreated() -> Bool { lock.withLock { created } }
    }
    let box = StateBox()
    let transport: HevyHTTPTransport = { request in
        guard let url = request.url else { throw HevyError.invalidEndpoint }
        switch (request.httpMethod ?? "GET", url.path) {
        case ("GET", "/v1/exercise_templates"):
            return (Data(#"{"page":1,"page_count":1,"exercise_templates":[{"id":"tpl-b","title":"Bench Press (Barbell)","is_custom":false}]}"#.utf8), httpResponse(url: url))
        case ("GET", "/v1/routine_folders"):
            return (Data(#"{"page":1,"page_count":1,"routine_folders":[{"id":7,"title":"Ballast","index":0}]}"#.utf8), httpResponse(url: url))
        case ("GET", "/v1/routines"):
            if box.isCreated() {
                let payload = #"{"page":1,"page_count":1,"routines":[{"id":"rtn-pre","title":"Push Day","folder_id":7},{"id":"rtn-new","title":"Push Day","folder_id":7}]}"#
                return (Data(payload.utf8), httpResponse(url: url))
            } else {
                let payload = #"{"page":1,"page_count":1,"routines":[{"id":"rtn-pre","title":"Push Day","folder_id":7}]}"#
                return (Data(payload.utf8), httpResponse(url: url))
            }
        case ("PUT", "/v1/routines/rtn-deleted"):
            return (Data("{}".utf8), httpResponse(url: url, status: 404))
        case ("POST", "/v1/routines"):
            box.markCreated()
            return (Data("{}".utf8), httpResponse(url: url, status: 201))
        case ("PUT", "/v1/routines/rtn-pre"):
            return (Data(#"{"routine":{"id":"rtn-pre"}}"#.utf8), httpResponse(url: url))
        default:
            Issue.record("Unexpected request: \(request.httpMethod ?? "") \(url.path)")
            return (Data("{}".utf8), httpResponse(url: url, status: 404))
        }
    }

    let client = HevyClient(transport: transport)
    let now = BulkheadHealthCodec.parseISO8601("2026-12-14T10:00:00Z")!
    let slot1ID = UUID()
    let slot2ID = UUID()
    let slot1 = TrainingSlot(id: slot1ID, day: "2026-12-14", timeZone: "UTC", title: "Push Day", activity: "strength_training", exercises: [StrengthExercise(name: "Barbell Bench Press", sets: 3, minReps: 6, maxReps: 8)])
    let slot2 = TrainingSlot(id: slot2ID, day: "2026-12-21", timeZone: "UTC", title: "Push Day", activity: "strength_training", exercises: [StrengthExercise(name: "Barbell Bench Press", sets: 4, minReps: 8, maxReps: 10)])
    var state = HevySyncState(routineIDBySlot: [slot1ID.uuidString: "rtn-deleted"], routineDigestBySlot: [slot1ID.uuidString: "stale"])

    let report = try await client.syncPlannedRoutines(
        apiKey: "key",
        entries: [TrainingEntry(slot: slot1), TrainingEntry(slot: slot2)],
        library: StrengthLibrary(),
        state: &state,
        now: now
    )
    #expect(report.createdCount == 1)
    #expect(report.updatedCount == 1)
    #expect(state.routineID(for: slot1ID) == "rtn-new")
    #expect(state.routineID(for: slot2ID) == "rtn-pre")
    #expect(state.routineID(for: slot1ID) != state.routineID(for: slot2ID))
}
