// WatchLift — A reservation gives exactly one Watch installation authority to record.
// INVARIANT: Replay advances a contiguous prefix. Never reconstruct actuals from an offer.
// WHY: A lost reply or delayed delivery must not log another set or start another recorder.

import Foundation
import CryptoKit

public struct WatchOffer: Codable, Sendable {
    public let watchID: UUID
    public let sessionID: UUID
    public let execution: UUID
    public let title: String
    public let plan: [StrengthExercise]
    public let library: StrengthLibrary
    public let acknowledged: Int
    public let reservedAt: Date

    public init?(_ entry: TrainingEntry, library: StrengthLibrary) {
        guard let log = entry.lift, let id = log.watchID else { return nil }
        watchID = id
        sessionID = entry.id
        execution = log.id
        title = entry.slot.title
        reservedAt = log.startedAt
        plan = log.plan
        acknowledged = log.watchCount ?? 0
        var scoped = StrengthLibrary()
        scoped.custom = library.custom.filter { variant in log.plan.contains { $0.variantID == variant.id } }
        scoped.stations = library.stations.filter { station in log.plan.contains { $0.stationID == station.id } }
        self.library = scoped
    }

    public func encoded() throws -> Data {
        let data = try JSONEncoder().encode(self)
        guard data.count <= 50_000 else {
            throw TrainingError.invalid("watch", "This session is too large for Watch. Start it on iPhone.")
        }
        return data
    }
}

public struct WatchBatch: Codable, Equatable, Sendable {
    let watchID: UUID
    public let execution: UUID
    let sessionID: UUID
    let first: Int
    let events: [Event]
    public var isCancellation: Bool { events.last?.action == .discardEmpty }

    struct Event: Codable, Equatable, Sendable {
        let id: UUID
        let at: Date
        let action: LiftAction

        func digest(position: Int) throws -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            return "\(position)." + Data(SHA256.hash(data: try encoder.encode(self))).base64EncodedString()
        }
    }
}

private let staleWatch = TrainingError.conflict("watch", "Check the active lift and reconnect the original Apple Watch.")

extension LiftRecord {
    fileprivate mutating func replay(_ event: WatchBatch.Event, position: Int, sessionID: UUID,
                                     library: StrengthLibrary) throws -> Bool {
        let digest = try event.digest(position: position)
        if position < (watchCount ?? 0) {
            guard receipts[event.id.uuidString] == digest else { throw staleWatch }
            return false
        }
        guard owner == .watch, position == (watchCount ?? 0), receipts[event.id.uuidString] == nil,
              event.id != id, finishedAt == nil else { throw staleWatch }
        switch event.action {
        case .start:
            guard position == 0 else { throw staleWatch }
            startedAt = event.at
        case .discardEmpty:
            guard !rows.contains(where: { $0.performance != nil }) else { throw staleWatch }
            return true
        case .recordSet, .skipSet, .restoreSkip, .correct, .undo, .finish, .endRest, .adjustRest:
            guard position > 0 else { throw staleWatch }
            let op = LiftOperation(id: event.id, sessionID: sessionID, revision: position, action: event.action)
            try apply(op, library: library, now: event.at, actor: .watch)
        default: throw staleWatch
        }
        receipts[event.id.uuidString] = digest
        watchCount = position + 1
        return false
    }
}

extension TrainingCalendar {
    mutating func receive(_ batch: WatchBatch) throws {
        guard let index = entries.firstIndex(where: { $0.id == batch.sessionID }),
              var log = entries[index].lift, log.id == batch.execution, log.watchID == batch.watchID,
              (1...12).contains(batch.events.count), (0...50_000).contains(batch.first) else { throw staleWatch }
        var discarded = false
        for (offset, event) in batch.events.enumerated() {
            guard !discarded else { throw staleWatch }
            discarded = try log.replay(event, position: batch.first + offset, sessionID: batch.sessionID, library: strengthLibrary)
        }
        guard discarded || log != entries[index].lift else { return }
        entries[index].lift = discarded ? nil : log
        if log.finishedAt != nil { entries[index].status = .completed }
        revision += 1
        undo = nil
    }
}

// Persist this value atomically on Watch before publishing either a new set or an acknowledgement.
public struct WatchJournal: Codable, Sendable {
    public let watchID: UUID
    public private(set) var offer: WatchOffer?
    public private(set) var log: LiftRecord?
    public private(set) var discarded = false
    private var retired = Set<UUID>()
    private var events: [WatchBatch.Event] = []
    private var first = 0

    public init(watchID: UUID = UUID()) { self.watchID = watchID }
    public var started: Bool { (log?.watchCount ?? 0) > 0 }
    public var complete: Bool { discarded || log?.finishedAt != nil }
    public var pending: WatchBatch? {
        guard let offer, !events.isEmpty else { return nil }
        return WatchBatch(watchID: watchID, execution: offer.execution, sessionID: offer.sessionID,
                          first: first, events: Array(events.prefix(12)))
    }

    public mutating func accept(_ incoming: WatchOffer) throws {
        guard incoming.watchID == watchID, !retired.contains(incoming.execution) else { throw staleWatch }
        if offer?.execution == incoming.execution {
            guard incoming.acknowledged >= first, incoming.acknowledged <= first + events.count else { throw staleWatch }
            events.removeFirst(incoming.acknowledged - first)
            first = incoming.acknowledged
            offer = incoming
        } else {
            guard log == nil, incoming.acknowledged == 0 else { throw staleWatch }
            let op = LiftOperation(id: incoming.execution, sessionID: incoming.sessionID, revision: 0, action: .prepareWatch(watchID))
            log = LiftRecord(operation: op, plan: incoming.plan, now: incoming.reservedAt)
            offer = incoming
        }
    }

    public mutating func record(_ action: LiftAction, id: UUID = UUID(), at: Date = Date()) throws {
        guard let offer, var current = log, !complete else { throw staleWatch }
        let event = WatchBatch.Event(id: id, at: at, action: action)
        discarded = try current.replay(event, position: first + events.count, sessionID: offer.sessionID, library: offer.library)
        events.append(event)
        log = current
    }

    public mutating func release(_ execution: UUID) throws {
        guard execution == offer?.execution, complete else { throw staleWatch }
        retired.insert(execution)
        log = nil
        offer = nil
        events = []
        first = 0
        discarded = false
    }
}
