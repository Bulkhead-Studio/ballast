// LiftLink — Exchange reservations, bounded unacknowledged prefixes, and live phone-to-Watch lift packets.
// INVARIANT: WatchConnectivity delivery is never a commit. Only the persisted journal is.
// WHY: Context carries durable state across suspensions while live packets keep wrist controls responsive.

import Foundation
import WatchConnectivity
import BulkheadHealth

struct PhoneLiveLift: Codable, Equatable, Sendable {
    let execution: UUID
    let sessionID: UUID
    let title: String
    let startedAt: Date
    let recordsHealth: Bool
    let loggedSets: Int
    let totalSets: Int
    let exerciseName: String?
    let setLabel: String?
    let setDetail: String?
    let setKind: LiftSetKind?
    let targetID: LiftSetID?
    let restUntil: Date?
    let load: Double?
    let unit: String?
    let count: Int?
    let isTimed: Bool?
    let isLoaded: Bool?
    let isBarbell: Bool?
    let exerciseSetIndex: Int?
    let exerciseSetTotal: Int?
    let restDurationSeconds: Double?
    let nextSetPreview: String?

    init(
        execution: UUID,
        sessionID: UUID,
        title: String,
        startedAt: Date,
        recordsHealth: Bool,
        loggedSets: Int,
        totalSets: Int,
        exerciseName: String?,
        setLabel: String?,
        setDetail: String?,
        setKind: LiftSetKind?,
        targetID: LiftSetID?,
        restUntil: Date?,
        load: Double? = nil,
        unit: String? = nil,
        count: Int? = nil,
        isTimed: Bool? = nil,
        isLoaded: Bool? = nil,
        isBarbell: Bool? = nil,
        exerciseSetIndex: Int? = nil,
        exerciseSetTotal: Int? = nil,
        restDurationSeconds: Double? = nil,
        nextSetPreview: String? = nil
    ) {
        self.execution = execution
        self.sessionID = sessionID
        self.title = title
        self.startedAt = startedAt
        self.recordsHealth = recordsHealth
        self.loggedSets = loggedSets
        self.totalSets = totalSets
        self.exerciseName = exerciseName
        self.setLabel = setLabel
        self.setDetail = setDetail
        self.setKind = setKind
        self.targetID = targetID
        self.restUntil = restUntil
        self.load = load
        self.unit = unit
        self.count = count
        self.isTimed = isTimed
        self.isLoaded = isLoaded
        self.isBarbell = isBarbell
        self.exerciseSetIndex = exerciseSetIndex
        self.exerciseSetTotal = exerciseSetTotal
        self.restDurationSeconds = restDurationSeconds
        self.nextSetPreview = nextSetPreview
    }

    static func make(from entry: TrainingEntry, library: StrengthLibrary) -> PhoneLiveLift? {
        guard let log = entry.lift, log.active, log.owner == .phone else { return nil }
        let logged = log.rows.count { $0.performance != nil }
        let remaining = log.remaining
        let next = remaining.first
        let display = next.map { log.display(for: $0) }
        let variant = next.flatMap { library.variant($0.exercise.variantID) }
        let setDetail: String? = next.map { target in
            let e = target.exercise
            let basis = variant?.kind == .dumbbell ? (e.pairTotal == true ? " pair" : " each")
                : (variant?.kind == .assistance ? " assist" : "")
            let amount = e.load.map { "\($0.formatted()) \(e.unit)\(basis) × " } ?? ""
            let unit = e.seconds != nil ? "s" : (variant?.measure == .eachSide ? " / side" : " reps")
            return amount + "\(e.seconds ?? e.minReps)" + unit
        }
        let restDuration: Double? = {
            guard let deadline = log.restUntil,
                  let lastRow = log.rows.last(where: { $0.performance != nil }) else { return nil }
            let span = deadline.timeIntervalSince(lastRow.at)
            return span > 0 ? span : nil
        }()
        let nextPreview: String? = next.map { target in
            let e = target.exercise
            let compactAmount = e.load.map { "\(BarbellPlateLoad.formatWeight($0)) \(e.unit) × " } ?? ""
            let suffix = e.seconds != nil ? "s" : ""
            let setWord = display.map { $0.kind == .warmup ? "Warm-up \($0.warmupNumber)" : "Set \($0.workingNumber)" } ?? ""
            return setWord.isEmpty
                ? "\(compactAmount)\(e.seconds ?? e.minReps)\(suffix)"
                : "\(setWord) · \(compactAmount)\(e.seconds ?? e.minReps)\(suffix)"
        }
        return PhoneLiveLift(
            execution: log.id,
            sessionID: entry.id,
            title: entry.slot.title,
            startedAt: log.startedAt,
            recordsHealth: log.recordsHealth == true,
            loggedSets: logged,
            totalSets: logged + remaining.count,
            exerciseName: next?.exercise.name,
            setLabel: display?.label,
            setDetail: setDetail,
            setKind: display?.kind,
            targetID: next?.id,
            restUntil: log.restUntil,
            load: next?.exercise.load,
            unit: next?.exercise.unit,
            count: next.map { $0.exercise.seconds ?? $0.exercise.minReps },
            isTimed: next.map { $0.exercise.seconds != nil },
            isLoaded: variant.map { $0.kind != .bodyweight } ?? true,
            isBarbell: variant?.kind == .barbell,
            exerciseSetIndex: display.map { $0.kind == .warmup ? $0.warmupNumber : $0.workingNumber },
            exerciseSetTotal: display.map { $0.kind == .warmup ? $0.warmupTotal : $0.workingTotal },
            restDurationSeconds: restDuration,
            nextSetPreview: nextPreview
        )
    }
}

