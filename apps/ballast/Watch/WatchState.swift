// WatchState — Local recovery and acknowledged delivery, independent of phone reachability.
// INVARIANT: Save each action before showing it or publishing it to the paired iPhone.
// WHY: Losing a connection never revokes a reservation or creates a second Health writer.

import SwiftUI
import HealthKit
import BulkheadHealth

@MainActor @Observable
final class WatchState {
    private enum HealthState: String, Codable { case off, active, saving, saved, interrupted }
    private struct Snapshot: Codable {
        var journal = WatchJournal()
        var health = HealthState.off
        var running: Bool?
        var strength: Bool?
        var runs: [WatchRunPlan]?
        var maxHeartRateBPM: Double?
        var restingHeartRateBPM: Double?
    }
    private var state = Snapshot()
    let run = RunRecorder()
    let companion = WatchCompanionLift()
    private var lastPhoneLiveLift: PhoneLiveLift?
    private var lastCardioLaunch: WatchCardioLaunch?
    private var consumedCardioLaunchIDs: [UUID] = []
    private var cardioLaunchWaiters: [(id: UUID, activity: HKWorkoutActivityType, continuation: CheckedContinuation<Void, Never>)] = []
    private var cardioLaunchTimeouts: [UUID: Task<Void, Never>] = [:]
    private var unavailableCompanionExec: UUID?
    private var localEndedCompanionExec: UUID?
    private var activationTask: Task<Void, Never>?

    var running: Bool { state.running != false }
    var strength: Bool { state.strength != false }
    var maxHeartRateBPM: Double { state.maxHeartRateBPM ?? 190.0 }
    var restingHeartRateBPM: Double? { state.restingHeartRateBPM }
    var runs: [WatchRunPlan] {
        (state.runs ?? []).filter { $0.isCurrent() && !run.alreadyRecorded($0.id) }
    }
    var upcomingPlans: [WatchRunPlan] {
        (state.runs ?? []).filter { !$0.isCurrent() && !run.alreadyRecorded($0.id) && ($0.dayOffset() ?? -1) > 0 }
    }
    private let link = LiftLink()
    private let workout = WatchWorkout()
    private let url = URL.applicationSupportDirectory.appending(path: "Lift.json")
    private(set) var busy = false
    private(set) var ready = false
    var problem: String?
    var journal: WatchJournal { state.journal }
    var recordingHealth: Bool { state.health == .active }

