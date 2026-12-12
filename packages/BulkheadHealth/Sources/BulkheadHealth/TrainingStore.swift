// TrainingStore — iCloud mailbox for immutable requests and the iPhone-owned calendar.
// INVARIANT: Mac writers can enqueue a reviewed payload but never replace accepted intent.
// WHY: One calendar file includes the applied revision and receipt before Watch side effects.

import Foundation

extension BallastCommandRouter {
    var trainingFiles: CoordinatedContainerFileStore { CoordinatedContainerFileStore(rootURL: store.rootURL) }
    private var calendarURL: URL { store.rootURL.appendingPathComponent("training/calendar.json") }
    private var requestsURL: URL { store.rootURL.appendingPathComponent("training/requests", isDirectory: true) }
    private func requestURL(_ id: UUID) -> URL {
        requestsURL.appendingPathComponent(id.uuidString.lowercased() + ".json")
    }

    private func checkAccess(_ agentID: String, grantID: UUID? = nil) throws {
        let enabled = try store.loadConfig()?.scopes.telegraphMCP
        guard !agentID.isEmpty, agentID.count <= 80, agentID == agentID.trimmingCharacters(in: .whitespacesAndNewlines),
              !agentID.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              enabled ?? (grantID == nil) else {
            throw TrainingError(code: "disabled", field: "agentID", message: "Check the agent identity and Telegraph permission.")
        }
    }

    public func trainingCalendar() throws -> TrainingCalendar {
        guard let data = try trainingFiles.readData(from: calendarURL) else {
            let placeholder = calendarURL.deletingLastPathComponent().appendingPathComponent(".calendar.json.icloud")
            if FileManager.default.fileExists(atPath: placeholder.path) {
                try FileManager.default.startDownloadingUbiquitousItem(at: calendarURL)
                throw TrainingError.conflict("calendar", "Waiting for the calendar to download.")
            }
            return TrainingCalendar()
        }
        let calendar = try BulkheadHealthCodec.makeDecoder().decode(TrainingCalendar.self, from: data)
        guard Set(calendar.entries.map(\.id)).count == calendar.entries.count else {
            throw TrainingError.conflict("calendar", "Calendar contains conflicting session IDs.")
        }
        let logs = calendar.entries.compactMap(\.lift)
        guard Set(logs.map(\.id)).count == logs.count,
              logs.filter(\.active).count <= 1,
              calendar.entries.allSatisfy({ $0.lift?.matches($0) != false }) else {
            throw TrainingError.conflict("lift", "The saved set log conflicts with its plan. The file was left untouched.")
        }
        return calendar
    }

    func persist(_ calendar: TrainingCalendar) throws {
        try trainingFiles.writeJSON(calendar, to: calendarURL)
    }

    func removeRequest(_ id: UUID) throws {
        try trainingFiles.deleteFile(at: requestURL(id))
    }

    private func request(_ id: UUID) throws -> TrainingRequest? {
        guard let data = try trainingFiles.readData(from: requestURL(id)) else { return nil }
        let request = try BulkheadHealthCodec.makeDecoder().decode(TrainingRequest.self, from: data)
        guard request.id == id,
              try request.batch.digest(agentID: request.agentID, grantID: request.grantID) == request.digest else {
            throw TrainingError.conflict("digest", "Change content does not match its preview.")
        }
        return request
    }

    public func trainingRequests() throws -> [TrainingRequest] {
        try trainingMailbox().requests
    }

    public func trainingReviewMailbox() throws -> (requests: [TrainingRequest], unreadable: Int) {
        let mailbox = try trainingMailbox()
        return (mailbox.requests.filter { $0.batch.needsReview(grantID: $0.grantID) }, mailbox.unreadable)
    }

    public func trainingMailbox() throws -> (requests: [TrainingRequest], unreadable: Int) {
        let handled = Set(try trainingCalendar().receipts.map(\.id))
        let manager = FileManager.default
        guard manager.fileExists(atPath: requestsURL.path) else { return ([], 0) }
        var unreadable = 0
        var requests: [TrainingRequest] = []
        for url in try manager.contentsOfDirectory(at: requestsURL, includingPropertiesForKeys: nil) {
            if url.lastPathComponent.hasSuffix(".json.icloud") {
                let filename = String(url.deletingPathExtension().lastPathComponent.dropFirst())
                try? manager.startDownloadingUbiquitousItem(at: requestsURL.appendingPathComponent(filename))
            }
            guard url.pathExtension == "json", let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                  !handled.contains(id) else { continue }
            do {
                if let item = try request(id) { requests.append(item) }
            } catch {
                // Quarantine in place. One damaged request must not block manual work or cleanup.
                unreadable += 1
            }
        }
        return (requests.sorted { ($0.submittedAt, $0.id.uuidString) < ($1.submittedAt, $1.id.uuidString) }, unreadable)
    }

    public func pendingTraining(agentID: String) throws -> [TrainingBatch] {
        try checkAccess(agentID)
        return try trainingRequests().filter { $0.agentID == agentID }.map(\.batch)
    }

    /// Re-read both synced decisions for every HTTP lookup, including discovery.
    public func canReadChangeStatus(agentID: String, now: Date = Date()) -> Bool {
        guard TrainingCalendar.validAgentID(agentID),
              (try? store.loadConfig()?.scopes.telegraphMCP) == true,
              let calendar = try? trainingCalendar(), calendar.ownerID != nil else { return false }
        return calendar.statusExpirations(now: now)[agentID] != nil
    }