struct CompanionOutcome: Codable, Equatable, Sendable {
    let execution: UUID
    let finishedAt: Date?
    let endedAt: Date
    let discarded: Bool

    init(execution: UUID, finishedAt: Date?, endedAt: Date = Date(), discarded: Bool) {
        self.execution = execution
        self.finishedAt = finishedAt
        self.endedAt = endedAt
        self.discarded = discarded
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        execution = try c.decode(UUID.self, forKey: .execution)
        finishedAt = try c.decodeIfPresent(Date.self, forKey: .finishedAt)
        endedAt = try c.decodeIfPresent(Date.self, forKey: .endedAt) ?? finishedAt ?? .distantPast
        discarded = try c.decode(Bool.self, forKey: .discarded)
    }
}

struct WatchCardioLaunch: Codable, Equatable, Sendable {
    let id: UUID
    let plannedSlotID: UUID?
    let activity: String
    let title: String
    let indoor: Bool
    let plan: WatchRunPlan?
    let createdAt: Date

    init(
        id: UUID = UUID(),
        plannedSlotID: UUID?,
        activity: String,
        title: String,
        indoor: Bool,
        plan: WatchRunPlan?,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.plannedSlotID = plannedSlotID
        self.activity = activity
        self.title = title
        self.indoor = indoor
        self.plan = plan
        self.createdAt = createdAt
    }
}

enum LiftMirrorPacket: Codable, Equatable, Sendable {
    // Watch -> iPhone
    case metrics(execution: UUID?, bpm: Double?, activeKcal: Double?, state: String)
    case logCurrentSet(execution: UUID, targetID: LiftSetID, commandID: UUID)
    case logEditedSet(execution: UUID, targetID: LiftSetID, load: Double?, count: Int, commandID: UUID)
    case skipCurrentSet(execution: UUID, targetID: LiftSetID, commandID: UUID)
    case endRest(execution: UUID, commandID: UUID, restUntil: Date?)
    case skipRest(execution: UUID, targetID: LiftSetID?, commandID: UUID)
    case adjustRest(execution: UUID, targetID: LiftSetID?, deltaSeconds: Int, commandID: UUID)
    case healthUnavailable(execution: UUID?)
    case watchEndedLocally(execution: UUID?)
    // iPhone -> Watch
    case snapshot(PhoneLiveLift)
    case finish(execution: UUID?, at: Date)
    case discard(execution: UUID?)
    case cardioLaunch(WatchCardioLaunch)
}

struct WatchReport: Codable, Sendable {
    let device: UUID
    let active: UUID?
    let batch: WatchBatch?
    let companionUnavailable: UUID?
    let watchEndedLocally: UUID?

    init(
        device: UUID,
        active: UUID?,
        batch: WatchBatch?,
        companionUnavailable: UUID? = nil,
        watchEndedLocally: UUID? = nil
    ) {
        self.device = device
        self.active = active
        self.batch = batch
        self.companionUnavailable = companionUnavailable
        self.watchEndedLocally = watchEndedLocally
    }
}

struct PhoneReport: Codable, Sendable {
    let offer: WatchOffer?
    let released: UUID?
    let running: Bool?
    let strength: Bool?
    let runs: [WatchRunPlan]?
    let liveLift: PhoneLiveLift?
    let endedCompanions: [CompanionOutcome]?
    let cardioLaunch: WatchCardioLaunch?
    let maxHeartRateBPM: Double?
    let restingHeartRateBPM: Double?

