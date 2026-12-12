// WatchWorkout — The Watch is the sole HealthKit writer for a reserved session.
// INVARIANT: An interrupted finish is never retried. The execution UUID is stable.
// WHY: Reconnection transfers set events, never an instruction to create another workout.

import HealthKit
import BulkheadHealth

@MainActor
final class WatchWorkout: NSObject, HKWorkoutSessionDelegate {
    private let store = HKHealthStore()
    private var session: HKWorkoutSession?
    var interrupted: (() -> Void)?

    func authorize() async throws {
        guard HKHealthStore.isHealthDataAvailable() else { throw CocoaError(.featureUnsupported) }
        let type = HKObjectType.workoutType()
        let read: Set<HKObjectType> = [type, HKQuantityType(.heartRate), HKQuantityType(.activeEnergyBurned)]
        try await store.requestAuthorization(toShare: [type], read: read)
        guard store.authorizationStatus(for: type) == .sharingAuthorized else { throw CocoaError(.fileWriteNoPermission) }
    }

    func start(_ log: LiftRecord) async throws {
        let config = HKWorkoutConfiguration()
        config.activityType = .traditionalStrengthTraining
        config.locationType = .indoor
        let workout = try HKWorkoutSession(healthStore: store, configuration: config)
        session = workout
        workout.delegate = self
        let builder = workout.associatedWorkoutBuilder()
        builder.dataSource = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: config)
        workout.startActivity(with: log.startedAt)
        try await builder.beginCollection(at: log.startedAt)
        try await builder.addMetadata(StrengthWorkoutMetadataSeam(externalUUID: log.id).healthKitMetadataDictionary())
    }

    func recover(for id: UUID) async throws {
        guard let restored = try await store.recoverActiveWorkoutSession() else { throw CocoaError(.fileNoSuchFile) }
        let builder = restored.associatedWorkoutBuilder()
        let expected = StrengthWorkoutMetadataSeam(externalUUID: id)
        guard builder.metadata[HKMetadataKeyExternalUUID] as? String == id.uuidString,
              builder.metadata[HKMetadataKeySyncIdentifier] as? String == expected.syncIdentifier else {
            throw CocoaError(.fileReadCorruptFile)
        }
        session = restored
        restored.delegate = self
    }

    func discard() {
        guard let session else { return }
        self.session = nil
        session.end()
        session.associatedWorkoutBuilder().discardWorkout()
    }

    func finish(at date: Date) async throws {
        guard let session else { throw CocoaError(.fileNoSuchFile) }
        let builder = session.associatedWorkoutBuilder()
        self.session = nil
        session.end()
        try await builder.endCollection(at: date)
        guard try await builder.finishWorkout() != nil else { throw CocoaError(.fileWriteUnknown) }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
                                    from fromState: HKWorkoutSessionState, date: Date) {
        if toState == .ended { reportEnd(workoutSession) }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: any Error) {
        reportEnd(workoutSession)
    }

    nonisolated private func reportEnd(_ workout: HKWorkoutSession) {
        Task { @MainActor in
            guard self.session === workout else { return }
            self.session = nil
            self.interrupted?()
        }
    }
}
