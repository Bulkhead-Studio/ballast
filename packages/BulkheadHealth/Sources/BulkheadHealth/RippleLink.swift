// RippleLink — Pair one Mac with the managing iPhone through their private iCloud container.
// INVARIANT: Only public keys and invitation metadata sync. Pairing is pinned to device-only keys.
// WHY: The matching number confirms which Mac the user chose. It is never an encryption key.

#if os(macOS) || os(iOS)
import BulkheadCore
import CryptoKit
import Foundation

public enum RipplePairing: Equatable, Sendable {
    public struct Invitation: Equatable, Sendable {
        public let code: String
        public let id: UUID
        public let expiresAt: Date
    }

    case unpaired, invitation(Invitation), paired(UUID), otherDevice
}

public enum RippleLinkError: LocalizedError, Sendable {
    case changed, unavailable, rejected, invalidSize

    public var errorDescription: String? {
        switch self {
        case .changed: "Pairing changed or expired. Check Ballast on both devices."
        case .unavailable: "Open Ballast on both devices and check local network access."
        case .rejected: "The Mac couldn’t save this sync. Open Ballast on the Mac to check access."
        case .invalidSize: "This sync exceeds the local transfer limit."
        }
    }
}

public enum RippleLink {
    public static let serviceType = "_ballast._tcp"
    public static let maximumBytes = RippleSnapshot.maximumBytes
    private static let keys = SecurityKeychainStore(service: "studio.bulkhead.ballast.ripple")

    static func device(_ root: URL) -> RippleIdentity {
        #if os(macOS)
        let role = RippleIdentity.Role.mac
        #else
        let role = RippleIdentity.Role.phone
        #endif
        return RippleIdentity(root: root, role: role, keys: keys)
    }

    #if os(macOS)
    public static func hasPairedIdentity() throws -> Bool {
        try RippleIdentity.hasPairedIdentity(in: keys)
    }

    public static func cancelInvitation(root: URL, id: UUID) throws {
        try device(root).cancelInvitation(id: id)
    }
    #endif

    public static func state(root: URL) throws -> RipplePairing { try device(root).state() }
    public static func invite(root: URL) throws { try device(root).invite() }
    public static func accept(root: URL, code: String) throws { try device(root).accept(code: code) }
    public static func unpair(root: URL) throws { try device(root).unpair() }
}

struct RippleIdentity: Sendable {
    enum Role { case mac, phone }

    struct Session: Sendable {
        let id: UUID
        let key: SymmetricKey
    }

    private struct Invitation: Codable, Equatable {
        let id: UUID
        let created: Date
        let mac: Data
        var phone: Data?

        var code: String {
            let digest = SHA256.hash(data: mac + Data(id.uuidString.utf8))
            let value = digest.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            return String(format: "%06u", value % 1_000_000)
        }

        var expiresAt: Date { created.addingTimeInterval(600) }

        func current(at now: Date) -> Bool {
            now.timeIntervalSince(created) >= -60 && now < expiresAt
        }
    }

    // Compare before writing a tombstone. Never delete a concurrent invitation or its private key.
    private struct Record: Codable, Equatable {
        let link: Invitation?
        var revoked: UUID?
    }

    private struct Local: Codable {
        let id: UUID
        let secret: Data
        var peer: Data?
    }

    private let keys: any KeychainStore
    private let files: CoordinatedContainerFileStore
    private let role: Role
    private static let account = "paired-device.v1"
    private static let lock = NSLock()
    private var url: URL { files.rootURL.appendingPathComponent("config/ripple-link.json") }

    init(root: URL, role: Role, keys: any KeychainStore) {
        self.files = CoordinatedContainerFileStore(rootURL: root)
        self.role = role
        self.keys = keys
    }

    // An unfinished invitation also has a local key. Only a pinned peer skips onboarding.
    static func hasPairedIdentity(in keys: any KeychainStore) throws -> Bool {
        guard let raw = try keys.data(forAccount: account) else { return false }
        return try JSONDecoder().decode(Local.self, from: raw).peer != nil
    }

    private func read() throws -> Record? {
        guard let data = try files.readData(from: url) else {
            guard !FileManager.default.fileExists(atPath: CoordinatedContainerFileStore.placeholderURL(for: url).path)
            else { throw RippleLinkError.unavailable }
            return nil
        }
        guard data.count <= 4096 else { throw RippleLinkError.changed }
        let record = try BulkheadHealthCodec.makeDecoder().decode(Record.self, from: data)
        if let link = record.link {
            guard record.revoked == nil, link.mac.count == 32, (link.phone?.count ?? 32) == 32
            else { throw RippleLinkError.changed }
        } else if let revoked = record.revoked {
            if let raw = try keys.data(forAccount: Self.account), try JSONDecoder().decode(Local.self, from: raw).id == revoked {
                try keys.delete(account: Self.account)
            }
        } else {
            throw RippleLinkError.changed
        }
        return record
    }

