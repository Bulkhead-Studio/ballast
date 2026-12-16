// RippleLinkTests — Exercise pairing and encrypted loopback with synthetic in-memory credentials.
// INVARIANT: An unapproved device cannot issue a session, replace an active pairing or receive data.
// WHY: Handshake success alone must never report a committed snapshot.

#if os(macOS)
import BulkheadCore
import Foundation
import Network
import Testing
@testable import BulkheadHealth

private final class LinkFixture: Sendable {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let mac: RippleIdentity
    let phone: RippleIdentity
    var url: URL { root.appendingPathComponent("config/ripple-link.json") }

    init() {
        mac = RippleIdentity(root: root, role: .mac, keys: InMemoryKeychainStore())
        phone = RippleIdentity(root: root, role: .phone, keys: InMemoryKeychainStore())
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func pair() throws {
        try mac.invite()
        guard case let .invitation(invite) = try mac.state() else { throw RippleLinkError.changed }
        try phone.accept(code: invite.code)
        _ = try mac.session(for: .mac)
    }

    func listener() async throws -> (AsyncThrowingStream<RippleDelivery, Error>, NWEndpoint) {
        let ready = AsyncStream<NWEndpoint.Port>.makeStream()
        let stream = try RippleTransport(mac, role: .mac).listen { ready.continuation.yield($0) }
        var ports = ready.stream.makeAsyncIterator()
        guard let port = await ports.next() else { throw RippleLinkError.unavailable }
        return (stream, NWEndpoint.hostPort(host: "127.0.0.1", port: port))
    }
}

@Suite(.timeLimit(.minutes(1))) struct RippleLinkTests {
    @Test func invitationIsBoundToMacCodeAndExpiry() throws {
        let devices = LinkFixture()
        let now = Date(timeIntervalSince1970: 1_900_000_000)
        let alien = RippleIdentity(root: devices.root, role: .mac, keys: InMemoryKeychainStore())
        #expect(try devices.mac.state() == .unpaired)
        try devices.mac.invite(now: now)
        guard case let .invitation(invite) = try devices.mac.state(now: now) else {
            Issue.record("Missing code")
            return
        }
        #expect(invite.code.count == 6)
        #expect(try devices.phone.state(now: now) == .invitation(invite))
        #expect(try alien.state(now: now) == .otherDevice)
        #expect(throws: RippleLinkError.changed) { try alien.invite(now: now) }
        #expect(throws: RippleLinkError.changed) { try devices.phone.accept(code: "mismatch", now: now) }
        #expect(throws: RippleLinkError.changed) { try devices.mac.accept(code: invite.code, now: now) }
        let expired = now.addingTimeInterval(600)
        #expect(try devices.phone.state(now: expired) == .unpaired)
        #expect(throws: RippleLinkError.changed) { try devices.phone.accept(code: invite.code, now: expired) }
        try devices.mac.invite(now: expired)
        #expect(try devices.mac.state(now: expired) != .unpaired)
    }

    @Test func onlyConfirmedUpgradesBypassSetup() throws {
        let devices = LinkFixture()
        let keys = InMemoryKeychainStore()
        let mac = RippleIdentity(root: devices.root, role: .mac, keys: keys)
        #expect(try !RippleIdentity.hasPairedIdentity(in: keys))
        try mac.invite()
        guard case let .invitation(invite) = try mac.state() else { throw RippleLinkError.changed }
        #expect(try !RippleIdentity.hasPairedIdentity(in: keys))
        try devices.phone.accept(code: invite.code)
        #expect(try mac.state() == .paired(invite.id))
        #expect(try RippleIdentity.hasPairedIdentity(in: keys))
        try mac.unpair()
        #expect(try !RippleIdentity.hasPairedIdentity(in: keys))
    }

    @Test func staleCancelDoesNotUnpairOrCancelANewerInvitation() throws {
        let devices = LinkFixture()
        let now = Date(timeIntervalSince1970: 1_900_000_000)
        try devices.mac.invite(now: now)
        guard case let .invitation(first) = try devices.mac.state(now: now) else {
            Issue.record("Missing first invitation")
            return
        }
        try devices.mac.invite(now: first.expiresAt)
        try devices.mac.cancelInvitation(id: first.id)
        guard case let .invitation(next) = try devices.mac.state(now: first.expiresAt) else {
            Issue.record("Stale cancel removed a later invitation")
            return
        }
        #expect(next.id != first.id)
        try devices.phone.accept(code: next.code, now: first.expiresAt)
        try devices.mac.cancelInvitation(id: next.id)
        #expect(try devices.mac.state() == .paired(next.id))
        #expect(try devices.phone.state() == .paired(next.id))
    }

    @Test func cancelPendingInvitationIsIdempotent() throws {
        let devices = LinkFixture()
        try devices.mac.invite()
        guard case let .invitation(pending) = try devices.mac.state() else {
            Issue.record("Missing invitation")
            return
        }
        try devices.mac.cancelInvitation(id: pending.id)
        try devices.mac.cancelInvitation(id: pending.id)
        #expect(try devices.phone.state() == .unpaired)
        #expect(throws: RippleLinkError.changed) { try devices.phone.accept(code: pending.code) }
    }

    @Test func accountMetadataIsPublicAndKeysArePinnedToEachDevice() throws {
        let devices = LinkFixture()
        try devices.pair()
        let id = try devices.mac.session(for: .mac).id
        #expect(try devices.mac.state() == .paired(id))
        #expect(try devices.phone.state() == .paired(id))
        #expect(try devices.mac.session(for: .mac).key == devices.phone.session(for: .phone).key)
        let file = try Data(contentsOf: devices.url)
        var record = try #require(JSONSerialization.jsonObject(with: file) as? [String: [String: String]])
        let keys = try #require(record["link"]?.keys)
        #expect(Set(keys) == ["id", "mac", "phone", "created"])
        for role in [RippleIdentity.Role.phone, .mac] {
            let stranger = RippleIdentity(root: devices.root, role: role, keys: InMemoryKeychainStore())
            #expect(try stranger.state() == .otherDevice)
            #expect(throws: RippleLinkError.changed) { try stranger.unpair() }
            #expect(throws: RippleLinkError.changed) { try stranger.session(for: role) }
        }
        #expect(throws: RippleLinkError.changed) { try devices.mac.invite() }
        #expect(throws: RippleLinkError.changed) { try devices.phone.session(for: .mac) }
        record["link"]?["phone"] = Data(repeating: 11, count: 32).base64EncodedString()
        try JSONSerialization.data(withJSONObject: record).write(to: devices.url)
        #expect(try devices.mac.state() == .otherDevice)
        #expect(try devices.phone.state() == .otherDevice)
        try file.write(to: devices.url)
        try devices.phone.unpair()
        #expect(try devices.mac.state() == .unpaired)
        #expect(throws: RippleLinkError.changed) { try devices.mac.session(for: .mac) }
        try file.write(to: devices.url)
        #expect(try devices.phone.state() == .otherDevice)
        #expect(try devices.mac.state() == .otherDevice)
    }

    @Test func transferNeedsTheMatchingKeyAndExplicitCacheCommit() async throws {
        let devices = LinkFixture()
        try devices.pair()
        let (stream, endpoint) = try await devices.listener()
        let sender = try RippleTransport(devices.phone, role: .phone)
        let wrong = LinkFixture()
        try wrong.pair()
        let foreign = try RippleTransport(wrong.phone, role: .phone)
        await #expect(throws: RippleLinkError.unavailable) {
            try await foreign.send(Data([9]), to: endpoint)
        }
        var iterator = stream.makeAsyncIterator()
        let payload = Data(repeating: 42, count: 512 * 1024 + 1)
        let first = Task { try await sender.send(payload, to: endpoint) }
        let packet = try await iterator.next()
        #expect(packet?.data == payload)
        packet?.acknowledge(false)
        await #expect(throws: RippleLinkError.rejected) { try await first.value }
        let second = Task { try await sender.send(Data([3, 4]), to: endpoint) }
        let next = try await iterator.next()
        #expect(next?.data == Data([3, 4]))
        next?.acknowledge(true)
        try await second.value
        try devices.mac.unpair()
        await #expect(throws: RippleLinkError.changed) { try await sender.send(payload, to: endpoint) }
    }

    @Test func cancellationAndOversizeFailBeforeSuccess() async throws {
        let devices = LinkFixture()
        try devices.pair()
        let sender = try RippleTransport(devices.phone, role: .phone)
        await #expect(throws: RippleLinkError.invalidSize) {
            try await sender.send(Data(count: RippleLink.maximumBytes + 1))
        }
        let (stream, endpoint) = try await devices.listener()
        var iterator = stream.makeAsyncIterator()
        let pending = Task { try await sender.send(Data([1]), to: endpoint) }
        let delivered = try await iterator.next()
        #expect(delivered != nil)
        pending.cancel()
        await #expect(throws: (any Error).self) { try await pending.value }
        delivered?.acknowledge(false)
    }
}
#endif
