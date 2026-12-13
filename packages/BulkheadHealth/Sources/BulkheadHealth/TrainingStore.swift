// TrainingStore — iCloud mailbox for immutable requests and the iPhone-owned calendar.
// INVARIANT: Mac writers can enqueue a reviewed payload but never replace accepted intent.
// WHY: One calendar file includes the applied revision and receipt before Watch side effects.

import Foundation

// Retain byte ranges only in the last committed file. No separate index or second source of truth.
struct LiftCommit {
    let calendar: TrainingCalendar
    let data: Data
    private let ranges: [Range<Int>]

    init(_ calendar: TrainingCalendar, reusing previous: LiftCommit?) throws {
        self.calendar = calendar
        let encoder = BulkheadHealthCodec.makeEncoder()
        encoder.outputFormatting = []
        var metadata = calendar
        metadata.entries = []
        let object = try encoder.encode(metadata)
        // Work only with a fresh encoder-produced empty array. If the format changes, encode normally.
        let marker = Data(#""entries":[]"#.utf8)
        guard let array = object.range(of: marker), array == object.range(of: marker, options: .backwards) else {
            data = try encoder.encode(calendar)
            ranges = []
            return
        }
        let close = array.upperBound - 1
        var output = Data()
        output.reserveCapacity(previous?.data.count ?? object.count)
        output.append(object[..<close])
        var offsets: [Range<Int>] = []
        for (index, entry) in calendar.entries.enumerated() {
            if index != 0 { output.append(UInt8(ascii: ",")) }
            let start = output.count
            if let previous, previous.ranges.indices.contains(index), previous.calendar.entries[index] == entry {
                output.append(previous.data[previous.ranges[index]])
            } else {
                output.append(try encoder.encode(entry))
            }
            offsets.append(start..<output.count)
        }
        output.append(object[close...])
        data = output
        ranges = offsets
    }
}

extension BallastCommandRouter {
    var trainingFiles: CoordinatedContainerFileStore { CoordinatedContainerFileStore(rootURL: store.rootURL) }
    private var calendarURL: URL { store.rootURL.appendingPathComponent("training/calendar.json") }
    private var requestsURL: URL { store.rootURL.appendingPathComponent("training/requests", isDirectory: true) }
    private func requestURL(_ id: UUID) -> URL {
        requestsURL.appendingPathComponent(id.uuidString.lowercased() + ".json")
    }

    private func checkedConfig(_ agentID: String, grantID: UUID? = nil) throws -> BallastConfig {
        let config = try store.loadConfig()
        guard !agentID.isEmpty, agentID.count <= 80, agentID == agentID.trimmingCharacters(in: .whitespacesAndNewlines),
              !agentID.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              config?.permitsAgent(agentID) ?? (grantID == nil), config?.features?.training != false else {
            throw TrainingError(code: "disabled", field: "agentID", message: "Check the agent identity and Ballast MCP permission.")
        }
        return config ?? BallastConfig()
    }

    public func trainingCalendar() throws -> TrainingCalendar {
        try decodeCalendar(calendarData())
    }

    private var calendarPlaceholder: URL {
        calendarURL.deletingLastPathComponent().appendingPathComponent(".calendar.json.icloud")
    }

    func calendarData() throws -> Data? {
        let data = try trainingFiles.readData(from: calendarURL)
        if data == nil, FileManager.default.fileExists(atPath: calendarPlaceholder.path) {
            try? FileManager.default.startDownloadingUbiquitousItem(at: calendarURL)
            throw TrainingError.conflict("calendar", "Waiting for the calendar to download.")
        }
        return data
    }

    func decodeCalendar(_ data: Data?) throws -> TrainingCalendar {
        guard let data else { return TrainingCalendar() }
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
        let encoder = BulkheadHealthCodec.makeEncoder()
        // Only the private calendar is compact. Request digests keep canonical key ordering.
        encoder.outputFormatting = []
        try trainingFiles.writeData(encoder.encode(calendar), to: calendarURL)
    }