    func activate() async {
        if ready { link.refresh(); return }
        if let existing = activationTask {
            await existing.value
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            self.busy = true
            defer { self.busy = false; self.activationTask = nil }
            do {
                if FileManager.default.fileExists(atPath: self.url.path) {
                    self.state = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: self.url))
                } else {
                    try FileManager.default.createDirectory(at: self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try self.save(self.state)
                }
                self.workout.interrupted = { [weak self] in self?.interrupted() }
                if self.state.health == .active, let log = self.journal.log {
                    do { try await self.workout.recover(for: log.id) }
                    catch { self.interrupted() }
                } else if self.state.health == .saving {
                    if let log = self.journal.log { try? await self.workout.recover(for: log.id); self.workout.discard() }
                    self.interrupted()
                }
                if !self.recordingHealth {
                    self.run.configureHeartRateZones(
                        maxHeartRateBPM: self.maxHeartRateBPM,
                        restingHeartRateBPM: self.restingHeartRateBPM
                    )
                    await self.companion.recover()
                    if !self.companion.active { await self.run.recover() }
                }
                self.companion.sendViaLink = { [weak self] packet in
                    self?.link.sendPacket(packet)
                }
                self.companion.onHealthUnavailable = { [weak self] exec in
                    self?.unavailableCompanionExec = exec
                    self?.publish()
                }
                self.companion.onEndedLocally = { [weak self] exec in
                    self?.localEndedCompanionExec = exec
                    self?.publish()
                }
                self.ready = true
                self.link.activate(
                    { [weak self] data in self?.receive(data) },
                    livePacket: { [weak self] packet in self?.receiveLivePacket(packet) }
                )
            } catch {
                self.problem = "Couldn’t read the saved lift. Unlock your Watch and retry."
            }
        }
        activationTask = task
        await task.value
    }

    private func save(_ next: Snapshot) throws {
        try JSONEncoder().encode(next).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        state = next
    }

    private func interrupted() {
        var next = state
        next.health = .interrupted
        try? save(next)
        problem = "Check Apple Health. Ballast won’t save this workout again. Set logging is still available."
    }

    func handlePhoneLaunchedWorkout(_ configuration: HKWorkoutConfiguration) async {
        await activate()
        await link.awaitActivation(timeoutSeconds: 1.5)
        link.refresh()
        switch configuration.activityType {
        case .traditionalStrengthTraining, .functionalStrengthTraining:
            guard !run.active, !journal.started || journal.complete else {
                let exec = lastPhoneLiveLift?.execution
                unavailableCompanionExec = exec
                link.sendPacket(.healthUnavailable(execution: exec))
                publish()
                return
            }
            unavailableCompanionExec = nil
            localEndedCompanionExec = nil
            await companion.startFromPhone(configuration: configuration, currentSnapshot: lastPhoneLiveLift)
        case .running, .cycling, .walking, .swimming:
            guard !companion.active, !run.active, !journal.started || journal.complete else { return }
            let routeOptIn = UserDefaults.standard.bool(forKey: "run.route")
            let includeRoute = routeOptIn && configuration.locationType == .outdoor && configuration.activityType != .swimming
            if !hasMatchingCardioLaunch(for: configuration.activityType) {
                await awaitCardioLaunch(for: configuration.activityType, timeoutSeconds: 1.2)
            }
            let matchedPlan = consumeMatchingCardioLaunch(for: configuration.activityType)
            await startCardio(
                plan: matchedPlan,
                includeRoute: includeRoute,
                activityType: configuration.activityType,
                locationType: configuration.locationType,
                fromPhone: true
            )
        default:
            break
        }
    }

    private func hasMatchingCardioLaunch(for activityType: HKWorkoutActivityType) -> Bool {
        guard let launch = lastCardioLaunch,
              !consumedCardioLaunchIDs.contains(launch.id),
              abs(launch.createdAt.timeIntervalSinceNow) <= 120,
              Self.matchesActivity(launch.activity, activityType) else { return false }
        return true
    }

    private func consumeMatchingCardioLaunch(for activityType: HKWorkoutActivityType) -> WatchRunPlan? {
        guard hasMatchingCardioLaunch(for: activityType), let launch = lastCardioLaunch else { return nil }
        consumedCardioLaunchIDs.append(launch.id)
        if consumedCardioLaunchIDs.count > 32 {
            consumedCardioLaunchIDs = Array(consumedCardioLaunchIDs.suffix(32))
        }
        lastCardioLaunch = nil
        guard let slotID = launch.plannedSlotID else { return nil }
        return launch.plan ?? (state.runs ?? []).first(where: { $0.id == slotID })
    }

    private func awaitCardioLaunch(for activityType: HKWorkoutActivityType, timeoutSeconds: Double) async {
        guard !hasMatchingCardioLaunch(for: activityType) else { return }
        let token = UUID()
        await withCheckedContinuation { continuation in
            cardioLaunchWaiters.append((token, activityType, continuation))
            cardioLaunchTimeouts[token] = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                guard !Task.isCancelled else { return }
                self?.resumeCardioLaunchWaiter(id: token)
            }
        }
    }

    private func resumeCardioLaunchWaiter(id: UUID) {
        cardioLaunchTimeouts.removeValue(forKey: id)?.cancel()
        if let idx = cardioLaunchWaiters.firstIndex(where: { $0.id == id }) {
            let waiter = cardioLaunchWaiters.remove(at: idx)
            waiter.continuation.resume()
        }
    }

    private func acceptCardioLaunch(_ launch: WatchCardioLaunch) {
        guard !consumedCardioLaunchIDs.contains(launch.id),
              abs(launch.createdAt.timeIntervalSinceNow) <= 120 else { return }
        if let existing = lastCardioLaunch, launch.createdAt < existing.createdAt { return }
        lastCardioLaunch = launch
        notifyCardioLaunchArrived(launch)
    }

    private func notifyCardioLaunchArrived(_ launch: WatchCardioLaunch) {
        let matching = cardioLaunchWaiters.filter { Self.matchesActivity(launch.activity, $0.activity) }.map(\.id)
        for id in matching { resumeCardioLaunchWaiter(id: id) }
    }

    private static func matchesActivity(_ name: String, _ type: HKWorkoutActivityType) -> Bool {
        switch (name.lowercased(), type) {
        case ("running", .running), ("trail_running", .running), ("track_running", .running): true
        case ("cycling", .cycling), ("indoor_cycling", .cycling): true
        case ("walking", .walking): true
        case ("swimming", .swimming), ("pool_swimming", .swimming), ("open_water_swimming", .swimming): true
        default: false
        }
    }

    private func receiveLivePacket(_ packet: LiftMirrorPacket) {
        switch packet {
        case .snapshot(let lift):
            guard !run.active, !journal.started || journal.complete else { return }
            guard !companion.isRetired(lift.execution) else { return }
            lastPhoneLiveLift = lift
            Task { await companion.applySnapshot(lift) }
        case .finish(let exec, let end):
            if let exec, lastPhoneLiveLift?.execution == exec { lastPhoneLiveLift = nil }
            Task { await companion.finishFromPhone(execution: exec, at: end) }
        case .discard(let exec):
            if let exec, lastPhoneLiveLift?.execution == exec { lastPhoneLiveLift = nil }
            Task { await companion.discardFromPhone(execution: exec) }
        case .cardioLaunch(let launch):
            acceptCardioLaunch(launch)
        default:
            break
        }
    }

    private func receive(_ data: Data?) {
        guard !busy else { return }
        do {
            if let data, let reply = try? JSONDecoder().decode(PhoneReport.self, from: data) {
                var next = state
                next.running = reply.running
                next.strength = reply.strength
                next.runs = reply.running == true ? reply.runs : nil
                if let maxHR = reply.maxHeartRateBPM { next.maxHeartRateBPM = maxHR }
                if let restHR = reply.restingHeartRateBPM { next.restingHeartRateBPM = restHR }
                run.configureHeartRateZones(
                    maxHeartRateBPM: next.maxHeartRateBPM ?? 190.0,
                    restingHeartRateBPM: next.restingHeartRateBPM
                )
                if let id = reply.released, id == journal.offer?.execution, journal.complete {
                    try next.journal.release(id)
                    next.health = .off
                }
                if let offer = reply.offer, offer.watchID == journal.watchID,
                   offer.execution != next.journal.offer?.execution || offer.acknowledged > (next.journal.offer?.acknowledged ?? 0) {
                    try next.journal.accept(offer)
                }
                try save(next)

                let outcomes = reply.endedCompanions ?? []
                let incomingLive = reply.liveLift
                if let launch = reply.cardioLaunch {
                    acceptCardioLaunch(launch)
                }
                if !outcomes.isEmpty || incomingLive != nil {
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        for outcome in outcomes {
                            if self.lastPhoneLiveLift?.execution == outcome.execution { self.lastPhoneLiveLift = nil }
                            await self.companion.applyOutcome(outcome, activeLiveExecution: incomingLive?.execution)
                        }
                        if let live = incomingLive {
                            self.lastPhoneLiveLift = live
                            if !self.run.active && (!self.journal.started || self.journal.complete) && !self.companion.isRetired(live.execution) {
                                await self.companion.applySnapshot(live)
                            }
                        }
                    }
                }
            }
            publish()
        } catch { problem = "Your lift is still here. Open Ballast on iPhone and retry sync." }
    }

    private func publish() {
        do {
            try link.publish(WatchReport(
                device: journal.watchID,
                active: journal.offer?.execution,
                batch: journal.pending,
                companionUnavailable: unavailableCompanionExec,
                watchEndedLocally: localEndedCompanionExec
            ))
        } catch { problem = "Saved here. Reconnect to iPhone to sync." }
    }

    func startRun(plan: WatchRunPlan?, includeRoute: Bool) async {
        guard ready, running, !busy, !companion.active, !run.active, !journal.started || journal.complete else { return }
        if let plan {
            let known = (state.runs ?? []).contains(plan)
            guard known else { problem = "This workout changed. Choose it again."; return }
            let hkType = Self.workoutActivityType(for: plan.resolvedActivity)
            let location: HKWorkoutSessionLocationType = plan.isIndoor ? .indoor : .outdoor
            await startCardio(plan: plan, includeRoute: includeRoute, activityType: hkType, locationType: location)
            return
        }
        await startCardio(plan: nil, includeRoute: includeRoute, activityType: .running, locationType: .outdoor)
    }

    func startCardio(
        plan: WatchRunPlan?,
        includeRoute: Bool,
        activityType: HKWorkoutActivityType,
        locationType: HKWorkoutSessionLocationType,
        fromPhone: Bool = false
    ) async {
        guard ready, (running || fromPhone), !busy, !companion.active, !run.active, !journal.started || journal.complete else { return }
        busy = true
        defer { busy = false; link.refresh() }
        run.configureHeartRateZones(maxHeartRateBPM: maxHeartRateBPM, restingHeartRateBPM: restingHeartRateBPM)
        await run.start(plan: plan, includeRoute: includeRoute, activityType: activityType, locationType: locationType)
    }

    static func workoutActivityType(for activity: String) -> HKWorkoutActivityType {
        switch activity.lowercased() {
        case "cycling": .cycling
        case "walking": .walking
        case "swimming": .swimming
        default: .running
        }
    }

    func start(health: Bool) async {
        guard !busy, strength, !run.active, !journal.started else { return }
        busy = true
        defer { busy = false; link.refresh() }
        do {
            if health { try await workout.authorize() }
            var next = state
            try next.journal.record(.start)
            next.health = health ? .active : .off
            try save(next)
            if health, let log = journal.log {
                do { try await workout.start(log) }
                catch { workout.discard(); interrupted() }
            }
            publish()
        } catch { problem = "Couldn’t start. Check Health access or choose Sets Only." }
    }

    func commit(_ action: LiftAction) {
        guard ready, !busy else { return }
        do {
            var next = state
            try next.journal.record(action)
            if next.journal.complete && recordingHealth { next.health = .saving }
            try save(next)
            if journal.complete && state.health == .saving {
                busy = true
                Task {
                    defer { busy = false; publish(); link.refresh() }
                    do {
                        if let end = journal.log?.finishedAt { try await workout.finish(at: end) }
                        else { workout.discard() }
                        var saved = state
                        saved.health = journal.discarded ? .off : .saved
                        try save(saved)
                    } catch { interrupted() }
                }
            } else { publish() }
        } catch { problem = error.localizedDescription }
    }
}
