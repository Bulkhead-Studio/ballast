// LiftHealthRecorder — Single-writer HealthKit recording for phone lifts, preferring auto-launched Apple Watch mirroring.
// INVARIANT: Only one device (Watch or iPhone, never both) owns the HKWorkoutBuilder for a lift execution UUID.
// WHY: Launches BallastWatch automatically on workout start for wrist HR/calories and falls back cleanly to iPhone if unavailable.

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
    }

    static let shared = LiftHealthRecorder()
    private let store = HKHealthStore()
    private let key = "ballast.phone.activeLiftRecording"
    private let watchCompanionKey = "ballast.phone.watchCompanionExecution"

    private var session: HKWorkoutSession?
    private var mirroredSession: HKWorkoutSession?
    private var stopping: AsyncStream<Date>.Continuation?
    private var restoring = false
    private var watchLaunchTask: Task<Void, Never>?
    private var fallbackLog: LiftRecord?
    private var pendingSnapshotData: Data?

    private(set) var execution: UUID?
    private(set) var starting = false
    private(set) var source: RecordingSource = .none
    private(set) var liveHeartRateBPM: Double?
    private(set) var liveActiveKcal: Double?

    var onWatchCommand: ((LiftMirrorPacket) -> Void)?

    func isWatchConnected(execution id: UUID) -> Bool {
        execution == id && source == .watch
    }

    func isWatchConnecting(execution id: UUID) -> Bool {
        execution == id && source == .watchConnecting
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
            if canLaunchWatchCompanion() {
                launchWatchCompanion(for: log)
            } else {
                do { try await beginPhoneSession(log) }
                catch { discard(log.id) }
            }
        }
        return sessionID
    }

    private func canLaunchWatchCompanion() -> Bool {
        guard WCSession.isSupported() else { return false }
        let wc = WCSession.default
        return wc.activationState == .activated && wc.isPaired && wc.isWatchAppInstalled
    }

    private func launchWatchCompanion(for log: LiftRecord) {
        watchLaunchTask?.cancel()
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
    }

    func handleWatchHealthUnavailable(execution id: UUID?) async {
        let target = id ?? execution
        guard let target else { return }
        await fallbackToPhoneIfConnecting(execution: target)
    }

    private func fallbackToPhoneIfConnecting(execution id: UUID) async {
        guard execution == id, source == .watchConnecting, mirroredSession == nil, session == nil,
              let log = fallbackLog, log.id == id else { return }
        fallbackLog = nil
        UserDefaults.standard.removeObject(forKey: watchCompanionKey)
        do {
            try await beginPhoneSession(log)
        } catch {
            clear()
        }
    }

    func attachMirroredWatchSession(_ workout: HKWorkoutSession) {
        mirroredSession = workout
        workout.delegate = self
        if execution != nil {
            source = .watch
            fallbackLog = nil
            if let data = pendingSnapshotData {
                Task { try? await workout.sendToRemoteWorkoutSession(data: data) }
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
        workout.startActivity(with: log.startedAt)
        try await builder.beginCollection(at: log.startedAt)
        try await builder.addMetadata(StrengthWorkoutMetadataSeam(externalUUID: log.id).healthKitMetadataDictionary())
    }

    func restore(in calendar: TrainingCalendar) async {
        guard !restoring, !starting, session == nil else { return }
        if let watchExec = UserDefaults.standard.string(forKey: watchCompanionKey).flatMap(UUID.init(uuidString:)),
           let log = calendar.entries.compactMap(\.lift).first(where: { $0.id == watchExec }),
           log.owner == .phone, log.recordsHealth == true {
            if log.finishedAt == nil {
                execution = watchExec
                source = mirroredSession != nil ? .watch : .watchConnecting
                if let entry = calendar.entries.first(where: { $0.lift?.id == watchExec }),
                   let snap = PhoneLiveLift.make(from: entry, library: calendar.strengthLibrary) {
                    sendToWatch(.snapshot(snap))
                }
            } else {
                UserDefaults.standard.removeObject(forKey: watchCompanionKey)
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
            if let end = log.finishedAt { try await finish(id, at: end) }
        } catch {
            // Keep the durable marker on transient recovery failure, never create a replacement workout.
        }
    }

    func discard(_ id: UUID) {
        guard execution == id else { return }
        if source == .watch || source == .watchConnecting {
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

    func finish(_ id: UUID, at date: Date) async throws {
        guard execution == id else { throw CocoaError(.fileNoSuchFile) }
        if source == .watch || source == .watchConnecting {
            if let mirrored = mirroredSession,
               let data = try? JSONEncoder().encode(LiftMirrorPacket.finish(execution: id, at: date)) {
                try? await mirrored.sendToRemoteWorkoutSession(data: data)
            }
            clear()
            return
        }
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
    }

    private func clear() {
        watchLaunchTask?.cancel()
        watchLaunchTask = nil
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
        guard let latest = data.last, latest.count < 16_384,
              let packet = try? JSONDecoder().decode(LiftMirrorPacket.self, from: latest) else { return }
        Task { @MainActor in
            guard self.mirroredSession === workoutSession else { return }
            switch packet {
            case .metrics(_, let bpm, let kcal, _):
                self.liveHeartRateBPM = bpm
                self.liveActiveKcal = kcal
                if self.execution != nil { self.source = .watch }
            case .healthUnavailable(let id):
                await self.handleWatchHealthUnavailable(execution: id)
            case .logCurrentSet, .skipCurrentSet, .endRest:
                self.onWatchCommand?(packet)
            case .snapshot, .finish, .discard:
                break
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
            guard self.mirroredSession === workoutSession else { return }
            self.mirroredSession = nil
            self.liveHeartRateBPM = nil
            self.liveActiveKcal = nil
            if self.source == .watch { self.source = .watchConnecting }
        }
    }

    nonisolated private func interrupted(_ workout: HKWorkoutSession) {
        Task { @MainActor in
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