    private func ownKey(_ link: Invitation) throws -> Local? {
        guard let raw = try keys.data(forAccount: Self.account) else { return nil }
        let local = try JSONDecoder().decode(Local.self, from: raw)
        let own = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: local.secret).publicKey.rawRepresentation
        guard local.id == link.id, own == (role == .mac ? link.mac : link.phone) else { return nil }
        return local
    }

    private func persist(_ local: Local, link: Invitation, replacing prior: Record?) throws {
        // Never publish a key whose private half could not be saved.
        let old = try keys.data(forAccount: Self.account)
        try keys.setData(JSONEncoder().encode(local), forAccount: Self.account)
        do {
            try files.replaceJSON(Record(link: link), at: url, replacing: prior)
        } catch {
            if let old { try keys.setData(old, forAccount: Self.account) }
            else { try keys.delete(account: Self.account) }
            throw error
        }
    }

    func invite(now: Date = .now) throws {
        try Self.lock.withLock {
            guard role == .mac else { throw RippleLinkError.changed }
            let prior = try read()
            if let link = prior?.link {
                guard link.phone == nil else { throw RippleLinkError.changed }
                if link.current(at: now) {
                    guard try ownKey(link) != nil else { throw RippleLinkError.changed }
                    return
                }
            }
            let key = Curve25519.KeyAgreement.PrivateKey()
            let link = Invitation(id: UUID(), created: now, mac: key.publicKey.rawRepresentation)
            try persist(Local(id: link.id, secret: key.rawRepresentation), link: link, replacing: prior)
        }
    }

    func accept(code: String, now: Date = .now) throws {
        try Self.lock.withLock {
            let prior = try read()
            guard role == .phone, var link = prior?.link, link.phone == nil,
                  link.current(at: now), link.code == code else { throw RippleLinkError.changed }
            let key = Curve25519.KeyAgreement.PrivateKey()
            let mac = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: link.mac)
            _ = try key.sharedSecretFromKeyAgreement(with: mac)
            link.phone = key.publicKey.rawRepresentation
            try persist(Local(id: link.id, secret: key.rawRepresentation, peer: link.mac), link: link, replacing: prior)
        }
    }

    func state(now: Date = .now) throws -> RipplePairing {
        try Self.lock.withLock {
            guard let link = try read()?.link else { return .unpaired }
            if link.phone == nil {
                guard link.current(at: now) else { return .unpaired }
                if role == .mac {
                    guard let key = try ownKey(link), key.peer == nil else { return .otherDevice }
                }
                return .invitation(.init(code: link.code, id: link.id, expiresAt: link.expiresAt))
            }
            guard try verifiedSession(link) != nil else { return .otherDevice }
            return .paired(link.id)
        }
    }

    // The phone may have accepted the invitation while the old code is still visible.
    // Only cancel the pending record the user saw. The coordinated write rechecks it.
    func cancelInvitation(id: UUID) throws {
        try Self.lock.withLock {
            guard role == .mac, let prior = try read(), let link = prior.link, link.id == id,
                  link.phone == nil, let key = try ownKey(link), key.peer == nil else { return }
            try revoke(prior, id: id)
        }
    }

    private func revoke(_ prior: Record, id: UUID) throws {
        try files.replaceJSON(Record(link: nil, revoked: id), at: url, replacing: prior)
        try keys.delete(account: Self.account)
    }

    func unpair() throws {
        try Self.lock.withLock {
            guard let prior = try read(), let link = prior.link else { return }
            guard try ownKey(link) != nil else { throw RippleLinkError.changed }
            try revoke(prior, id: link.id)
        }
    }

    func session(for intendedRole: Role) throws -> Session {
        try Self.lock.withLock {
            guard role == intendedRole, let link = try read()?.link, let session = try verifiedSession(link)
            else { throw RippleLinkError.changed }
            return session
        }
    }

    private func verifiedSession(_ link: Invitation) throws -> Session? {
        guard let phone = link.phone, var local = try ownKey(link) else { return nil }
        let other = role == .mac ? phone : link.mac
        guard local.peer == other || (role == .mac && local.peer == nil) else { return nil }
        let key = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: local.secret)
        let shared = try key.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: other))
        if local.peer == nil {
            local.peer = other
            try keys.setData(JSONEncoder().encode(local), forAccount: Self.account)
        }
        let psk = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(link.id.uuidString.utf8),
            sharedInfo: Data("Ballast.Ripple.TLS.v1".utf8) + link.mac + phone, outputByteCount: 32)
        return Session(id: link.id, key: psk)
    }
}
#endif
