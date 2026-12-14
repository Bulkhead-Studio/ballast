// HevyClient — Direct zero-backend Hevy API v1 routine push, workout event delta sync, and HealthKit matcher.
// INVARIANT: Strict HTTPS api.hevyapp.com allowlist; API key sent only via `api-key` header; never touches non-Ballast folders.
// WHY: Ballast owns planning and review while Hevy owns live strength execution; HealthKit wakes trigger delta sync with zero server.

import Foundation
import CryptoKit

public enum HevyError: Error, Equatable, LocalizedError, Sendable {
    case emptyAPIKey
    case invalidEndpoint
    case unauthorized
    case rateLimited
    case httpError(Int, String)
    case decodingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .emptyAPIKey: "Paste your Hevy Pro API key to connect."
        case .invalidEndpoint: "Invalid Hevy API endpoint."
        case .unauthorized: "Hevy rejected this API key. Check your key in Hevy Developer Settings."
        case .rateLimited: "Hevy rate limit reached. Try again in a moment."
        case .httpError(let code, let detail): "Hevy API error (\(code)): \(detail)"
        case .decodingFailed(let detail): "Couldn’t read Hevy response: \(detail)"
        }
    }
}

public struct HevyRoutineSyncReport: Equatable, Sendable {
    public let folderID: HevyFolderID
    public let createdCount: Int
    public let updatedCount: Int
    public let unchangedCount: Int
    public let syncedRoutineIDBySlot: [UUID: String]

    public init(
        folderID: HevyFolderID,
        createdCount: Int,
        updatedCount: Int,
        unchangedCount: Int,
        syncedRoutineIDBySlot: [UUID: String]
    ) {
        self.folderID = folderID
        self.createdCount = createdCount
        self.updatedCount = updatedCount
        self.unchangedCount = unchangedCount
        self.syncedRoutineIDBySlot = syncedRoutineIDBySlot
    }
}

public struct HevyWorkoutSyncDelta: Equatable, Sendable {
    public let upserted: [HevyWorkoutRecord]
    public let deletedIDs: [String]
    public let nextCursor: String

    public init(upserted: [HevyWorkoutRecord], deletedIDs: [String], nextCursor: String) {
        self.upserted = upserted
        self.deletedIDs = deletedIDs
        self.nextCursor = nextCursor
    }
}

public typealias HevyHTTPTransport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

public struct HevyClient: Sendable {
    public static let baseHost = "api.hevyapp.com"
    public static let baseURLString = "https://api.hevyapp.com/v1"
    public static let developerSettingsURL = URL(string: "https://hevy.com/settings?developer")!
    public static let ballastFolderTitle = "Ballast"

    private let transport: HevyHTTPTransport

    public init(transport: @escaping HevyHTTPTransport = HevyClient.defaultTransport) {
        self.transport = transport
    }

