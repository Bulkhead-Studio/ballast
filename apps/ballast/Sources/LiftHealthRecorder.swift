// LiftHealthRecorder — Single-writer HealthKit recording for phone lifts, preferring auto-launched Apple Watch mirroring.
// INVARIANT: Exactly one device (Watch or iPhone, never both) owns the HKWorkoutBuilder for a lift execution UUID.
// WHY: Launches BallastWatch automatically on workout start for wrist HR/calories and falls back cleanly without duplicates.

import BulkheadHealth
import HealthKit
import Observation
import WatchConnectivity

@MainActor @Observable
final class LiftHealthRecorder: NSObject, HKWorkoutSessionDelegate {
    enum RecordingSource: Equatable {
        case none
        case phone
        case watchConnecting
        case watch
        case watchEndedLocally
    }

    enum CompanionEndAction: Equatable {
        case finish
        case discard
        case none
    }

    static let shared = LiftHealthRecorder()
    private let store = HKHealthStore()
    private let key = "ballast.phone.activeLiftRecording"
    private let watchCompanionKey = "ballast.phone.watchCompanionExecution"
    private let outcomesKey = "ballast.phone.recentCompanionOutcomes.v1"

    private var session: HKWorkoutSession?
    private var mirroredSession: HKWorkoutSession?
    private var pendingMirroredSession: HKWorkoutSession?
    private var transientMirroredSessions: [HKWorkoutSession] = []
    private var restored = false
    private var stopping: AsyncStream<Date>.Continuation?
    private var restoring = false
    private var watchLaunchTask: Task<Void, Never>?
    private var watchTimeoutTask: Task<Void, Never>?
    private var fallbackLog: LiftRecord?
    private var pendingSnapshotData: Data?
    private var phoneClaimedExecutions: Set<UUID> = []
    private var recentOutcomes: [UUID: CompanionOutcome] = {
        guard let data = UserDefaults.standard.data(forKey: "ballast.phone.recentCompanionOutcomes.v1"),
              let list = try? JSONDecoder().decode([CompanionOutcome].self, from: data) else {
            return [:]
        }
        return Dictionary(list.map { ($0.execution, $0) }, uniquingKeysWith: { _, newer in newer })
    }()

    var hasPendingRecoveryMarker: Bool {
        UserDefaults.standard.string(forKey: watchCompanionKey) != nil ||
            UserDefaults.standard.string(forKey: key) != nil
    }

    func markRestoredWithoutActiveLift() {
        restored = true
        drainPendingMirroredSession()
    }

    private(set) var execution: UUID?
    private(set) var starting = false
    private(set) var source: RecordingSource = .none
    private(set) var liveHeartRateBPM: Double?
    private(set) var liveActiveKcal: Double?

    var onWatchCommand: ((LiftMirrorPacket) -> Void)?
    var onNeedCompanionEnd: ((UUID, Date?, Bool) -> Void)?

    func isWatchConnected(execution id: UUID) -> Bool {
        execution == id && source == .watch
    }

    func isWatchConnecting(execution id: UUID) -> Bool {
        execution == id && source == .watchConnecting
    }

    func isWatchEndedLocally(execution id: UUID) -> Bool {
        execution == id && source == .watchEndedLocally
    }