    func persistLift(_ commit: LiftCommit, replacing previous: Data?) throws {
        try trainingFiles.writeData(commit.data, to: calendarURL) { url in
            try Task.checkCancellation()
            // A grant or device change can arrive during encoding without a new revision.
            let current: Data?
            do { current = try Data(contentsOf: url) }
            catch CocoaError.fileReadNoSuchFile { current = nil }
            guard current == previous, current != nil || !FileManager.default.fileExists(atPath: calendarPlaceholder.path) else {
                throw TrainingError.conflict("calendar", "The calendar changed. Refresh the lift before continuing.")
            }
        }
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
        try trainingReviewSnapshot().1
    }

    public func trainingReviewSnapshot() throws -> (TrainingCalendar, (requests: [TrainingRequest], unreadable: Int)) {
        let calendar = try trainingCalendar()
        let config = try getConfig()
        let mailbox = try visibleMailbox(in: calendar)
        let requireApproval = config.scopes.requireAgentApproval
        return (calendar, (mailbox.requests.filter { $0.batch.needsReview(grantID: $0.grantID, requireApproval: requireApproval) }, mailbox.unreadable))
    }

    public func trainingMailbox() throws -> (requests: [TrainingRequest], unreadable: Int) {
        try visibleMailbox(in: trainingCalendar())
    }

    private func visibleMailbox(in calendar: TrainingCalendar) throws -> (requests: [TrainingRequest], unreadable: Int) {
        let mailbox = try trainingMailbox(in: calendar)
        let features = try getConfig().features ?? BallastFeatures()
        return (mailbox.requests.filter { (try? calendar.checkSports($0.batch, for: features)) != nil }, mailbox.unreadable)
    }

