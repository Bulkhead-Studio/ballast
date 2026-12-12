// WatchState — Local recovery and acknowledged delivery, independent of phone reachability.
// INVARIANT: Save each action before showing it or publishing it to the paired iPhone.
// WHY: Losing a connection never revokes a reservation or creates a second Health writer.

import SwiftUI
import BulkheadHealth

@MainActor @Observable
final class WatchState {
    private enum HealthState: String, Codable { case off, active, saving, saved, interrupted }
    private struct Snapshot: Codable {
        var journal = WatchJournal()
        var health = HealthState.off
    }
    private var state = Snapshot()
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
            ready = true
            link.activate { [weak self] data in self?.receive(data) }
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

    private func receive(_ data: Data?) {
        guard !busy else { return }
        do {
            if let data, let reply = try? JSONDecoder().decode(PhoneReport.self, from: data) {
                var next = state
                if let id = reply.released, id == journal.offer?.execution, journal.complete {
                    try next.journal.release(id)
                    next.health = .off
                }
                if let offer = reply.offer, offer.watchID == journal.watchID,
                   offer.execution != next.journal.offer?.execution || offer.acknowledged > (next.journal.offer?.acknowledged ?? 0) {
                    try next.journal.accept(offer)
                }
                try save(next)
            }
            publish()
        } catch { problem = "Your lift is still here. Open Ballast on iPhone and retry sync." }
    }

    private func publish() {
        do {
            try link.publish(WatchReport(device: journal.watchID, active: journal.offer?.execution, batch: journal.pending))
        } catch { problem = "Saved here. Reconnect to iPhone to sync." }
    }

    func start(health: Bool) async {
        guard !busy, !journal.started else { return }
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