    static func supportedCardioActivity(from activity: String) -> HKWorkoutActivityType? {
        switch activity.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "running", "trail_running", "track_running": .running
        case "cycling", "indoor_cycling": .cycling
        case "walking": .walking
        case "swimming", "pool_swimming", "open_water_swimming": .swimming
        default: nil
        }
    }

    func startCardioOnWatch(activity: String, indoor: Bool) async throws {
        guard HKHealthStore.isHealthDataAvailable(),
              let hkType = Self.supportedCardioActivity(from: activity) else {
            throw CocoaError(.featureUnsupported)
        }
        let config = HKWorkoutConfiguration()
        config.activityType = hkType
        config.locationType = indoor ? .indoor : .outdoor
        try await store.startWatchApp(toHandle: config)
    }

    func start(state: BallastAppState, plannedID: UUID?, revision: Int, health: Bool) async throws -> UUID {
        guard !starting, !restoring, session == nil, stopping == nil else { throw CocoaError(.featureUnsupported) }
        starting = true
        defer { starting = false }
        if health {
            guard HKHealthStore.isHealthDataAvailable() else { throw CocoaError(.featureUnsupported) }
            let type = HKObjectType.workoutType()
            try await store.requestAuthorization(toShare: [type], read: [type])
            guard store.authorizationStatus(for: type) == .sharingAuthorized else {
                throw TrainingError(code: "authorization", field: "health", message: "Allow workouts in Apple Health or choose Sets Only.")
            }
        }
        let sessionID = plannedID ?? UUID()
        let action: LiftAction = plannedID == nil
            ? .startEmpty(timeZone: TimeZone.current.identifier, health: health)
            : (health ? .startWithHealth : .start)
        let op = LiftOperation(sessionID: sessionID, revision: revision, action: action)
        try await state.performLift(op)
        if health, let entry = state.training.entries.first(where: { $0.id == sessionID }),
           let log = entry.lift, log.id == op.id {
            let liveSnapshot = PhoneLiveLift.make(from: entry, library: state.training.strengthLibrary)
            if let liveSnapshot, let data = try? JSONEncoder().encode(LiftMirrorPacket.snapshot(liveSnapshot)) {
                pendingSnapshotData = data
            }
            await state.awaitWatchActivation()
            if state.isWatchAppAvailable {
                launchWatchCompanion(for: log)
            } else {
                do { try await beginPhoneSession(log) }
                catch { discard(log.id) }
            }
        }
        return sessionID
    }

    private func launchWatchCompanion(for log: LiftRecord) {
        watchLaunchTask?.cancel()
        watchTimeoutTask?.cancel()
        execution = log.id
        source = .watchConnecting
        fallbackLog = log
        liveHeartRateBPM = nil
        liveActiveKcal = nil
        UserDefaults.standard.set(log.id.uuidString, forKey: watchCompanionKey)
        UserDefaults.standard.removeObject(forKey: key)

        let config = HKWorkoutConfiguration()
        config.activityType = .traditionalStrengthTraining
        config.locationType = .indoor

        watchLaunchTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.store.startWatchApp(toHandle: config)
            } catch {
                guard !Task.isCancelled else { return }
                await self.fallbackToPhoneIfConnecting(execution: log.id)
            }
        }

        // Bounded startup watchdog: if Watch never mirrors within 12s, claim Health recording on iPhone
        // and reject any late Watch mirror via phoneClaimedExecutions so Apple Health never receives duplicates.
        watchTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard let self, !Task.isCancelled else { return }
            await self.fallbackToPhoneIfConnecting(execution: log.id)
        }
    }

    func handleWatchHealthUnavailable(execution id: UUID?) async {
        let target = id ?? execution
        guard let target else { return }
        await fallbackToPhoneIfConnecting(execution: target)
    }

    func handleWatchEndedLocally(execution id: UUID?) {
        guard session == nil, source != .phone, let current = execution, id == nil || id == current else { return }
        watchLaunchTask?.cancel()
        watchLaunchTask = nil
        watchTimeoutTask?.cancel()
        watchTimeoutTask = nil
        mirroredSession = nil
        fallbackLog = nil
        liveHeartRateBPM = nil
        liveActiveKcal = nil
        source = .watchEndedLocally
        UserDefaults.standard.removeObject(forKey: watchCompanionKey)
    }

    private func fallbackToPhoneIfConnecting(execution id: UUID) async {
        guard execution == id, source == .watchConnecting, mirroredSession == nil, session == nil,
              let log = fallbackLog, log.id == id else { return }
        watchTimeoutTask?.cancel()
        watchTimeoutTask = nil
        phoneClaimedExecutions.insert(id)
        fallbackLog = nil
        UserDefaults.standard.removeObject(forKey: watchCompanionKey)
        // Immediately instruct Watch to discard & retire this execution over durable LiftLink/applicationContext
        // so Apple Health never receives a duplicate workout if Watch finishes launching after timeout.
        recordOutcome(CompanionOutcome(execution: id, finishedAt: nil, endedAt: Date(), discarded: true))
        onNeedCompanionEnd?(id, nil, true)
        do {
            try await beginPhoneSession(log)
        } catch {
            discard(id)
        }
    }

    func attachMirroredWatchSession(_ workout: HKWorkoutSession) {
        // On cold relaunch, RunMirror.activate() runs before BallastAppState.bootstrap() calls restore(in:).
        // Buffer any incoming mirrored session until restore(in:) reconciles against TrainingCalendar.
        if !restored && execution == nil {
            pendingMirroredSession = workout
            return
        }
        // Strict single-writer guard: if no active lift exists, never blindly wildcard-discard a completed
        // Watch workout on post-finish reconnect; replay recorded outcomes explicitly and resolve via metrics.
        guard let activeExec = execution else {
            reconcileOrphanedMirroredSession(workout)
            return
        }
        if session != nil || source == .phone || source == .watchEndedLocally || phoneClaimedExecutions.contains(activeExec) {
            if let data = try? JSONEncoder().encode(LiftMirrorPacket.discard(execution: activeExec)) {
                Task { try? await workout.sendToRemoteWorkoutSession(data: data) }
            }
            return
        }
        watchTimeoutTask?.cancel()
        watchTimeoutTask = nil
        mirroredSession = workout
        workout.delegate = self
        source = .watch
        fallbackLog = nil
        if let data = pendingSnapshotData {
            Task { try? await workout.sendToRemoteWorkoutSession(data: data) }
        }
    }

    private func drainPendingMirroredSession() {
        guard let pending = pendingMirroredSession else { return }
        pendingMirroredSession = nil
        attachMirroredWatchSession(pending)
    }

    private func reconcileOrphanedMirroredSession(_ workout: HKWorkoutSession) {
        // Attach a transient delegate and wait for the Watch's .metrics(execution:) packet so we reply
        // strictly for that exact execution UUID (never replaying unrelated outcomes or wildcard-destroying a finish).
        workout.delegate = self
        if !transientMirroredSessions.contains(where: { $0 === workout }) {
            transientMirroredSessions.append(workout)
            if transientMirroredSessions.count > 4 {
                transientMirroredSessions.removeFirst()
            }
        }
    }

    func sendToWatch(_ packet: LiftMirrorPacket) {
        guard let data = try? JSONEncoder().encode(packet), data.count < 16_384 else { return }
        if case .snapshot = packet {
            pendingSnapshotData = data
        }
        guard let mirroredSession else { return }
        Task { try? await mirroredSession.sendToRemoteWorkoutSession(data: data) }
    }

    private func beginPhoneSession(_ log: LiftRecord) async throws {
        let config = HKWorkoutConfiguration()
        config.activityType = .traditionalStrengthTraining
        config.locationType = .indoor
        let workout = try HKWorkoutSession(healthStore: store, configuration: config)
        workout.delegate = self
        session = workout
        execution = log.id
        source = .phone
        fallbackLog = nil
        UserDefaults.standard.set(log.id.uuidString, forKey: key)
        UserDefaults.standard.removeObject(forKey: watchCompanionKey)
        let builder = workout.associatedWorkoutBuilder()
        builder.dataSource = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: config)
        do {
            workout.startActivity(with: log.startedAt)
            try await builder.beginCollection(at: log.startedAt)
            try await builder.addMetadata(StrengthWorkoutMetadataSeam(externalUUID: log.id).healthKitMetadataDictionary())
        } catch {
            clear()
            workout.end()
            builder.discardWorkout()
            throw error
        }
    }

    func restore(in calendar: TrainingCalendar) async {
        restored = true
        defer { drainPendingMirroredSession() }
        guard !restoring, !starting, session == nil else { return }
        if let watchExec = UserDefaults.standard.string(forKey: watchCompanionKey).flatMap(UUID.init(uuidString:)) {
            if let log = calendar.entries.compactMap(\.lift).first(where: { $0.id == watchExec }),
               log.owner == .phone, log.recordsHealth == true {
                if log.finishedAt == nil {
                    execution = watchExec
                    source = mirroredSession != nil ? .watch : .watchConnecting
                    if let entry = calendar.entries.first(where: { $0.lift?.id == watchExec }),
                       let snap = PhoneLiveLift.make(from: entry, library: calendar.strengthLibrary) {
                        sendToWatch(.snapshot(snap))
                    }
                } else {
                    // iPhone crashed after finishing sets but before notifying Watch; finish Watch cleanly now.
                    recordOutcome(CompanionOutcome(execution: watchExec, finishedAt: log.finishedAt, endedAt: Date(), discarded: false))
                    if let targetSession = mirroredSession ?? pendingMirroredSession,
                       let data = try? JSONEncoder().encode(LiftMirrorPacket.finish(execution: watchExec, at: log.finishedAt ?? Date())) {
                        pendingMirroredSession = nil
                        try? await targetSession.sendToRemoteWorkoutSession(data: data)
                    }
                    onNeedCompanionEnd?(watchExec, log.finishedAt, false)
                    clear()
                }
            } else {
                // iPhone crashed after discarding the empty lift before notifying Watch; discard Watch cleanly now.
                recordOutcome(CompanionOutcome(execution: watchExec, finishedAt: nil, endedAt: Date(), discarded: true))
                if let targetSession = mirroredSession ?? pendingMirroredSession,
                   let data = try? JSONEncoder().encode(LiftMirrorPacket.discard(execution: watchExec)) {
                    pendingMirroredSession = nil
                    try? await targetSession.sendToRemoteWorkoutSession(data: data)
                }
                onNeedCompanionEnd?(watchExec, nil, true)
                clear()
            }
            return
        }
        guard let id = UserDefaults.standard.string(forKey: key).flatMap(UUID.init(uuidString:)),
              let log = calendar.entries.compactMap(\.lift).first(where: { $0.id == id }),
              log.owner == .phone, log.recordsHealth == true else { return }
        restoring = true
        defer { restoring = false }
        do {
            guard let workout = try await store.recoverActiveWorkoutSession() else { clear(); return }
            let metadata = workout.associatedWorkoutBuilder().metadata
            guard metadata[HKMetadataKeyExternalUUID] as? String == id.uuidString,
                  metadata[HKMetadataKeySyncIdentifier] as? String == StrengthWorkoutMetadataSeam(externalUUID: id).syncIdentifier
            else { clear(); return }
            session = workout
            execution = id
            source = .phone
            workout.delegate = self
            if let end = log.finishedAt { _ = try await finish(id, at: end) }
        } catch {
            // Keep the durable marker on transient recovery failure, never create a replacement workout.
        }
    }

    func discard(_ id: UUID) {
        recordOutcome(CompanionOutcome(execution: id, finishedAt: nil, endedAt: Date(), discarded: true))
        guard execution == id else { return }
        if source == .watch || source == .watchConnecting || source == .watchEndedLocally {
            if let mirrored = mirroredSession,
               let data = try? JSONEncoder().encode(LiftMirrorPacket.discard(execution: id)) {
                Task { try? await mirrored.sendToRemoteWorkoutSession(data: data) }
            }
            clear()
            return
        }
        guard let session else { clear(); return }
        clear()
        session.end()
        session.associatedWorkoutBuilder().discardWorkout()
    }

    @discardableResult
    func finish(_ id: UUID, at date: Date) async throws -> CompanionEndAction {
        guard execution == id else { throw CocoaError(.fileNoSuchFile) }
        if source == .watchEndedLocally {
            clear()
            return .none
        }
        if source == .watch || source == .watchConnecting {
            recordOutcome(CompanionOutcome(execution: id, finishedAt: date, endedAt: Date(), discarded: false))
            if let mirrored = mirroredSession,
               let data = try? JSONEncoder().encode(LiftMirrorPacket.finish(execution: id, at: date)) {
                try? await mirrored.sendToRemoteWorkoutSession(data: data)
            }
            clear()
            return .finish
        }
        // iPhone owns HealthKit recording: Watch must discard any stale/late session, never save a duplicate workout.
        recordOutcome(CompanionOutcome(execution: id, finishedAt: nil, endedAt: Date(), discarded: true))
        guard let session, stopping == nil else { throw CocoaError(.fileNoSuchFile) }
        defer {
            clear()
            session.end()
        }
        let end: Date
        if session.state == .stopped {
            end = date
        } else {
            let (events, continuation) = AsyncStream<Date>.makeStream()
            stopping = continuation
            let timeout = Task {
                try? await Task.sleep(for: .seconds(10))
                continuation.finish()
            }
            defer { timeout.cancel() }
            session.stopActivity(with: date)
            var iterator = events.makeAsyncIterator()
            guard let stopped = await iterator.next() else { throw CocoaError(.fileWriteUnknown) }
            end = stopped
        }
        let builder = session.associatedWorkoutBuilder()
        try await builder.endCollection(at: end)
        // Past this point HealthKit may commit even if our process never receives its reply.
        UserDefaults.standard.removeObject(forKey: key)
        guard try await builder.finishWorkout() != nil else { throw CocoaError(.fileWriteUnknown) }
        return .discard
    }

    private func recordOutcome(_ outcome: CompanionOutcome) {
        recentOutcomes[outcome.execution] = outcome
        if recentOutcomes.count > 16 {
            let trimmed = recentOutcomes.values
                .sorted { $0.endedAt < $1.endedAt }
                .suffix(16)
            recentOutcomes = Dictionary(trimmed.map { ($0.execution, $0) }, uniquingKeysWith: { _, newer in newer })
        }
        if let encoded = try? JSONEncoder().encode(Array(recentOutcomes.values)) {
            UserDefaults.standard.set(encoded, forKey: outcomesKey)
        }
    }

    private func clear() {
        watchLaunchTask?.cancel()
        watchLaunchTask = nil
        watchTimeoutTask?.cancel()
        watchTimeoutTask = nil
        stopping?.finish()
        stopping = nil
        session = nil
        mirroredSession = nil
        execution = nil
        fallbackLog = nil
        pendingSnapshotData = nil
        source = .none
        liveHeartRateBPM = nil
        liveActiveKcal = nil
        UserDefaults.standard.removeObject(forKey: key)
        UserDefaults.standard.removeObject(forKey: watchCompanionKey)
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didReceiveDataFromRemoteWorkoutSession data: [Data]) {
        let packets = data.compactMap { chunk -> LiftMirrorPacket? in
            guard chunk.count < 16_384 else { return nil }
            return try? JSONDecoder().decode(LiftMirrorPacket.self, from: chunk)
        }
        guard !packets.isEmpty else { return }
        Task { @MainActor in
            if self.transientMirroredSessions.contains(where: { $0 === workoutSession }) {
                for packet in packets {
                    if case .metrics(let exec, _, _, _) = packet {
                        let reply: LiftMirrorPacket?
                        if let exec {
                            if let outcome = self.recentOutcomes[exec], !outcome.discarded {
                                reply = .finish(execution: exec, at: outcome.finishedAt ?? outcome.endedAt)
                            } else {
                                reply = .discard(execution: exec)
                            }
                        } else if self.recentOutcomes.values.allSatisfy(\.discarded) {
                            reply = .discard(execution: nil)
                        } else {
                            reply = nil
                        }
                        if let reply, let encoded = try? JSONEncoder().encode(reply) {
                            Task { try? await workoutSession.sendToRemoteWorkoutSession(data: encoded) }
                            self.transientMirroredSessions.removeAll { $0 === workoutSession }
                            return
                        }
                    }
                }
                return
            }
            guard self.mirroredSession === workoutSession else { return }
            for packet in packets {
                switch packet {
                case .metrics(let exec, let bpm, let kcal, _):
                    guard let current = self.execution, exec == nil || exec == current else { continue }
                    self.liveHeartRateBPM = bpm
                    self.liveActiveKcal = kcal
                    self.source = .watch
                case .healthUnavailable(let id):
                    await self.handleWatchHealthUnavailable(execution: id)
                case .watchEndedLocally(let id):
                    self.handleWatchEndedLocally(execution: id)
                case .logCurrentSet, .logEditedSet, .skipCurrentSet, .endRest, .skipRest, .adjustRest:
                    self.onWatchCommand?(packet)
                case .snapshot, .finish, .discard, .cardioLaunch:
                    break
                }
            }
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
                                    from fromState: HKWorkoutSessionState, date: Date) {
        if toState == .stopped {
            Task { @MainActor in
                if session === workoutSession { stopping?.yield(date) }
            }
        } else if toState == .ended {
            interrupted(workoutSession)
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: any Error) {
        interrupted(workoutSession)
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didDisconnectFromRemoteDeviceWithError error: (any Error)?) {
        Task { @MainActor in
            self.transientMirroredSessions.removeAll { $0 === workoutSession }
            guard self.mirroredSession === workoutSession else { return }
            self.mirroredSession = nil
            self.liveHeartRateBPM = nil
            self.liveActiveKcal = nil
            if self.source == .watch { self.source = .watchConnecting }
        }
    }

    nonisolated private func interrupted(_ workout: HKWorkoutSession) {
        Task { @MainActor in
            self.transientMirroredSessions.removeAll { $0 === workout }
            if session === workout {
                clear()
            } else if mirroredSession === workout {
                mirroredSession = nil
                liveHeartRateBPM = nil
                liveActiveKcal = nil
                if source == .watch { source = .watchConnecting }
            }
        }
    }
}
