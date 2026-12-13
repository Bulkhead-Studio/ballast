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
    }
    private var state = Snapshot()
    let run = RunRecorder()
    let companion = WatchCompanionLift()
    private var lastPhoneLiveLift: PhoneLiveLift?
    var running: Bool { state.running == true }
    var strength: Bool { state.strength != false }
    var runs: [WatchRunPlan] {
        (state.runs ?? []).filter { $0.isCurrent() && !run.alreadyRecorded($0.id) }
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
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                state = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: url))
            } else {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try save(state)
            }
            workout.interrupted = { [weak self] in self?.interrupted() }
            if state.health == .active, let log = journal.log {
                do { try await workout.recover(for: log.id) }
                catch { interrupted() }
            } else if state.health == .saving {
                if let log = journal.log { try? await workout.recover(for: log.id); workout.discard() }
                interrupted()
            }
            if !recordingHealth {
                await companion.recover()
                if !companion.active { await run.recover() }
            }
            companion.sendViaLink = { [weak self] packet in
                self?.link.sendPacket(packet)
            }
            ready = true
            link.activate(
                { [weak self] data in self?.receive(data) },
                livePacket: { [weak self] packet in self?.receiveLivePacket(packet) }
            )
        } catch { problem = "Couldn’t read the saved lift. Unlock your Watch and retry." }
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
        if configuration.activityType == .running {
            await startRun(plan: runs.first, includeRoute: configuration.locationType != .indoor)
            return
        }
        guard !run.active, !journal.started || journal.complete else { return }
        await companion.startFromPhone(configuration: configuration, currentSnapshot: lastPhoneLiveLift)
    }

    private func receiveLivePacket(_ packet: LiftMirrorPacket) {
        switch packet {
        case .snapshot(let lift):
            lastPhoneLiveLift = lift
            Task { await companion.applySnapshot(lift) }
        case .finish(let exec, let end):
            if lastPhoneLiveLift?.execution == exec { lastPhoneLiveLift = nil }
            Task { await companion.finishFromPhone(execution: exec, at: end) }
        case .discard(let exec):
            if lastPhoneLiveLift?.execution == exec { lastPhoneLiveLift = nil }
            companion.discardFromPhone(execution: exec)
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
                if let id = reply.released, id == journal.offer?.execution, journal.complete {
                    try next.journal.release(id)
                    next.health = .off
                }
                if let offer = reply.offer, offer.watchID == journal.watchID,
                   offer.execution != next.journal.offer?.execution || offer.acknowledged > (next.journal.offer?.acknowledged ?? 0) {
                    try next.journal.accept(offer)
                }
                try save(next)

                if let discarded = reply.discardedCompanion {
                    if lastPhoneLiveLift?.execution == discarded { lastPhoneLiveLift = nil }
                    companion.discardFromPhone(execution: discarded)
                } else if let ended = reply.endedCompanion {
                    if lastPhoneLiveLift?.execution == ended { lastPhoneLiveLift = nil }
                    Task { await companion.finishFromPhone(execution: ended, at: reply.endedCompanionAt ?? Date()) }
                }
                if let live = reply.liveLift {
                    lastPhoneLiveLift = live
                    if companion.active || !journal.started {
                        Task { await companion.applySnapshot(live) }
                    }
                }
            }
            publish()
        } catch { problem = "Your lift is still here. Open Ballast on iPhone and retry sync." }
    }

    private func publish() {
        do {
            try link.publish(WatchReport(device: journal.watchID, active: journal.offer?.execution, batch: journal.pending))
        } catch { problem = "Saved here. Reconnect to iPhone to sync." }
    }

    func startRun(plan: WatchRunPlan?, includeRoute: Bool) async {
        guard ready, running, !busy, !run.active, !journal.started || journal.complete else { return }
        if let plan, !runs.contains(plan) { problem = "This run changed. Choose it again."; return }
        busy = true
        defer { busy = false; link.refresh() }
        await run.start(plan: plan, includeRoute: includeRoute)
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