    // Only the phone writer must see disabled requests so it can durably reject them.
    func trainingMailbox(in calendar: TrainingCalendar) throws -> (requests: [TrainingRequest], unreadable: Int) {
        let handled = Set(calendar.receipts.map(\.id))
        let manager = FileManager.default
        guard manager.fileExists(atPath: requestsURL.path) else { return ([], 0) }
        var unreadable = 0
        var requests: [TrainingRequest] = []
        var seenIDs = Set<UUID>()
        for url in try manager.contentsOfDirectory(at: requestsURL, includingPropertiesForKeys: nil) {
            let name = url.lastPathComponent
            let candidateID: UUID?
            if name.hasPrefix(".") && name.hasSuffix(".json.icloud") {
                let filename = String(name.dropFirst().dropLast(".icloud".count))
                let stem = String(filename.dropLast(".json".count))
                try? manager.startDownloadingUbiquitousItem(at: requestsURL.appendingPathComponent(filename))
                candidateID = UUID(uuidString: stem)
            } else if url.pathExtension == "json" {
                candidateID = UUID(uuidString: url.deletingPathExtension().lastPathComponent)
            } else {
                candidateID = nil
            }
            guard let id = candidateID, !handled.contains(id), seenIDs.insert(id).inserted else { continue }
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
        let config = try checkedConfig(agentID)
        let calendar = try trainingCalendar()
        return try trainingMailbox(in: calendar).requests.filter {
            $0.agentID == agentID && (try? calendar.checkTrainingAccess($0.batch, config: config,
                                                                        agentID: agentID, grantID: $0.grantID)) != nil
        }.map(\.batch)
    }

    /// Re-read both synced decisions for every HTTP lookup, including discovery.
    public func canReadChangeStatus(agentID: String, now: Date = Date()) -> Bool {
        guard TrainingCalendar.validAgentID(agentID),
              let config = try? store.loadConfig(), config.scopes.ballastMCP, config.features?.training != false,
              let calendar = try? trainingCalendar(), calendar.ownerID != nil else { return false }
        return calendar.statusExpirations(now: now)[agentID] != nil
    }

    /// Only explicit, readable, phone-owned grants (or single-switch open MCP mode) can authorize a delegated client.
    public func agentGrant(agentID: String, now: Date = Date()) -> AgentGrant? {
        guard let config = try? store.loadConfig(), config.permitsAgent(agentID),
              let calendar = try? trainingCalendar() else { return nil }
        return calendar.effectiveAgentGrant(agentID, config: config, now: now)
    }

    public func trainingReceipt(id: UUID, agentID: String) throws -> TrainingReceipt? {
        let config = try checkedConfig(agentID)
        if let receipt = try trainingCalendar().receipts.first(where: { $0.id == id }) {
            return receipt.agentID == agentID ? receipt.visible(in: config) : nil
        }
        guard let request = try request(id), request.agentID == agentID else { return nil }
        return request.queued
    }

    public func trainingPreview(_ batch: TrainingBatch, agentID: String, grantID: UUID? = nil) throws -> TrainingPreview {
        let config = try checkedConfig(agentID, grantID: grantID)
        let calendar = try trainingCalendar()
        try calendar.checkTrainingAccess(batch, config: config, agentID: agentID, grantID: grantID)
        return try calendar.applying(batch, agentID: agentID, now: Date(), grantID: grantID, config: config).preview
    }

    public func submitTraining(_ batch: TrainingBatch, digest: String, agentID: String,
                               grantID: UUID? = nil) async throws -> TrainingReceipt {
        let config = try checkedConfig(agentID, grantID: grantID)
        let mismatch = TrainingError.conflict("digest", "Preview this exact change before submitting it.")
        guard try batch.digest(agentID: agentID, grantID: grantID) == digest else { throw mismatch }
        let calendar = try trainingCalendar()
        // A replay may return an existing receipt without passing through applying(_:…).
        try calendar.validateTrainingGrant(grantID, agentID: agentID, now: Date(), config: config)
        try calendar.checkTrainingAccess(batch, config: config, agentID: agentID, grantID: grantID)
        if let previous = calendar.receipts.first(where: { $0.id == batch.id }) {
            guard previous.agentID == agentID, previous.digest == digest else { throw mismatch }
            return previous.visible(in: config)
        }
        if let prior = try request(batch.id) {
            guard prior.digest == digest, prior.agentID == agentID else { throw mismatch }
            return prior.queued
        }
        _ = try calendar.applying(batch, agentID: agentID, now: Date(), grantID: grantID, config: config)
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
        let features = try checkedConfig(agentID).features ?? BallastFeatures()
        let calendar = try trainingCalendar()
        let programs = calendar.visiblePrograms(for: features)
        let sorted = calendar.entries.filter { features.allows($0.slot) }
            .sorted { ($0.slot.day, $0.slot.time ?? "") < ($1.slot.day, $1.slot.time ?? "") }
        let activities = ["running", "strength_training", "cycling", "walking", "swimming"]
            .filter { $0 == "strength_training" ? features.strength : features.running }
        func outcome(_ item: TrainingEntry) -> TrainingOutcome {
            TrainingOutcome(id: item.id, title: item.slot.title, day: item.slot.day,
                            status: item.status.rawValue, workoutID: item.workoutID)
        }
        let today = BulkheadHealthCodec.dayString(from: Date())
        return TrainingContext(revision: calendar.revision, programs: programs, activities: activities,
            actions: TrainingCalendar.agentActions, windowDays: 7, capacity: features.running ? calendar.capacity : nil,
            lastReconciledAt: features.running ? calendar.lastReconciledAt : nil,
            authorization: features.running ? calendar.authorization : nil,
            recent: sorted.filter { $0.status != .cancelled && ($0.slot.day < today || $0.status == .completed) }.suffix(14).map(outcome),
            upcoming: sorted.filter { $0.status == .planned && $0.slot.day >= today }.prefix(14).map(outcome),
            grant: calendar.grant.flatMap { grant in
                grant.agentID == agentID && programs.contains { $0.id == grant.programID } ? grant : nil
            },
            lastHealthSync: try store.loadSyncStatus()?.lastSuccessAt)
    }
}

private extension TrainingReceipt {
    // Historical validation messages can include the title of a now-hidden occurrence.
    func visible(in config: BallastConfig) -> Self {
        guard let features = config.features, !features.strength || !features.running else { return self }
        return Self(id: id, status: status, revision: revision, message: nil, digest: digest,
                    agentID: agentID, appliedDigest: appliedDigest)
    }
}

extension TrainingRequest {
    var queued: TrainingReceipt {
        TrainingReceipt(id: id, status: "queued", revision: batch.baseRevision, message: nil, digest: digest, agentID: agentID)
    }
}