    init(
        offer: WatchOffer?,
        released: UUID?,
        features: BallastFeatures = .init(running: false),
        training: TrainingCalendar = .init(),
        liveLift: PhoneLiveLift? = nil,
        endedCompanions: [CompanionOutcome]? = nil,
        cardioLaunch: WatchCardioLaunch? = nil,
        maxHeartRateBPM: Double? = nil,
        restingHeartRateBPM: Double? = nil
    ) {
        self.offer = offer
        self.released = released
        running = features.running
        strength = features.strength
        runs = features.running ? WatchRunPlan.upcoming(in: training) : []
        self.liveLift = liveLift
        self.endedCompanions = (endedCompanions?.isEmpty == false) ? Array(endedCompanions!.suffix(8)) : nil
        self.cardioLaunch = cardioLaunch
        self.maxHeartRateBPM = maxHeartRateBPM
        self.restingHeartRateBPM = restingHeartRateBPM
    }
}

@MainActor
final class LiftLink: NSObject, WCSessionDelegate {
    private var received: ((Data?) -> Void)?
    private var onLivePacket: ((LiftMirrorPacket) -> Void)?
    private var onWatchStateChange: (() -> Void)?
    private var onReachable: (() -> Void)?
    private var activationWaiters: [(id: UUID, continuation: CheckedContinuation<Void, Never>)] = []
    private var activationTimeoutTasks: [UUID: Task<Void, Never>] = [:]
    private let key = "ballast.lift.v1"

    #if os(iOS)
    var isWatchPaired: Bool {
        WCSession.isSupported() && WCSession.default.activationState == .activated && WCSession.default.isPaired
    }

    var isWatchAppAvailable: Bool {
        isWatchPaired && WCSession.default.isWatchAppInstalled
    }
    #endif

    func activate(
        _ handler: @escaping (Data?) -> Void,
        livePacket: ((LiftMirrorPacket) -> Void)? = nil,
        watchStateChange: (() -> Void)? = nil,
        reachable: (() -> Void)? = nil
    ) {
        guard WCSession.isSupported() else { return }
        received = handler
        onLivePacket = livePacket
        onWatchStateChange = watchStateChange
        onReachable = reachable
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func awaitActivation(timeoutSeconds: Double = 1.0) async {
        guard WCSession.isSupported() else { return }
        if WCSession.default.activationState == .activated { return }
        if WCSession.default.delegate == nil {
            WCSession.default.delegate = self
        }
        WCSession.default.activate()
        let token = UUID()
        await withCheckedContinuation { continuation in
            activationWaiters.append((token, continuation))
            activationTimeoutTasks[token] = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                guard !Task.isCancelled else { return }
                self?.resumeActivationWaiter(id: token)
            }
        }
    }

    private func resumeActivationWaiter(id: UUID) {
        activationTimeoutTasks.removeValue(forKey: id)?.cancel()
        if let idx = activationWaiters.firstIndex(where: { $0.id == id }) {
            let waiter = activationWaiters.remove(at: idx)
            waiter.continuation.resume()
        }
    }

    private func resumeActivationWaiters() {
        for task in activationTimeoutTasks.values { task.cancel() }
        activationTimeoutTasks.removeAll()
        let waiters = activationWaiters
        activationWaiters.removeAll()
        for waiter in waiters { waiter.continuation.resume() }
    }

    func refresh() {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        let session = WCSession.default
        #if os(iOS)
        guard session.isPaired && session.isWatchAppInstalled else { received?(nil); return }
        #endif
        received?(session.receivedApplicationContext[key] as? Data)
    }

    func publish<T: Encodable>(_ report: T) throws {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        let session = WCSession.default
        #if os(iOS)
        guard session.isPaired && session.isWatchAppInstalled else { return }
        #endif
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(report)
        guard session.applicationContext[key] as? Data != data else { return }
        try session.updateApplicationContext([key: data])
    }

    func sendPacket(_ packet: LiftMirrorPacket) {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        let session = WCSession.default
        #if os(iOS)
        guard session.isPaired && session.isWatchAppInstalled else { return }
        #endif
        guard session.isReachable, let data = try? JSONEncoder().encode(packet), data.count < 16_384 else { return }
        session.sendMessageData(data, replyHandler: nil, errorHandler: nil)
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState,
                             error: (any Error)?) {
        let reachable = session.isReachable
        Task { @MainActor in
            self.resumeActivationWaiters()
            self.onWatchStateChange?()
            if reachable { self.onReachable?() }
            self.refresh()
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        Task { @MainActor in self.refresh() }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessageData messageData: Data) {
        guard messageData.count < 16_384,
              let packet = try? JSONDecoder().decode(LiftMirrorPacket.self, from: messageData) else { return }
        Task { @MainActor in self.onLivePacket?(packet) }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in
            if reachable { self.onReachable?() }
            self.refresh()
        }
    }

    #if os(iOS)
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in
            self.onWatchStateChange?()
            self.refresh()
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {
        Task { @MainActor in
            self.onWatchStateChange?()
            self.received?(nil)
        }
    }

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        Task { @MainActor in
            self.onWatchStateChange?()
            self.received?(nil)
            WCSession.default.activate()
        }
    }
    #endif
}