    /// Only explicit, readable, phone-owned grants can authorize a delegated client.
    public func telegraphGrant(agentID: String, now: Date = Date()) -> TelegraphGrant? {
        guard (try? store.loadConfig()?.scopes.telegraphMCP) == true,
              let calendar = try? trainingCalendar() else { return nil }
        return calendar.activeAgentGrant(agentID, now: now)
    }

    public func trainingReceipt(id: UUID, agentID: String) throws -> TrainingReceipt? {
        try checkAccess(agentID)
        if let receipt = try trainingCalendar().receipts.first(where: { $0.id == id }) {
            return receipt.agentID == agentID ? receipt : nil
        }
        guard let request = try request(id), request.agentID == agentID else { return nil }
        return request.queued
    }

    func checkStrengthAccess(_ batch: TrainingBatch, in calendar: TrainingCalendar, agentID: String,
                             grantID: UUID?, now: Date = Date()) throws {
        let grant = calendar.activeAgentGrant(agentID, now: now)
        if try getConfig().scopes.strength, grantID == nil || (grant?.id == grantID && grant?.allows(.strengthRead, now: now) == true) {
            return
        }
        guard batch.customExercises == nil else {
            throw TrainingError(code: "disabled", field: "strength_scope", message: "Strength sharing is off.")
        }
        for action in try batch.expanded() {
            let prior = calendar.entries.first { $0.id == (action.slot?.id ?? action.id) }
            let proposals = (action.slot?.exercises ?? []) + (prior?.slot.exercises ?? [])
            if (action.kind == .put || action.kind == .move) && proposals.contains(where: {
                $0.stationID != nil || $0.variantID.flatMap(UUID.init(uuidString:)) != nil
            }) {
                throw TrainingError(code: "disabled", field: "strength_scope", message: "Strength sharing is off.")
            }
        }
    }

    public func trainingPreview(_ batch: TrainingBatch, agentID: String, grantID: UUID? = nil) throws -> TrainingPreview {
        try checkAccess(agentID, grantID: grantID)
        let calendar = try trainingCalendar()
        try checkStrengthAccess(batch, in: calendar, agentID: agentID, grantID: grantID)
        return try calendar.applying(batch, agentID: agentID, now: Date(), grantID: grantID).preview
    }

    public func submitTraining(_ batch: TrainingBatch, digest: String, agentID: String,
                               grantID: UUID? = nil) async throws -> TrainingReceipt {
        try checkAccess(agentID, grantID: grantID)
        let mismatch = TrainingError.conflict("digest", "Preview this exact change before submitting it.")
        guard try batch.digest(agentID: agentID, grantID: grantID) == digest else { throw mismatch }
        let calendar = try trainingCalendar()
        // A replay may return an existing receipt without passing through applying(_:…).
        try calendar.validateTrainingGrant(grantID, agentID: agentID, now: Date())
        if let previous = calendar.receipts.first(where: { $0.id == batch.id }) {
            guard previous.agentID == agentID, previous.digest == digest else { throw mismatch }
            return previous
        }
        if let prior = try request(batch.id) {
            guard prior.digest == digest, prior.agentID == agentID else { throw mismatch }
            return prior.queued
        }
        try checkStrengthAccess(batch, in: calendar, agentID: agentID, grantID: grantID)
        _ = try calendar.applying(batch, agentID: agentID, now: Date(), grantID: grantID)
        let change = TrainingRequest(batch: batch, agentID: agentID, digest: digest, submittedAt: Date(), grantID: grantID)
        do {
            try trainingFiles.writeJSON(change, to: requestURL(batch.id), immutable: true)
        } catch {
            guard let prior = try trainingReceipt(id: batch.id, agentID: agentID), prior.digest == digest else { throw error }
            return prior
        }
        if let cloudKitNudge {
            try? await cloudKitNudge.publishPlanNudge(planID: batch.id, scheduledFor: change.submittedAt)
        }
        return change.queued
    }

    public func trainingContext(agentID: String) throws -> TrainingContext {
        try checkAccess(agentID)
        let calendar = try trainingCalendar()
        let sorted = calendar.entries.sorted { ($0.slot.day, $0.slot.time ?? "") < ($1.slot.day, $1.slot.time ?? "") }
        func outcome(_ item: TrainingEntry) -> TrainingOutcome {
            TrainingOutcome(id: item.id, title: item.slot.title, day: item.slot.day,
                            status: item.status.rawValue, workoutID: item.workoutID)
        }
        let today = BulkheadHealthCodec.dayString(from: Date())
        return TrainingContext(revision: calendar.revision, programs: calendar.programs,
            activities: ["running", "strength_training", "cycling", "walking", "swimming"],
            actions: TrainingCalendar.agentActions, windowDays: 7, capacity: calendar.capacity,
            lastReconciledAt: calendar.lastReconciledAt, authorization: calendar.authorization,
            recent: sorted.filter { $0.status != .cancelled && ($0.slot.day < today || $0.status == .completed) }.suffix(14).map(outcome),
            upcoming: sorted.filter { $0.status == .planned && $0.slot.day >= today }.prefix(14).map(outcome),
            grant: calendar.grant?.agentID == agentID ? calendar.grant : nil,
            lastHealthSync: try store.loadSyncStatus()?.lastSuccessAt)
    }
}

extension TrainingRequest {
    var queued: TrainingReceipt {
        TrainingReceipt(id: id, status: "queued", revision: batch.baseRevision, message: nil, digest: digest, agentID: agentID)
    }
}
