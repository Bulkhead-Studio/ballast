// WatchCompanionLift — Auto-launched Apple Watch live lift companion with mirrored HealthKit HR & 1-tap set logging.
// INVARIANT: Watch is the sole HKWorkoutBuilder writer for mirrored phone lifts; never retry an uncertain finish.
// WHY: Launching BallastWatch via HKHealthStore.startWatchApp surfaces live wrist controls and optical HR automatically.

import BulkheadHealth
import HealthKit
import Observation
import SwiftUI
import WatchKit

@MainActor @Observable
final class WatchCompanionLift: NSObject, HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate {
    private struct PersistedState: Codable {
        var execution: UUID?
        var startedAt: Date
        var saving: Bool
    }

    private let store = HKHealthStore()
    private let url = URL.applicationSupportDirectory.appending(path: "CompanionLift.json")
    private var session: HKWorkoutSession?
    private var attachedMetadataExecution: UUID?
    private var persisted: PersistedState?
    private var sendingMetrics = false
    private var finishing = false

    private(set) var active = false
    private(set) var recordingHealth = false
    private(set) var liveLift: PhoneLiveLift?
    private(set) var bpm: Double?
    private(set) var activeKcal: Double?
    var message: String?

    var sendViaLink: ((LiftMirrorPacket) -> Void)?

