// LiftHealthRecorder — Optional iPhone recording for a single live lift.
// INVARIANT: Only the device that started HealthKit can finish it. Never retry an uncertain save.
// WHY: A persisted execution UUID lets a restart recover the original builder or leave sets intact.

import BulkheadHealth
import HealthKit
import Observation

@MainActor @Observable
final class LiftHealthRecorder: NSObject, HKWorkoutSessionDelegate {
    static let shared = LiftHealthRecorder()
    private let store = HKHealthStore()
    private let key = "ballast.phone.activeLiftRecording"
    private var session: HKWorkoutSession?
    private var stopping: AsyncStream<Date>.Continuation?
    private var restoring = false
    private(set) var execution: UUID?
    private(set) var starting = false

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
        if health, let log = state.training.entries.first(where: { $0.id == sessionID })?.lift, log.id == op.id {
            do { try await begin(log) }
            catch { discard(log.id) }
        }
        return sessionID
    }

    private func begin(_ log: LiftRecord) async throws {
        let config = HKWorkoutConfiguration()
        config.activityType = .traditionalStrengthTraining
        config.locationType = .indoor
        let workout = try HKWorkoutSession(healthStore: store, configuration: config)
        workout.delegate = self
        session = workout
        execution = log.id
        UserDefaults.standard.set(log.id.uuidString, forKey: key)
        let builder = workout.associatedWorkoutBuilder()
        builder.dataSource = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: config)
        workout.startActivity(with: log.startedAt)
        try await builder.beginCollection(at: log.startedAt)
        try await builder.addMetadata(StrengthWorkoutMetadataSeam(externalUUID: log.id).healthKitMetadataDictionary())
    }

    func restore(in calendar: TrainingCalendar) async {
        guard !restoring, !starting, session == nil,
              let id = UserDefaults.standard.string(forKey: key).flatMap(UUID.init(uuidString:)),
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
            workout.delegate = self
            if let end = log.finishedAt { try await finish(id, at: end) }
        } catch {
            // Keep the durable marker on transient recovery failure, never create a replacement workout.
        }
    }

    func discard(_ id: UUID) {
        guard execution == id, let session else { return }
        clear()
        session.end()
        session.associatedWorkoutBuilder().discardWorkout()
    }

    func finish(_ id: UUID, at date: Date) async throws {
        guard execution == id, let session, stopping == nil else { throw CocoaError(.fileNoSuchFile) }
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
        stopping?.finish()
        stopping = nil
        session = nil
        execution = nil
        UserDefaults.standard.removeObject(forKey: key)
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
                                    from fromState: HKWorkoutSessionState, date: Date) {
        if toState == .stopped {
            Task { @MainActor in
                if session === workoutSession { stopping?.yield(date) }
            }
        } else if toState == .ended { interrupted(workoutSession) }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: any Error) {
        interrupted(workoutSession)
    }

    nonisolated private func interrupted(_ workout: HKWorkoutSession) {
        Task { @MainActor in
            if session === workout { clear() }
        }
    }
}
