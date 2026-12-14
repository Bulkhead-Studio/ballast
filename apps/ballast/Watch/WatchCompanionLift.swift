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
        var retiredExecutions: [UUID]?
    }

    private let store = HKHealthStore()
    private let url = URL.applicationSupportDirectory.appending(path: "CompanionLift.json")
    private var session: HKWorkoutSession?
    private var attachedMetadataExecution: UUID?
    private var persisted: PersistedState?
    private var retiredExecutions: [UUID] = []
    private var sendingMetrics = false
    private var finishing = false
    private var sessionGeneration = 0
    private var lifecycleTask: Task<Void, Never>?
    private var commandSendTask: Task<Void, Never>?
    private var debounceTask: Task<Void, Never>?
    private var restOverrideTask: Task<Void, Never>?
    private var pendingRestCommands = 0
    private(set) var restOverrideExecution: UUID?
    private(set) var restOverrideTarget: LiftSetID?
    private(set) var restOverrideDeadline: Date?
    private(set) var hasRestOverride = false

    private(set) var active = false
    private(set) var recordingHealth = false
    private(set) var liveLift: PhoneLiveLift?
    private(set) var bpm: Double?
    private(set) var activeKcal: Double?
    private(set) var commandInFlight = false
    var message: String?

    var effectiveRestUntil: Date? {
        guard let lift = liveLift else { return nil }
        if hasRestOverride && restOverrideExecution == lift.execution && restOverrideTarget == lift.targetID {
            return restOverrideDeadline
        }
        return lift.restUntil
    }

    var sendViaLink: ((LiftMirrorPacket) -> Void)?
    var onHealthUnavailable: ((UUID?) -> Void)?
    var onEndedLocally: ((UUID?) -> Void)?

    private func serialized(_ work: @escaping @MainActor () async -> Void) async {
        let previous = lifecycleTask
        let next = Task { @MainActor in
            await previous?.value
            await work()
        }
        lifecycleTask = next
        await next.value
    }

    func isRetired(_ execution: UUID) -> Bool {
        retiredExecutions.contains(execution)
    }

    func startFromPhone(configuration: HKWorkoutConfiguration, currentSnapshot: PhoneLiveLift?) async {
        await serialized { [self] in
            await self.startFromPhoneLocked(configuration: configuration, currentSnapshot: currentSnapshot)
        }
    }

    private func startFromPhoneLocked(configuration: HKWorkoutConfiguration, currentSnapshot: PhoneLiveLift?) async {
        loadRetiredIfNeeded()
        // If an older session is still open for a different execution, close it cleanly first.
        if session != nil,
           let incomingExec = currentSnapshot?.execution,
           let openExec = attachedMetadataExecution ?? persisted?.execution,
           openExec != incomingExec {
            await finishSessionLocked(execution: openExec, at: Date(), allowUnbound: false)
        }

        if let currentSnapshot, isRetired(currentSnapshot.execution) {
            return
        }

        active = true
        if let currentSnapshot {
            liveLift = currentSnapshot
        }
        if let existing = session {
            if let exec = liveLift?.execution {
                await attachMetadataIfNeeded(execution: exec, builder: existing.associatedWorkoutBuilder())
            }
            sendMetrics()
            return
        }

        sessionGeneration &+= 1
        let generation = sessionGeneration
        let requestedExec = liveLift?.execution

        var createdSession: HKWorkoutSession?
        do {
            guard HKHealthStore.isHealthDataAvailable() else { throw CocoaError(.featureUnsupported) }
            let workoutType = HKObjectType.workoutType()
            let readTypes: Set<HKObjectType> = [
                workoutType,
                HKQuantityType(.heartRate),
                HKQuantityType(.activeEnergyBurned)
            ]
            try await store.requestAuthorization(toShare: [workoutType], read: readTypes)
            guard generation == sessionGeneration, active,
                  requestedExec.map({ !isRetired($0) }) ?? true else {
                return
            }
            guard store.authorizationStatus(for: workoutType) == .sharingAuthorized else {
                throw CocoaError(.fileWriteNoPermission)
            }

            let workout = try HKWorkoutSession(healthStore: store, configuration: configuration)
            createdSession = workout
            let startDate = liveLift?.startedAt ?? Date()
            try persist(PersistedState(
                execution: liveLift?.execution,
                startedAt: startDate,
                saving: false,
                retiredExecutions: retiredExecutions
            ))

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
            try await workout.startMirroringToCompanionDevice()
            WKInterfaceDevice.current().play(.start)
            updateMetrics(from: builder)
        } catch {
            if let createdSession {
                createdSession.end()
                createdSession.associatedWorkoutBuilder().discardWorkout()
            }
            let exec = liveLift?.execution ?? requestedExec
            if generation == sessionGeneration {
                clearActiveState()
            }
            sendViaLink?(.healthUnavailable(execution: exec))
            onHealthUnavailable?(exec)
        }
    }

    func recover() async {
        await serialized { [self] in
            await self.recoverLocked()
        }
    }

    private func recoverLocked() async {
        loadRetiredIfNeeded()
        guard session == nil, FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            let saved = try JSONDecoder().decode(PersistedState.self, from: Data(contentsOf: url))
            if let savedRetired = saved.retiredExecutions {
                mergeRetired(savedRetired)
            }
            // Only an entry with startedAt != .distantPast represents an active workout (retired-only file has distantPast).
            guard saved.startedAt != .distantPast else { return }
            guard let workout = try await store.recoverActiveWorkoutSession(),
                  workout.workoutConfiguration.activityType == .traditionalStrengthTraining ||
                  workout.workoutConfiguration.activityType == .functionalStrengthTraining else {
                clearActivePersistencePreservingRetired()
                return
            }
            if saved.saving {
                workout.end()
                workout.associatedWorkoutBuilder().discardWorkout()
                if let exec = saved.execution { rememberRetired(exec) }
                clearActivePersistencePreservingRetired()
                return
            }
            sessionGeneration &+= 1
            persisted = saved
            session = workout
            active = true
            recordingHealth = true
            let builder = workout.associatedWorkoutBuilder()
            let metadata = builder.metadata
            if let exec = saved.execution,
               metadata[HKMetadataKeyExternalUUID] as? String == exec.uuidString,
               metadata[HKMetadataKeySyncIdentifier] as? String == StrengthWorkoutMetadataSeam(externalUUID: exec).syncIdentifier {
                attachedMetadataExecution = exec
            } else {
                attachedMetadataExecution = nil
            }
            workout.delegate = self
            builder.delegate = self
            if let exec = saved.execution, attachedMetadataExecution == nil {
                await attachMetadataIfNeeded(execution: exec, builder: builder)
            }
            try? await workout.startMirroringToCompanionDevice()
            updateMetrics(from: builder)
        } catch {
            // Preserve CompanionLift.json on transient recovery failure (e.g., locked Watch).
        }
    }

    func applySnapshot(_ lift: PhoneLiveLift) async {
        await serialized { [self] in
            await self.applySnapshotLocked(lift)
        }
    }

    private func applySnapshotLocked(_ lift: PhoneLiveLift) async {
        loadRetiredIfNeeded()
        guard !isRetired(lift.execution) else { return }
        // If an older session is open for a different lift execution, save it cleanly before accepting the new lift.
        if let openExec = attachedMetadataExecution ?? persisted?.execution,
           openExec != lift.execution,
           session != nil {
            await finishSessionLocked(execution: openExec, at: Date(), allowUnbound: false)
        }
        let previousRestUntil = liveLift?.restUntil
        liveLift = lift
        active = true
        commandInFlight = false
        debounceTask?.cancel()
        debounceTask = nil
        if hasRestOverride {
            if lift.execution != restOverrideExecution || lift.targetID != restOverrideTarget {
                clearRestOverride()
            } else if lift.restUntil == restOverrideDeadline && (pendingRestCommands <= 1 || lift.restUntil != previousRestUntil) {
                clearRestOverride()
            } else if lift.restUntil != previousRestUntil, pendingRestCommands > 0 {
                pendingRestCommands -= 1
                if pendingRestCommands == 0 {
                    clearRestOverride()
                }
            }
        }
        if let workout = session {
            await attachMetadataIfNeeded(execution: lift.execution, builder: workout.associatedWorkoutBuilder())
            sendMetrics()
        }
    }

    func applyOutcome(_ outcome: CompanionOutcome, activeLiveExecution: UUID? = nil) async {
        await serialized { [self] in
            self.loadRetiredIfNeeded()
            if self.isRetired(outcome.execution) { return }
            if outcome.discarded {
                self.discardFromPhoneLocked(
                    execution: outcome.execution,
                    endedAt: outcome.endedAt,
                    activeLiveExecution: activeLiveExecution
                )
            } else {
                await self.finishFromPhoneLocked(
                    execution: outcome.execution,
                    at: outcome.finishedAt ?? outcome.endedAt,
                    endedAt: outcome.endedAt,
                    activeLiveExecution: activeLiveExecution
                )
            }
        }
    }

    func finishFromPhone(execution: UUID?, at date: Date, endedAt: Date = Date(), activeLiveExecution: UUID? = nil) async {
        await serialized { [self] in
            await self.finishFromPhoneLocked(
                execution: execution,
                at: date,
                endedAt: endedAt,
                activeLiveExecution: activeLiveExecution
            )
        }
    }

    private func finishFromPhoneLocked(execution: UUID?, at date: Date, endedAt: Date, activeLiveExecution: UUID?) async {
        guard !finishing else { return }
        loadRetiredIfNeeded()
        if let execution, isRetired(execution) { return }
        let currentExec = liveLift?.execution ?? attachedMetadataExecution ?? persisted?.execution
        if let execution {
            if let currentExec, currentExec != execution {
                rememberRetired(execution)
                return
            }
            if currentExec == nil {
                // Never let a stale prior-lift completion kill a newly started unbound Watch session.
                if let activeLiveExecution, activeLiveExecution != execution {
                    rememberRetired(execution)
                    return
                }
                if let startedAt = persisted?.startedAt, endedAt < startedAt {
                    rememberRetired(execution)
                    return
                }
                guard session != nil else {
                    rememberRetired(execution)
                    return
                }
            }
        }
        await finishSessionLocked(execution: execution ?? currentExec, at: date, allowUnbound: false)
    }

    func discardFromPhone(
        execution: UUID?,
        endedAt: Date = Date(),
        activeLiveExecution: UUID? = nil,
        fromMirroredSession: Bool = false
    ) async {
        await serialized { [self] in
            self.discardFromPhoneLocked(
                execution: execution,
                endedAt: endedAt,
                activeLiveExecution: activeLiveExecution,
                fromMirroredSession: fromMirroredSession
            )
        }
    }

    private func discardFromPhoneLocked(
        execution: UUID?,
        endedAt: Date,
        activeLiveExecution: UUID?,
        fromMirroredSession: Bool = false
    ) {
        loadRetiredIfNeeded()
        let currentExec = liveLift?.execution ?? attachedMetadataExecution ?? persisted?.execution
        let allowMirroredOverride = fromMirroredSession && session != nil && (currentExec == nil || currentExec == execution)
        if !allowMirroredOverride, let execution, isRetired(execution) { return }
        if let execution {
            if let currentExec, currentExec != execution {
                rememberRetired(execution)
                return
            }
            if currentExec == nil {
                if let activeLiveExecution, activeLiveExecution != execution {
                    rememberRetired(execution)
                    return
                }
                // Skip endedAt < startedAt when phone is explicitly discarding the current live lift
                // or delivering directly over this active mirrored session (e.g., watchdog fallback + slow cold Watch start).
                if !fromMirroredSession && activeLiveExecution != execution,
                   let startedAt = persisted?.startedAt, endedAt < startedAt {
                    rememberRetired(execution)
                    return
                }
                if session == nil {
                    rememberRetired(execution)
                    return
                }
            }
        }
        if let exec = execution ?? currentExec { rememberRetired(exec) }
        discardSessionLocked()
    }

    func endLocallyOnWatch() async {
        await serialized { [self] in
            guard !self.finishing else { return }
            let exec = self.liveLift?.execution ?? self.attachedMetadataExecution ?? self.persisted?.execution
            if let exec { self.rememberRetired(exec) }
            await self.finishSessionLocked(execution: exec, at: Date(), allowUnbound: true)
            self.sendViaLink?(.watchEndedLocally(execution: exec))
            self.onEndedLocally?(exec)
        }
    }

    func logCurrentSet() {
        guard !commandInFlight, let lift = liveLift, let targetID = lift.targetID else { return }
        beginCommandDebounce()
        WKInterfaceDevice.current().play(.click)
        sendCommand(.logCurrentSet(execution: lift.execution, targetID: targetID, commandID: UUID()))
    }

    func logEditedSet(load: Double?, count: Int) {
        guard !commandInFlight, let lift = liveLift, let targetID = lift.targetID else { return }
        beginCommandDebounce()
        WKInterfaceDevice.current().play(.click)
        sendCommand(.logEditedSet(execution: lift.execution, targetID: targetID, load: load, count: count, commandID: UUID()))
    }

    func skipCurrentSet() {
        guard !commandInFlight, let lift = liveLift, let targetID = lift.targetID else { return }
        beginCommandDebounce()
        WKInterfaceDevice.current().play(.directionDown)
        sendCommand(.skipCurrentSet(execution: lift.execution, targetID: targetID, commandID: UUID()))
    }

    func endRest() {
        guard let lift = liveLift else { return }
        WKInterfaceDevice.current().play(.click)
        applyOptimisticRest(execution: lift.execution, targetID: lift.targetID, deadline: nil)
        sendCommand(.skipRest(execution: lift.execution, targetID: lift.targetID, commandID: UUID()))
    }

    func adjustRest(deltaSeconds: Int) {
        guard let lift = liveLift, let current = effectiveRestUntil else { return }
        let now = Date()
        let next = current.addingTimeInterval(Double(deltaSeconds))
        let resolved: Date? = next <= now ? nil : min(next, now.addingTimeInterval(3600))
        applyOptimisticRest(execution: lift.execution, targetID: lift.targetID, deadline: resolved)
        sendCommand(.adjustRest(execution: lift.execution, targetID: lift.targetID, deltaSeconds: deltaSeconds, commandID: UUID()))
    }

    private func applyOptimisticRest(execution: UUID, targetID: LiftSetID?, deadline: Date?) {
        restOverrideExecution = execution
        restOverrideTarget = targetID
        restOverrideDeadline = deadline
        hasRestOverride = true
        pendingRestCommands += 1
        restOverrideTask?.cancel()
        restOverrideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3.0))
            if !Task.isCancelled { self?.clearRestOverride() }
        }
    }

    private func clearRestOverride() {
        restOverrideTask?.cancel()
        restOverrideTask = nil
        pendingRestCommands = 0
        restOverrideExecution = nil
        restOverrideTarget = nil
        restOverrideDeadline = nil
        hasRestOverride = false
    }

    private func beginCommandDebounce() {
        commandInFlight = true
        debounceTask?.cancel()
        debounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { self?.commandInFlight = false }
        }
    }

    private func sendCommand(_ packet: LiftMirrorPacket) {
        let previous = commandSendTask
        commandSendTask = Task { @MainActor [weak self] in
            await previous?.value
            guard let self else { return }
            if let session = self.session, let data = try? JSONEncoder().encode(packet), data.count < 16_384 {
                do {
                    try await session.sendToRemoteWorkoutSession(data: data)
                } catch {
                    self.sendViaLink?(packet)
                }
            } else {
                self.sendViaLink?(packet)
            }
        }
    }

    @discardableResult
    private func attachMetadataIfNeeded(execution: UUID, builder: HKLiveWorkoutBuilder) async -> Bool {
        if attachedMetadataExecution == execution { return true }
        do {
            try await builder.addMetadata(StrengthWorkoutMetadataSeam(externalUUID: execution).healthKitMetadataDictionary())
            attachedMetadataExecution = execution
            if var state = persisted {
                state.execution = execution
                state.retiredExecutions = retiredExecutions
                try? persist(state)
            }
            return true
        } catch {
            return false
        }
    }

    private func finishSessionLocked(execution: UUID?, at date: Date, allowUnbound: Bool) async {
        finishing = true
        defer { finishing = false }
        let myGeneration = sessionGeneration
        if let execution { rememberRetired(execution) }
        guard let workout = session else {
            if sessionGeneration == myGeneration { clearActiveState() }
            return
        }
        let builder = workout.associatedWorkoutBuilder()
        var metadataAttached = false
        if let execution {
            metadataAttached = await attachMetadataIfNeeded(execution: execution, builder: builder)
        }
        // Preserve 1:1 Apple Health identity invariant: never finish an unlinked phone-initiated session
        // unless the user explicitly ended locally on Watch without an execution ID.
        if !metadataAttached && !allowUnbound {
            session = nil
            workout.end()
            builder.discardWorkout()
            message = "Workout wasn’t linked to iPhone, so Watch discarded the duplicate recording. Your sets are saved on iPhone."
            if sessionGeneration == myGeneration { clearActiveState() }
            return
        }
        if var state = persisted {
            state.saving = true
            state.retiredExecutions = retiredExecutions
            try? persist(state)
        }
        session = nil
        workout.end()
        do {
            let safeEnd = max(date, persisted?.startedAt ?? date)
            try await builder.endCollection(at: safeEnd)
            guard try await builder.finishWorkout() != nil else { throw CocoaError(.fileWriteUnknown) }
            WKInterfaceDevice.current().play(.success)
        } catch {
            message = "Check Apple Health. Ballast won’t save this workout twice."
        }
        if sessionGeneration == myGeneration { clearActiveState() }
    }

    private func discardSessionLocked() {
        sessionGeneration &+= 1
        if let workout = session {
            session = nil
            workout.end()
            workout.associatedWorkoutBuilder().discardWorkout()
        }
        clearActiveState()
    }

    private func clearActiveState() {
        debounceTask?.cancel()
        debounceTask = nil
        clearRestOverride()
        commandInFlight = false
        session = nil
        attachedMetadataExecution = nil
        persisted = nil
        active = false
        recordingHealth = false
        liveLift = nil
        bpm = nil
        activeKcal = nil
        clearActivePersistencePreservingRetired()
    }

    private func loadRetiredIfNeeded() {
        guard retiredExecutions.isEmpty,
              FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode(PersistedState.self, from: data),
              let savedRetired = saved.retiredExecutions else { return }
        mergeRetired(savedRetired)
    }

    private func rememberRetired(_ id: UUID) {
        if !retiredExecutions.contains(id) {
            retiredExecutions.append(id)
            if retiredExecutions.count > 64 {
                retiredExecutions = Array(retiredExecutions.suffix(64))
            }
        }
    }

    private func mergeRetired(_ incoming: [UUID]) {
        for id in incoming { rememberRetired(id) }
    }

    private func persist(_ state: PersistedState) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(state).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        persisted = state
    }

    private func clearActivePersistencePreservingRetired() {
        if retiredExecutions.isEmpty {
            try? FileManager.default.removeItem(at: url)
        } else {
            let tombstone = PersistedState(execution: nil, startedAt: .distantPast, saving: false, retiredExecutions: retiredExecutions)
            try? persist(tombstone)
            persisted = nil
        }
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
        let packets = data.compactMap { chunk -> LiftMirrorPacket? in
            guard chunk.count < 16_384 else { return nil }
            return try? JSONDecoder().decode(LiftMirrorPacket.self, from: chunk)
        }
        guard !packets.isEmpty else { return }
        Task { @MainActor in
            for packet in packets {
                switch packet {
                case .snapshot(let lift):
                    await self.applySnapshot(lift)
                case .finish(let exec, let end):
                    await self.finishFromPhone(execution: exec, at: end, endedAt: end)
                case .discard(let exec):
                    await self.discardFromPhone(execution: exec, fromMirroredSession: true)
                default:
                    break
                }
            }
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
                                    from fromState: HKWorkoutSessionState, date: Date) {
        Task { @MainActor in
            guard self.session === workoutSession else { return }
            if toState == .ended && !self.finishing {
                self.clearActiveState()
            }
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: any Error) {
        Task { @MainActor in
            guard self.session === workoutSession else { return }
            self.recordingHealth = false
            self.session = nil
            self.clearActivePersistencePreservingRetired()
        }
    }
}

struct WatchCompanionLiftView: View {
    let companion: WatchCompanionLift
    @State private var showMenu = false
    @State private var confirmEndFromPlaceholder = false
    @State private var confirmEndFromMenu = false
    @State private var restEndedAt: Date?

    var body: some View {
        Group {
            if let lift = companion.liveLift {
                if let deadline = companion.effectiveRestUntil, deadline != restEndedAt, deadline > .now {
                    RestCountdownDial(
                        deadline: deadline,
                        totalDuration: lift.restDurationSeconds ?? max(60, deadline.timeIntervalSinceNow),
                        bpm: companion.bpm,
                        nextPreview: lift.nextSetPreview ?? lift.setDetail,
                        onSkip: { companion.endRest() },
                        onAdjust: { delta in companion.adjustRest(deltaSeconds: delta) }
                    )
                    .task(id: deadline) {
                        let delay = max(0, deadline.timeIntervalSinceNow)
                        try? await Task.sleep(for: .seconds(delay))
                        if !Task.isCancelled {
                            restEndedAt = deadline
                            WKInterfaceDevice.current().play(.notification)
                        }
                    }
                } else if let exercise = lift.exerciseName, let targetID = lift.targetID {
                    let targetKey = "\(lift.execution.uuidString)|\(targetID.storageKey)|\(exercise)|\(lift.unit ?? "kg")|\(lift.isLoaded ?? true)|\(lift.isTimed ?? false)|\(lift.load ?? -1)|\(lift.count ?? -1)"
                    WatchActiveLiftEditor(
                        targetKey: targetKey,
                        startedAt: lift.startedAt,
                        bpm: companion.bpm,
                        exerciseName: exercise,
                        setLabel: lift.setLabel ?? "Set \(lift.loggedSets + 1)",
                        setKind: lift.setKind ?? .normal,
                        exerciseSetIndex: lift.exerciseSetIndex ?? (lift.loggedSets + 1),
                        exerciseSetTotal: lift.exerciseSetTotal ?? max(1, lift.totalSets),
                        initialLoad: lift.load,
                        unit: lift.unit ?? "kg",
                        initialCount: max(1, lift.count ?? 8),
                        isTimed: lift.isTimed == true,
                        isLoaded: lift.isLoaded ?? true,
                        isBarbell: lift.isBarbell == true,
                        disabled: companion.commandInFlight,
                        onLog: { load, count, edited in
                            if edited {
                                companion.logEditedSet(load: load, count: count)
                            } else {
                                companion.logCurrentSet()
                            }
                        },
                        onMore: { showMenu = true }
                    )
                } else {
                    finishedPlaceholder(lift: lift)
                }
            } else {
                ZStack {
                    Color.black.ignoresSafeArea()
                    VStack(spacing: 8) {
                        ProgressView()
                        Text("Syncing lift from iPhone…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        if companion.recordingHealth {
                            Button("End on Watch", role: .destructive) {
                                confirmEndFromPlaceholder = true
                            }
                            .font(.caption2)
                            .padding(.top, 6)
                        }
                    }
                    .padding()
                }
                .confirmationDialog("Finish Watch recording?", isPresented: $confirmEndFromPlaceholder) {
                    Button("Finish Workout", role: .destructive) {
                        Task { await companion.endLocallyOnWatch() }
                    }
                }
            }
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showMenu) {
            companionMenuSheet
        }
    }

    private func finishedPlaceholder(lift: PhoneLiveLift) -> some View {
        ZStack {
            WatchAmbientBackground(tint: .mint)
            ScrollView {
                VStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.mint)
                    Text(lift.totalSets == 0 ? "Add an exercise on iPhone" : "All sets logged")
                        .font(.headline)
                        .multilineTextAlignment(.center)
                    Text("Finish your lift on iPhone.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        Text("\(lift.loggedSets)/\(lift.totalSets) sets")
                        if let kcal = companion.activeKcal, kcal >= 1 {
                            Text("·")
                            Text("\(Int(kcal.rounded())) kcal")
                        }
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    if companion.recordingHealth {
                        Button("End on Watch", role: .destructive) {
                            confirmEndFromPlaceholder = true
                        }
                        .font(.caption2)
                        .padding(.top, 4)
                    }
                }
                .padding()
            }
        }
        .confirmationDialog("Finish Watch recording?", isPresented: $confirmEndFromPlaceholder) {
            Button("Finish Workout", role: .destructive) {
                Task { await companion.endLocallyOnWatch() }
            }
        }
    }

    private var companionMenuSheet: some View {
        List {
            if let lift = companion.liveLift {
                Section {
                    HStack {
                        Text("Progress")
                        Spacer()
                        Text("\(lift.loggedSets)/\(lift.totalSets) sets")
                            .foregroundStyle(.secondary)
                    }
                    .font(.caption)
                    if let kcal = companion.activeKcal, kcal >= 1 {
                        HStack {
                            Text("Active Energy")
                            Spacer()
                            Text("\(Int(kcal.rounded())) kcal")
                                .foregroundStyle(.secondary)
                        }
                        .font(.caption)
                    }
                }

                if lift.targetID != nil {
                    Button {
                        showMenu = false
                        companion.skipCurrentSet()
                    } label: {
                        Label("Skip Set", systemImage: "forward.end")
                    }
                    .disabled(companion.commandInFlight)
                }
            }

            if companion.recordingHealth {
                Button(role: .destructive) {
                    confirmEndFromMenu = true
                } label: {
                    Label("End on Watch", systemImage: "xmark.circle")
                }
            }
        }
        .confirmationDialog("Finish Watch recording?", isPresented: $confirmEndFromMenu) {
            Button("Finish Workout", role: .destructive) {
                showMenu = false
                Task { await companion.endLocallyOnWatch() }
            }
        }
    }
}