    func startFromPhone(configuration: HKWorkoutConfiguration, currentSnapshot: PhoneLiveLift?) async {
        active = true
        if let currentSnapshot {
            liveLift = currentSnapshot
        }
        if let existing = session {
            // Already running a companion workout; ensure metadata and mirror stay fresh.
            if let exec = liveLift?.execution {
                await attachMetadataIfNeeded(execution: exec, builder: existing.associatedWorkoutBuilder())
            }
            sendMetrics()
            return
        }
        do {
            guard HKHealthStore.isHealthDataAvailable() else { throw CocoaError(.featureUnsupported) }
            let workoutType = HKObjectType.workoutType()
            let readTypes: Set<HKObjectType> = [
                workoutType,
                HKQuantityType(.heartRate),
                HKQuantityType(.activeEnergyBurned)
            ]
            try await store.requestAuthorization(toShare: [workoutType], read: readTypes)
            guard store.authorizationStatus(for: workoutType) == .sharingAuthorized else {
                throw CocoaError(.fileWriteNoPermission)
            }

            let workout = try HKWorkoutSession(healthStore: store, configuration: configuration)
            let startDate = liveLift?.startedAt ?? Date()
            try persist(PersistedState(execution: liveLift?.execution, startedAt: startDate, saving: false))

            session = workout
            recordingHealth = true
            attachedMetadataExecution = nil
            workout.delegate = self

            let builder = workout.associatedWorkoutBuilder()
            builder.dataSource = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: configuration)
            builder.delegate = self

            workout.startActivity(with: startDate)
            try await builder.beginCollection(at: startDate)

            if let exec = liveLift?.execution {
                await attachMetadataIfNeeded(execution: exec, builder: builder)
            }
            try? await workout.startMirroringToCompanionDevice()
            WKInterfaceDevice.current().play(.start)
            updateMetrics(from: builder)
        } catch {
            recordingHealth = false
            session = nil
            removePersisted()
            // Tell iPhone so it can fall back to local HealthKit recording while Watch still mirrors set UI.
            sendViaLink?(.healthUnavailable(execution: liveLift?.execution))
        }
    }

    func recover() async {
        guard session == nil, FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            let saved = try JSONDecoder().decode(PersistedState.self, from: Data(contentsOf: url))
            guard let workout = try await store.recoverActiveWorkoutSession(),
                  workout.workoutConfiguration.activityType == .traditionalStrengthTraining ||
                  workout.workoutConfiguration.activityType == .functionalStrengthTraining else {
                removePersisted()
                return
            }
            if saved.saving {
                workout.end()
                workout.associatedWorkoutBuilder().discardWorkout()
                removePersisted()
                return
            }
            persisted = saved
            session = workout
            active = true
            recordingHealth = true
            attachedMetadataExecution = saved.execution
            workout.delegate = self
            let builder = workout.associatedWorkoutBuilder()
            builder.delegate = self
            try? await workout.startMirroringToCompanionDevice()
            updateMetrics(from: builder)
        } catch {
            removePersisted()
        }
    }

    func applySnapshot(_ lift: PhoneLiveLift) async {
        liveLift = lift
        active = true
        if let workout = session {
            await attachMetadataIfNeeded(execution: lift.execution, builder: workout.associatedWorkoutBuilder())
            sendMetrics()
        }
    }

    func finishFromPhone(execution: UUID, at date: Date) async {
        guard !finishing else { return }
        if let currentExec = liveLift?.execution ?? persisted?.execution, currentExec != execution {
            return
        }
        await finishSession(execution: execution, at: date)
    }

    func discardFromPhone(execution: UUID) {
        if let currentExec = liveLift?.execution ?? persisted?.execution, currentExec != execution {
            return
        }
        discardSession()
    }

    func endLocallyOnWatch() async {
        guard !finishing else { return }
        await finishSession(execution: liveLift?.execution ?? persisted?.execution, at: Date())
    }

    func logCurrentSet() {
        guard let lift = liveLift, let targetID = lift.targetID else { return }
        WKInterfaceDevice.current().play(.click)
        sendCommand(.logCurrentSet(execution: lift.execution, targetID: targetID))
    }

    func skipCurrentSet() {
        guard let lift = liveLift, let targetID = lift.targetID else { return }
        WKInterfaceDevice.current().play(.directionDown)
        sendCommand(.skipCurrentSet(execution: lift.execution, targetID: targetID))
    }

    func endRest() {
        guard let lift = liveLift else { return }
        WKInterfaceDevice.current().play(.click)
        sendCommand(.endRest(execution: lift.execution))
    }

    private func sendCommand(_ packet: LiftMirrorPacket) {
        sendViaLink?(packet)
        guard let session, let data = try? JSONEncoder().encode(packet), data.count < 16_384 else { return }
        Task { try? await session.sendToRemoteWorkoutSession(data: data) }
    }

    private func attachMetadataIfNeeded(execution: UUID, builder: HKLiveWorkoutBuilder) async {
        guard attachedMetadataExecution != execution else { return }
        attachedMetadataExecution = execution
        if var state = persisted {
            state.execution = execution
            try? persist(state)
        }
        try? await builder.addMetadata(StrengthWorkoutMetadataSeam(externalUUID: execution).healthKitMetadataDictionary())
    }

    private func finishSession(execution: UUID?, at date: Date) async {
        finishing = true
        defer { finishing = false }
        guard let workout = session else {
            clearAll()
            return
        }
        let builder = workout.associatedWorkoutBuilder()
        if let execution {
            await attachMetadataIfNeeded(execution: execution, builder: builder)
        }
        if var state = persisted {
            state.saving = true
            try? persist(state)
        }
        session = nil
        workout.end()
        do {
            try await builder.endCollection(at: date)
            _ = try await builder.finishWorkout()
            WKInterfaceDevice.current().play(.success)
        } catch {
            message = "Check Apple Health. Ballast won’t save this workout twice."
        }
        clearAll()
    }

    private func discardSession() {
        if let workout = session {
            session = nil
            workout.end()
            workout.associatedWorkoutBuilder().discardWorkout()
        }
        clearAll()
    }

    private func clearAll() {
        session = nil
        attachedMetadataExecution = nil
        persisted = nil
        active = false
        recordingHealth = false
        liveLift = nil
        bpm = nil
        activeKcal = nil
        removePersisted()
    }

    private func persist(_ state: PersistedState) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(state).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        persisted = state
    }

    private func removePersisted() {
        try? FileManager.default.removeItem(at: url)
    }

    private func updateMetrics(from builder: HKLiveWorkoutBuilder) {
        guard let session, session.associatedWorkoutBuilder() === builder else { return }
        bpm = builder.statistics(for: HKQuantityType(.heartRate))?.mostRecentQuantity()?.doubleValue(
            for: .count().unitDivided(by: .minute())
        )
        activeKcal = builder.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity()?.doubleValue(
            for: .kilocalorie()
        )
        sendMetrics()
    }

    private func sendMetrics() {
        guard let session, !sendingMetrics else { return }
        let stateLabel = session.state == .paused ? "paused" : "running"
        let packet = LiftMirrorPacket.metrics(
            execution: liveLift?.execution ?? persisted?.execution,
            bpm: bpm,
            activeKcal: activeKcal,
            state: stateLabel
        )
        guard let data = try? JSONEncoder().encode(packet), data.count < 16_384 else { return }
        sendingMetrics = true
        Task {
            defer { self.sendingMetrics = false }
            try? await session.sendToRemoteWorkoutSession(data: data)
        }
    }

    nonisolated func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        Task { @MainActor in self.updateMetrics(from: workoutBuilder) }
    }

    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {
        Task { @MainActor in self.updateMetrics(from: workoutBuilder) }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didReceiveDataFromRemoteWorkoutSession data: [Data]) {
        guard let latest = data.last, latest.count < 16_384,
              let packet = try? JSONDecoder().decode(LiftMirrorPacket.self, from: latest) else { return }
        Task { @MainActor in
            switch packet {
            case .snapshot(let lift):
                await self.applySnapshot(lift)
            case .finish(let exec, let end):
                await self.finishFromPhone(execution: exec, at: end)
            case .discard(let exec):
                self.discardFromPhone(execution: exec)
            default:
                break
            }
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
                                    from fromState: HKWorkoutSessionState, date: Date) {
        Task { @MainActor in
            guard self.session === workoutSession else { return }
            if toState == .ended && !self.finishing {
                self.clearAll()
            }
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: any Error) {
        Task { @MainActor in
            guard self.session === workoutSession else { return }
            self.recordingHealth = false
            self.session = nil
            self.removePersisted()
        }
    }
}

struct WatchCompanionLiftView: View {
    let companion: WatchCompanionLift
    @State private var confirmEnd = false
    @State private var restEndedAt: Date?

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                HStack {
                    if let started = companion.liveLift?.startedAt {
                        Text(started, style: .timer)
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.mint)
                    } else {
                        Text("Live Lift")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.mint)
                    }
                    Spacer()
                    if let bpm = companion.bpm {
                        HStack(spacing: 3) {
                            Image(systemName: "heart.fill")
                                .font(.caption2)
                                .foregroundStyle(.red)
                            Text("\(Int(bpm.rounded()))")
                                .font(.caption.weight(.bold).monospacedDigit())
                        }
                    }
                }

                if let lift = companion.liveLift {
                    if let deadline = lift.restUntil, deadline != restEndedAt, deadline > .now {
                        Button {
                            companion.endRest()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "timer")
                                Text(timerInterval: min(Date.now, deadline)...deadline, countsDown: true)
                                    .monospacedDigit().bold()
                                Spacer(minLength: 2)
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .font(.footnote)
                        }
                        .tint(.orange)
                        .task(id: deadline) {
                            let delay = max(0, deadline.timeIntervalSinceNow)
                            try? await Task.sleep(for: .seconds(delay))
                            if !Task.isCancelled {
                                restEndedAt = deadline
                                WKInterfaceDevice.current().play(.notification)
                            }
                        }
                    }

                    if let exercise = lift.exerciseName, lift.targetID != nil {
                        VStack(spacing: 3) {
                            Text(exercise)
                                .font(.headline)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                            if let label = lift.setLabel {
                                Text(label)
                                    .font(.caption)
                                    .foregroundStyle(setKindColor(lift.setKind))
                            }
                        }
                        .padding(.top, 2)

                        Button {
                            companion.logCurrentSet()
                        } label: {
                            Label(lift.setDetail ?? "Log Set", systemImage: "checkmark")
                                .font(.headline)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.mint)

                        Button("Skip Set", systemImage: "forward.end") {
                            companion.skipCurrentSet()
                        }
                        .font(.footnote)
                    } else {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.title2)
                            .foregroundStyle(.mint)
                        Text(lift.totalSets == 0 ? "Add an exercise on iPhone" : "All sets logged")
                            .font(.headline)
                            .multilineTextAlignment(.center)
                        Text("Finish your lift on iPhone.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 6) {
                        Text("\(lift.loggedSets)/\(lift.totalSets) sets")
                        if let kcal = companion.activeKcal, kcal >= 1 {
                            Text("·")
                            Text("\(Int(kcal.rounded())) kcal")
                        }
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                } else {
                    ProgressView()
                    Text("Syncing lift from iPhone…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                if companion.recordingHealth {
                    Button("End on Watch", role: .destructive) {
                        confirmEnd = true
                    }
                    .font(.caption2)
                    .padding(.top, 6)
                    .confirmationDialog("Finish Watch recording?", isPresented: $confirmEnd) {
                        Button("Finish Workout", role: .destructive) {
                            Task { await companion.endLocallyOnWatch() }
                        }
                    }
                }
            }
            .padding(.horizontal, 4)
        }
    }

    private func setKindColor(_ kind: LiftSetKind?) -> Color {
        switch kind {
        case .warmup: .orange
        case .failure: .red
        case .dropSet: .blue
        case .normal, nil: .secondary
        }
    }
}
