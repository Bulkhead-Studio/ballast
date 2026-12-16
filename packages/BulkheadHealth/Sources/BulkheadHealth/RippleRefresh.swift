// RippleRefresh — one coalesced refresh request from the paired Mac.
// INVARIANT: Acknowledgment and cancellation apply only to the exact pairing and request.
// WHY: The iPhone can be asleep. A request does not attest to a successful Health read.
import Foundation

public enum RippleRefresh {
    private struct Ticket: Codable, Equatable {
        let pairing: UUID
        let id: UUID
        let expires: Date
        var finished = false

        func active(for device: UUID, at now: Date) -> Bool {
            !finished && pairing == device && expires > now && expires <= now.addingTimeInterval(86400 + 300)
        }
    }

    private static func file(_ root: URL) -> URL {
        root.appendingPathComponent("config/ripple-refresh.json")
    }

    private static func read(_ root: URL) throws -> Ticket? {
        let files = CoordinatedContainerFileStore(rootURL: root)
        guard let data = try files.readData(from: file(root)) else { return nil }
        return try BulkheadHealthCodec.makeDecoder().decode(Ticket.self, from: data)
    }

    public static func pending(root: URL, pairing: UUID, now: Date = .now) throws -> UUID? {
        guard let ticket = try read(root), ticket.active(for: pairing, at: now) else { return nil }
        return ticket.id
    }

    @discardableResult
    public static func request(root: URL, pairing: UUID, now: Date = .now) throws -> UUID {
        let old = try read(root)
        if let old, old.active(for: pairing, at: now) { return old.id }
        let ticket = Ticket(pairing: pairing, id: UUID(), expires: now.addingTimeInterval(86400))
        try CoordinatedContainerFileStore(rootURL: root).replaceJSON(ticket, at: file(root), replacing: old)
        return ticket.id
    }

    public static func complete(root: URL, pairing: UUID, request: UUID) throws {
        guard let ticket = try read(root), ticket.id == request, ticket.pairing == pairing, !ticket.finished else { return }
        var done = ticket
        done.finished = true
        try CoordinatedContainerFileStore(rootURL: root).replaceJSON(done, at: file(root), replacing: ticket)
    }
}