    private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            // Never forward the Hevy `api-key` header across HTTP redirects.
            completionHandler(nil)
        }
    }

    public static let defaultTransport: HevyHTTPTransport = { request in
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 45
        let delegate = NoRedirectDelegate()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw HevyError.httpError(0, "Non-HTTP response")
        }
        return (data, http)
    }

    public static func routineWebURL(for routineID: String) -> URL? {
        let trimmed = routineID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(string: "https://hevy.com/routine/\(trimmed)")
    }

    public static func appFallbackURL() -> URL {
        URL(string: "https://hevy.com")!
    }

    // MARK: - Key Validation

    public func validateAPIKey(_ apiKey: String) async throws -> Int {
        struct CountResponse: Decodable { let workout_count: Int }
        let data = try await send(method: "GET", path: "/workouts/count", apiKey: apiKey)
        do {
            return try JSONDecoder().decode(CountResponse.self, from: data).workout_count
        } catch {
            throw HevyError.decodingFailed(Self.describeDecodingError(error, endpoint: "GET /v1/workouts/count"))
        }
    }

    // MARK: - Exercise Templates

    public func fetchExerciseTemplates(apiKey: String, maxPages: Int = 15) async throws -> [HevyExerciseTemplate] {
        struct PageResponse: Decodable {
            let page: Int?
            let page_count: Int?
            let exercise_templates: [HevyExerciseTemplate]
        }
        var collected: [HevyExerciseTemplate] = []
        var page = 1
        while page <= max(1, maxPages) {
            let data = try await send(
                method: "GET",
                path: "/exercise_templates",
                query: [URLQueryItem(name: "page", value: "\(page)"), URLQueryItem(name: "pageSize", value: "100")],
                apiKey: apiKey
            )
            let decoded: PageResponse
            do {
                decoded = try JSONDecoder().decode(PageResponse.self, from: data)
            } catch {
                throw HevyError.decodingFailed(Self.describeDecodingError(error, endpoint: "GET /v1/exercise_templates"))
            }
            collected.append(contentsOf: decoded.exercise_templates)
            let totalPages = decoded.page_count ?? page
            if page >= totalPages || decoded.exercise_templates.isEmpty { break }
            page += 1
        }
        return collected
    }

    public func createCustomExerciseTemplate(
        apiKey: String,
        title: String,
        exerciseType: String = "weight_reps",
        equipmentCategory: String = "none",
        muscleGroup: String = "other",
        otherMuscles: [String] = []
    ) async throws -> String {
        struct Body: Encodable {
            struct Exercise: Encodable {
                let title: String
                let exercise_type: String
                let equipment_category: String
                let muscle_group: String
                let other_muscles: [String]?
            }
            let exercise: Exercise
        }
        let payload = try JSONEncoder().encode(Body(exercise: .init(
            title: title,
            exercise_type: exerciseType,
            equipment_category: equipmentCategory,
            muscle_group: muscleGroup,
            other_muscles: otherMuscles.isEmpty ? nil : otherMuscles
        )))
        let data = try await send(method: "POST", path: "/exercise_templates", apiKey: apiKey, body: payload)
        if let id = Self.parseCreatedExerciseTemplateID(from: data) {
            return id
        }
        throw HevyError.decodingFailed("POST /v1/exercise_templates: missing id in response")
    }

    // MARK: - Routine Folders & Planned Routine Sync

    public func ensureBallastFolder(apiKey: String, existingID: HevyFolderID?) async throws -> HevyFolderID {
        struct FoldersPage: Decodable {
            let page: Int?
            let page_count: Int?
            let routine_folders: [HevyRoutineFolderRecord]
        }
        var page = 1
        var folders: [HevyRoutineFolderRecord] = []
        while page <= 5 {
            let data = try await send(
                method: "GET",
                path: "/routine_folders",
                query: [URLQueryItem(name: "page", value: "\(page)"), URLQueryItem(name: "pageSize", value: "10")],
                apiKey: apiKey
            )
            let decoded: FoldersPage
            do {
                decoded = try JSONDecoder().decode(FoldersPage.self, from: data)
            } catch {
                throw HevyError.decodingFailed(Self.describeDecodingError(error, endpoint: "GET /v1/routine_folders"))
            }
            folders.append(contentsOf: decoded.routine_folders)
            if page >= (decoded.page_count ?? page) || decoded.routine_folders.isEmpty { break }
            page += 1
        }

        if let existingID, folders.contains(where: { $0.id == existingID }) {
            return existingID
        }
        if let match = folders.first(where: { $0.title.caseInsensitiveCompare(Self.ballastFolderTitle) == .orderedSame }) {
            return match.id
        }

        struct CreateFolderBody: Encodable {
            struct Folder: Encodable { let title: String }
            let routine_folder: Folder
        }
        struct CreateFolderResponse: Decodable {
            let routine_folder: HevyRoutineFolderRecord?
            let id: HevyFolderID?
        }
        struct CreateFolderArrayResponse: Decodable {
            let routine_folder: [HevyRoutineFolderRecord]?
        }
        let body = try JSONEncoder().encode(CreateFolderBody(routine_folder: .init(title: Self.ballastFolderTitle)))
        let data = try await send(method: "POST", path: "/routine_folders", apiKey: apiKey, body: body)
        if let resp = try? JSONDecoder().decode(CreateFolderResponse.self, from: data) {
            if let folder = resp.routine_folder { return folder.id }
            if let id = resp.id { return id }
        }
        if let arr = try? JSONDecoder().decode(CreateFolderArrayResponse.self, from: data),
           let folder = arr.routine_folder?.first {
            return folder.id
        }
        throw HevyError.decodingFailed("POST /v1/routine_folders: missing routine_folder id")
    }

    /// Decodes integer or string Hevy resource IDs verbatim (preserving leading zeros on hex IDs).
    private struct FlexibleStringID: Decodable, Sendable {
        let value: String

        init(from decoder: Decoder) throws {
            let single = try decoder.singleValueContainer()
            if let s = try? single.decode(String.self) {
                value = s
            } else if let n = try? single.decode(Int.self) {
                value = String(n)
            } else if let d = try? single.decode(Double.self), d.isFinite, let exact = Int(exactly: d) {
                value = String(exact)
            } else {
                throw DecodingError.typeMismatch(
                    String.self,
                    .init(codingPath: decoder.codingPath, debugDescription: "Expected String or Int ID")
                )
            }
        }
    }

    private struct RoutineSummary: Decodable, Sendable {
        let id: FlexibleStringID
        let title: String?
        let folder_id: HevyFolderID?
    }

    private func fetchRoutines(apiKey: String, maxPages: Int = 25) async throws -> [RoutineSummary] {
        struct RoutinesPage: Decodable {
            let page: Int?
            let page_count: Int?
            let routines: [RoutineSummary]
        }
        var collected: [RoutineSummary] = []
        var page = 1
        while page <= max(1, maxPages) {
            let data = try await send(
                method: "GET",
                path: "/routines",
                query: [URLQueryItem(name: "page", value: "\(page)"), URLQueryItem(name: "pageSize", value: "10")],
                apiKey: apiKey
            )
            let decoded: RoutinesPage
            do {
                decoded = try JSONDecoder().decode(RoutinesPage.self, from: data)
            } catch {
                throw HevyError.decodingFailed(Self.describeDecodingError(error, endpoint: "GET /v1/routines"))
            }
            collected.append(contentsOf: decoded.routines)
            if page >= (decoded.page_count ?? page) || decoded.routines.isEmpty { break }
            page += 1
        }
        return collected
    }

    private func snapshotBallastRoutines(
        apiKey: String,
        folderID: HevyFolderID,
        claimedIDs: Set<String>
    ) async throws -> (preExistingIDs: Set<String>, byTitle: [String: [String]]) {
        var preExistingIDs = Set<String>()
        var byTitle: [String: [String]] = [:]
        do {
            let existingRoutines = try await fetchRoutines(apiKey: apiKey)
            for routine in existingRoutines where routine.folder_id == folderID {
                let rid = routine.id.value
                preExistingIDs.insert(rid)
                guard !claimedIDs.contains(rid) else { continue }
                let norm = MergedStrengthExercise.normalizeName(routine.title ?? "")
                byTitle[norm, default: []].append(rid)
            }
        } catch let err as HevyError {
            switch err {
            case .unauthorized, .rateLimited: throw err
            default: break
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Non-fatal pre-lookup failure; routine creation still proceeds cleanly.
        }
        return (preExistingIDs, byTitle)
    }

    public func syncPlannedRoutines(
        apiKey: String,
        entries: [TrainingEntry],
        library: StrengthLibrary,
        state: inout HevySyncState,
        now: Date = Date()
    ) async throws -> HevyRoutineSyncReport {
        // Refresh cached templates if missing or older than 7 days.
        let needsTemplates = state.cachedTemplates.isEmpty
            || state.templatesUpdatedAt.map({ now.timeIntervalSince($0) > 7 * 86_400 }) ?? true
        if needsTemplates {
            state.cachedTemplates = try await fetchExerciseTemplates(apiKey: apiKey)
            state.templatesUpdatedAt = now
        }

        let folderID = try await ensureBallastFolder(apiKey: apiKey, existingID: state.folderID)
        state.folderID = folderID

        let today = BulkheadHealthCodec.dayString(from: now)
        let horizonDate = Calendar.current.date(byAdding: .day, value: 7, to: now) ?? now
        let horizonDay = BulkheadHealthCodec.dayString(from: horizonDate)

        let upcomingSlots = entries
            .filter { $0.status == .planned && $0.slot.isStrength && !$0.slot.exercises.isEmpty && $0.slot.day >= today && $0.slot.day <= horizonDay }
            .sorted { ($0.slot.day, $0.slot.order, $0.slot.title) < ($1.slot.day, $1.slot.order, $1.slot.title) }
            .map(\.slot)

        // Prune completed/cancelled slots BEFORE reconciling so completed weeks release their Ballast routine IDs cleanly.
        let activePlannedKeys = Set(entries.filter { $0.status == .planned && $0.slot.isStrength }.map { $0.slot.id.uuidString })
        state.routineIDBySlot = state.routineIDBySlot.filter { activePlannedKeys.contains($0.key) }
        state.routineDigestBySlot = state.routineDigestBySlot.filter { activePlannedKeys.contains($0.key) }

        var created = 0
        var updated = 0
        var unchanged = 0
        var syncedIDs: [UUID: String] = [:]

        // Reconcile existing routines inside the Ballast folder only when needed (unmapped slots or before a recreate POST) so steady-state digest skips make zero extra GETs.
        var claimedIDs = Set(state.routineIDBySlot.values)
        var preExistingBallastIDs = Set<String>()
        var existingBallastByTitle: [String: [String]] = [:]
        var fetchedInitialRoutines = false

        if upcomingSlots.contains(where: { state.routineIDBySlot[$0.id.uuidString] == nil }) {
            let snap = try await snapshotBallastRoutines(apiKey: apiKey, folderID: folderID, claimedIDs: claimedIDs)
            preExistingBallastIDs = snap.preExistingIDs
            existingBallastByTitle = snap.byTitle
            fetchedInitialRoutines = true
        }

        for slot in upcomingSlots {
            let (payload, digest) = try await buildRoutinePayload(
                slot: slot,
                folderID: folderID,
                library: library,
                apiKey: apiKey,
                state: &state,
                now: now
            )
            let key = slot.id.uuidString
            let slotNormTitle = MergedStrengthExercise.normalizeName(slot.title)
            if state.routineIDBySlot[key] == nil, var queue = existingBallastByTitle[slotNormTitle] {
                while let candidate = queue.first {
                    queue.removeFirst()
                    if !claimedIDs.contains(candidate) {
                        state.routineIDBySlot[key] = candidate
                        claimedIDs.insert(candidate)
                        break
                    }
                }
                existingBallastByTitle[slotNormTitle] = queue
            }
            if let existingRoutineID = state.routineIDBySlot[key], state.routineDigestBySlot[key] == digest {
                unchanged += 1
                syncedIDs[slot.id] = existingRoutineID
                continue
            }

            if let existingRoutineID = state.routineIDBySlot[key],
               let encodedRoutineID = existingRoutineID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
               !encodedRoutineID.isEmpty, !encodedRoutineID.contains("/") {
                // PUT /v1/routines/{routineId} omits folder_id per Hevy API v1 spec.
                let putPayload = try buildPutRoutinePayload(from: payload)
                do {
                    _ = try await send(method: "PUT", path: "/routines/\(encodedRoutineID)", apiKey: apiKey, body: putPayload)
                    state.routineDigestBySlot[key] = digest
                    updated += 1
                    syncedIDs[slot.id] = existingRoutineID
                    continue
                } catch HevyError.httpError(404, _) {
                    // Routine was deleted in Hevy by user -> recreate cleanly below.
                    state.routineIDBySlot.removeValue(forKey: key)
                    state.routineDigestBySlot.removeValue(forKey: key)
                    claimedIDs.remove(existingRoutineID)
                }
            }

            if !fetchedInitialRoutines {
                let snap = try await snapshotBallastRoutines(apiKey: apiKey, folderID: folderID, claimedIDs: claimedIDs)
                preExistingBallastIDs = snap.preExistingIDs
                existingBallastByTitle = snap.byTitle
                fetchedInitialRoutines = true
            }
            let postData = try JSONEncoder().encode(payload)
            let responseData = try await send(method: "POST", path: "/routines", apiKey: apiKey, body: postData)
            let newID: String
            if let parsedID = Self.parseCreatedRoutineID(from: responseData) {
                newID = parsedID
            } else {
                let fetched = try await fetchRoutines(apiKey: apiKey)
                // Strictly require a newly-created Ballast routine not present before POST so we never misbind a stale routine.
                guard let matched = fetched.first(where: {
                    $0.folder_id == folderID
                        && !claimedIDs.contains($0.id.value)
                        && !preExistingBallastIDs.contains($0.id.value)
                        && MergedStrengthExercise.normalizeName($0.title ?? "") == slotNormTitle
                }) else {
                    throw HevyError.decodingFailed("POST /v1/routines: missing routine id")
                }
                newID = matched.id.value
            }
            claimedIDs.insert(newID)
            preExistingBallastIDs.insert(newID)
            state.routineIDBySlot[key] = newID
            state.routineDigestBySlot[key] = digest
            created += 1
            syncedIDs[slot.id] = newID
        }

        return HevyRoutineSyncReport(
            folderID: folderID,
            createdCount: created,
            updatedCount: updated,
            unchangedCount: unchanged,
            syncedRoutineIDBySlot: syncedIDs
        )
    }

    // MARK: - Workout Delta Sync (Solves the Hevy Webhook Problem via HealthKit Wake)

    public func syncWorkouts(
        apiKey: String,
        state: inout HevySyncState,
        maxPages: Int = 25,
        now: Date = Date()
    ) async throws -> HevyWorkoutSyncDelta {
        // 30s overlap cursor guarantees clock skew or eventual consistency never drops an event; upserts/deletes are idempotent.
        let nextCursor = BulkheadHealthCodec.iso8601String(from: now.addingTimeInterval(-30))
        if let since = state.lastEventCursor, !since.isEmpty {
            let (delta, reachedEnd) = try await fetchWorkoutEvents(apiKey: apiKey, since: since, maxPages: maxPages, nextCursor: nextCursor)
            // Only advance cursor if pagination reached the last page (never silently skip older pages).
            if reachedEnd {
                state.lastEventCursor = nextCursor
            }
            state.lastSyncedAt = now
            return delta
        } else {
            let initial = try await fetchRecentWorkouts(apiKey: apiKey, maxPages: maxPages)
            state.lastEventCursor = nextCursor
            state.lastSyncedAt = now
            return HevyWorkoutSyncDelta(upserted: initial, deletedIDs: [], nextCursor: nextCursor)
        }
    }

    private func fetchRecentWorkouts(apiKey: String, maxPages: Int) async throws -> [HevyWorkoutRecord] {
        struct WorkoutsPage: Decodable {
            let page: Int?
            let page_count: Int?
            let workouts: [HevyWorkoutRecord]
        }
        var collected: [HevyWorkoutRecord] = []
        var page = 1
        while page <= max(1, maxPages) {
            let data = try await send(
                method: "GET",
                path: "/workouts",
                query: [URLQueryItem(name: "page", value: "\(page)"), URLQueryItem(name: "pageSize", value: "10")],
                apiKey: apiKey
            )
            let decoded: WorkoutsPage
            do {
                decoded = try JSONDecoder().decode(WorkoutsPage.self, from: data)
            } catch {
                throw HevyError.decodingFailed(Self.describeDecodingError(error, endpoint: "GET /v1/workouts"))
            }
            collected.append(contentsOf: decoded.workouts)
            if page >= (decoded.page_count ?? page) || decoded.workouts.isEmpty { break }
            page += 1
        }
        return collected
    }

    private func fetchWorkoutEvents(
        apiKey: String,
        since: String,
        maxPages: Int,
        nextCursor: String
    ) async throws -> (delta: HevyWorkoutSyncDelta, reachedEnd: Bool) {
        struct RawEvent: Decodable {
            let type: String
            let id: String?
            let workout: HevyWorkoutRecord?
        }
        struct EventsPage: Decodable {
            let page: Int?
            let page_count: Int?
            let events: [RawEvent]
        }
        var upsertedByID: [String: HevyWorkoutRecord] = [:]
        var deletedSet = Set<String>()
        var page = 1
        var reachedEnd = true
        while page <= max(1, maxPages) {
            let data = try await send(
                method: "GET",
                path: "/workouts/events",
                query: [
                    URLQueryItem(name: "page", value: "\(page)"),
                    URLQueryItem(name: "pageSize", value: "10"),
                    URLQueryItem(name: "since", value: since)
                ],
                apiKey: apiKey
            )
            let decoded: EventsPage
            do {
                decoded = try JSONDecoder().decode(EventsPage.self, from: data)
            } catch {
                throw HevyError.decodingFailed(Self.describeDecodingError(error, endpoint: "GET /v1/workouts/events"))
            }
            // Events arrive newest-first: first seen event for an ID wins.
            for event in decoded.events {
                switch event.type.lowercased() {
                case "deleted":
                    if let id = event.id, upsertedByID[id] == nil {
                        deletedSet.insert(id)
                    }
                case "updated", "created":
                    if let w = event.workout, !deletedSet.contains(w.id), upsertedByID[w.id] == nil {
                        upsertedByID[w.id] = w
                    }
                default:
                    break
                }
            }
            let totalPages = decoded.page_count ?? page
            if page >= totalPages || decoded.events.isEmpty {
                reachedEnd = true
                break
            }
            if page == max(1, maxPages) {
                reachedEnd = false
                break
            }
            page += 1
        }
        let delta = HevyWorkoutSyncDelta(
            upserted: Array(upsertedByID.values).sorted { $0.startTime > $1.startTime },
            deletedIDs: Array(deletedSet),
            nextCursor: nextCursor
        )
        return (delta, reachedEnd)
    }

    // MARK: - 1:1 Apple Health Workout Matching

    /// Matches synced Hevy workouts to Apple Health strength workouts cleanly (1:1 closest timestamp within tolerance).
    public static func matchToHealthWorkouts(
        hevyWorkouts: [HevyWorkoutRecord],
        healthWorkouts: [WorkoutDeltaRecord]
    ) -> [UUID: HevyWorkoutRecord] {
        let strengthHealth = healthWorkouts.filter { WorkoutActivityCatalog.isStrength($0.activityType) }
        var pairs: [(healthID: UUID, hevy: HevyWorkoutRecord, delta: TimeInterval)] = []

        for hw in strengthHealth {
            let isHevySource = (hw.sourceName ?? "").lowercased().contains("hevy")
            let maxDelta: TimeInterval = isHevySource ? 600 : 180
            for hevy in hevyWorkouts {
                let delta = abs(hw.start.timeIntervalSince(hevy.startTime))
                if delta <= maxDelta {
                    pairs.append((hw.externalUUID, hevy, delta))
                }
            }
        }

        pairs.sort { $0.delta < $1.delta }
        var matchedHealth: [UUID: HevyWorkoutRecord] = [:]
        var usedHevy = Set<String>()
        for pair in pairs {
            if matchedHealth[pair.healthID] == nil && !usedHevy.contains(pair.hevy.id) {
                matchedHealth[pair.healthID] = pair.hevy
                usedHevy.insert(pair.hevy.id)
            }
        }
        return matchedHealth
    }

    // MARK: - Routine Payload Construction

    private struct RoutineSetPayload: Encodable {
        let type: String
        let weight_kg: Double?
        let reps: Int?
        let rep_range: RepRange?
        let duration_seconds: Int?

        struct RepRange: Encodable {
            let start: Int
            let end: Int
        }
    }

    private struct RoutineExercisePayload: Encodable {
        let exercise_template_id: String
        let superset_id: Int?
        let rest_seconds: Int?
        let notes: String?
        let sets: [RoutineSetPayload]
    }

    private struct PostRoutineBody: Encodable {
        struct Routine: Encodable {
            let title: String
            let folder_id: HevyFolderID?
            let notes: String?
            let exercises: [RoutineExercisePayload]
        }
        let routine: Routine
    }

    private struct PutRoutineBody: Encodable {
        struct Routine: Encodable {
            let title: String
            let notes: String?
            let exercises: [RoutineExercisePayload]
        }
        let routine: Routine
    }

    private func buildRoutinePayload(
        slot: TrainingSlot,
        folderID: HevyFolderID,
        library: StrengthLibrary,
        apiKey: String,
        state: inout HevySyncState,
        now: Date
    ) async throws -> (PostRoutineBody, String) {
        let merged = MergedStrengthExercise.group(slot.exercises)
        var groupIDMap: [String: Int] = [:]
        var nextSupersetID = 1
        var exercisePayloads: [RoutineExercisePayload] = []

        for group in merged {
            let ex = group.primary
            let templateID: String
            if let hit = HevyExerciseMatcher.match(exercise: ex, library: library, templates: state.cachedTemplates) {
                templateID = hit.id
            } else {
                let variant = library.variant(ex.variantID)
                let exType = ex.seconds != nil ? "duration" : (variant?.kind == .bodyweight ? "bodyweight_reps" : "weight_reps")
                let equip = HevyExerciseMatcher.hevyEquipmentSlug(for: variant?.kind)
                let primaryMuscle = HevyExerciseMatcher.hevyMuscleSlug(for: variant?.primaryMuscles.first)
                let otherMuscles = Array(Set((variant?.secondaryMuscles ?? []).map { HevyExerciseMatcher.hevyMuscleSlug(for: $0) }
                    .filter { $0 != primaryMuscle && $0 != "other" })).sorted()
                do {
                    let createdID = try await createCustomExerciseTemplate(
                        apiKey: apiKey,
                        title: ex.name,
                        exerciseType: exType,
                        equipmentCategory: equip,
                        muscleGroup: primaryMuscle,
                        otherMuscles: otherMuscles
                    )
                    state.cachedTemplates.append(HevyExerciseTemplate(
                        id: createdID,
                        title: ex.name,
                        type: exType,
                        primaryMuscleGroup: primaryMuscle,
                        secondaryMuscleGroups: otherMuscles,
                        equipment: equip,
                        isCustom: true
                    ))
                    templateID = createdID
                } catch let err as HevyError {
                    // Self-heal if Hevy created the custom exercise on an earlier run or returned an empty 200 body.
                    let canRefreshLookup: Bool = switch err {
                    case .decodingFailed, .httpError(400, _), .httpError(409, _): true
                    default: false
                    }
                    guard canRefreshLookup else { throw err }
                    let refreshed = try await fetchExerciseTemplates(apiKey: apiKey)
                    state.cachedTemplates = refreshed
                    state.templatesUpdatedAt = now
                    guard let hit = HevyExerciseMatcher.match(exercise: ex, library: library, templates: refreshed) else {
                        throw err
                    }
                    templateID = hit.id
                }
            }

            let supersetID: Int?
            if let g = ex.group?.trimmingCharacters(in: .whitespacesAndNewlines), !g.isEmpty {
                if let existing = groupIDMap[g] {
                    supersetID = existing
                } else {
                    groupIDMap[g] = nextSupersetID
                    supersetID = nextSupersetID
                    nextSupersetID += 1
                }
            } else {
                supersetID = nil
            }

            let toKg: (Double?) -> Double? = { load in
                guard let load, load.isFinite, load > 0 else { return nil }
                let kg = ex.unit.lowercased().hasPrefix("lb") ? load * 0.45359237 : load
                return (kg * 100).rounded() / 100
            }

            var sets: [RoutineSetPayload] = []
            for w in group.warmups {
                sets.append(RoutineSetPayload(
                    type: "warmup",
                    weight_kg: toKg(w.load),
                    reps: ex.seconds == nil ? w.count : nil,
                    rep_range: nil,
                    duration_seconds: ex.seconds != nil ? w.count : nil
                ))
            }
            for block in group.blocks {
                for _ in 0..<max(1, block.sets) {
                    let repRange: RoutineSetPayload.RepRange? =
                        (block.seconds == nil && block.maxReps > block.minReps)
                        ? .init(start: block.minReps, end: block.maxReps)
                        : nil
                    sets.append(RoutineSetPayload(
                        type: "normal",
                        weight_kg: toKg(block.load),
                        reps: (block.seconds == nil && repRange == nil) ? block.minReps : nil,
                        rep_range: repRange,
                        duration_seconds: block.seconds
                    ))
                }
            }

            let noteParts: [String] = [
                group.blocks.first?.rpe.map { "Target RPE \($0.formatted())" },
                group.blocks.first?.rir.map { "Target \($0.formatted()) RIR" }
            ].compactMap { $0 }

            exercisePayloads.append(RoutineExercisePayload(
                exercise_template_id: templateID,
                superset_id: supersetID,
                rest_seconds: ex.restSeconds,
                notes: noteParts.isEmpty ? nil : noteParts.joined(separator: " · "),
                sets: sets
            ))
        }

        let body = PostRoutineBody(routine: .init(
            title: slot.title,
            folder_id: folderID,
            notes: slot.notes,
            exercises: exercisePayloads
        ))
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let canonical = try encoder.encode(body)
        let digest = Data(SHA256.hash(data: canonical)).base64EncodedString()
        return (body, digest)
    }

    private func buildPutRoutinePayload(from post: PostRoutineBody) throws -> Data {
        let put = PutRoutineBody(routine: .init(
            title: post.routine.title,
            notes: post.routine.notes,
            exercises: post.routine.exercises
        ))
        return try JSONEncoder().encode(put)
    }

    private static func isValidHevyID(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed == raw, (1...128).contains(trimmed.count) else { return false }
        let lowered = trimmed.lowercased()
        guard lowered != "null", lowered != "true", lowered != "false" else { return false }
        return trimmed.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57)    // 0-9
                || (scalar.value >= 65 && scalar.value <= 90)  // A-Z
                || (scalar.value >= 97 && scalar.value <= 122) // a-z
                || scalar == "-" || scalar == "_"
        }
    }

    private static func parseCreatedExerciseTemplateID(from data: Data) -> String? {
        struct FlatID: Decodable {
            let id: FlexibleStringID?
            let exercise_template_id: FlexibleStringID?
        }
        struct Wrapped: Decodable {
            struct Item: Decodable { let id: FlexibleStringID }
            let exercise_template: Item?
            let exercise: Item?
        }
        struct WrappedArray: Decodable {
            struct Item: Decodable { let id: FlexibleStringID }
            let exercise_template: [Item]?
        }
        if let flat = try? JSONDecoder().decode(FlatID.self, from: data) {
            if let id = flat.id?.value, isValidHevyID(id) { return id }
            if let id = flat.exercise_template_id?.value, isValidHevyID(id) { return id }
        }
        if let wrapped = try? JSONDecoder().decode(Wrapped.self, from: data) {
            if let id = wrapped.exercise_template?.id.value, isValidHevyID(id) { return id }
            if let id = wrapped.exercise?.id.value, isValidHevyID(id) { return id }
        }
        if let arr = try? JSONDecoder().decode(WrappedArray.self, from: data),
           let id = arr.exercise_template?.first?.id.value, isValidHevyID(id) {
            return id
        }
        if let scalar = try? JSONDecoder().decode(FlexibleStringID.self, from: data) {
            return isValidHevyID(scalar.value) ? scalar.value : nil
        }
        // Only allow plain-text ID fallback when payload is NOT valid JSON (prevents accepting null/true/false/"").
        if (try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)) != nil {
            return nil
        }
        if let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           isValidHevyID(raw) {
            return raw
        }
        return nil
    }

    private static func parseCreatedRoutineID(from data: Data) -> String? {
        struct WrappedArray: Decodable {
            struct Item: Decodable { let id: FlexibleStringID }
            let routine: [Item]?
        }
        struct WrappedSingle: Decodable {
            struct Item: Decodable { let id: FlexibleStringID }
            let routine: Item?
        }
        struct Flat: Decodable { let id: FlexibleStringID? }

        if let arr = try? JSONDecoder().decode(WrappedArray.self, from: data),
           let id = arr.routine?.first?.id.value, isValidHevyID(id) {
            return id
        }
        if let single = try? JSONDecoder().decode(WrappedSingle.self, from: data),
           let id = single.routine?.id.value, isValidHevyID(id) {
            return id
        }
        if let flat = try? JSONDecoder().decode(Flat.self, from: data),
           let id = flat.id?.value, isValidHevyID(id) {
            return id
        }
        return nil
    }

    private static func describeDecodingError(_ error: Error, endpoint: String) -> String {
        guard let decodingError = error as? DecodingError else {
            return "\(endpoint): \(error.localizedDescription)"
        }
        func formatPath(_ path: [CodingKey]) -> String {
            let joined = path.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }.joined(separator: ".")
            return joined.isEmpty ? "<root>" : joined
        }
        switch decodingError {
        case .keyNotFound(let key, let ctx):
            return "\(endpoint): missing key '\(key.stringValue)' at \(formatPath(ctx.codingPath))"
        case .typeMismatch(let type, let ctx):
            return "\(endpoint): expected \(type) at \(formatPath(ctx.codingPath))"
        case .valueNotFound(let type, let ctx):
            return "\(endpoint): null \(type) at \(formatPath(ctx.codingPath))"
        case .dataCorrupted(let ctx):
            return "\(endpoint): invalid value at \(formatPath(ctx.codingPath))"
        @unknown default:
            return "\(endpoint): \(error.localizedDescription)"
        }
    }

    // MARK: - Strict HTTPS Transport

    private func send(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        apiKey: String,
        body: Data? = nil
    ) async throws -> Data {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { throw HevyError.emptyAPIKey }
        guard var components = URLComponents(string: Self.baseURLString + path) else {
            throw HevyError.invalidEndpoint
        }
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url,
              url.scheme == "https",
              url.host?.lowercased() == Self.baseHost else {
            throw HevyError.invalidEndpoint
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(cleanKey, forHTTPHeaderField: "api-key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let (data, response) = try await transport(request)
        switch response.statusCode {
        case 200...299:
            return data
        case 401, 403:
            throw HevyError.unauthorized
        case 429:
            throw HevyError.rateLimited
        default:
            let detail = String(data: data.prefix(240), encoding: .utf8) ?? ""
            throw HevyError.httpError(response.statusCode, detail)
        }
    }
}
