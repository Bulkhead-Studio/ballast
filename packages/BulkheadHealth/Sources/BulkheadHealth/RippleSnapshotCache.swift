// RippleSnapshotCache — One encrypted offline Health snapshot, local to the Mac companion.
// INVARIANT: Only the matching pairing can load or replace the cache. Keys rotate at every commit.
// WHY: The keychain points to the committed slot, so an interrupted save leaves the old read intact.

import BulkheadCore
import CryptoKit
import Foundation

extension RippleSnapshot {
    public static func receive(_ data: Data, pairing: UUID) throws -> Self {
        try RippleSnapshotCache.shared.receive(data, pairing: pairing)
    }

    public static func load(pairing: UUID) throws -> Self? {
        try RippleSnapshotCache.shared.load(pairing: pairing)
    }

    public static func lastSuccess(pairing: UUID) throws -> Date? {
        try RippleSnapshotCache.shared.lastSuccess(pairing: pairing)
    }

    public static func clear() throws {
        try RippleSnapshotCache.shared.clear()
    }
}

final class RippleSnapshotCache: Sendable {
    static let directory = URL.applicationSupportDirectory.appending(path: "Ballast/Ripple", directoryHint: .isDirectory)
    static let shared = RippleSnapshotCache(directory: directory,
                                            keychain: SecurityKeychainStore(service: "studio.bulkhead.ballast.ripple-cache"))
    private struct Commit: Codable {
        let pairing: UUID
        let stamp: Date
        let exportedAt: Date
        let slot: Bool
        let key: Data
    }

    private let directoryURL: URL
    private let keychain: any KeychainStore
    private let account = "snapshot.v1"
    private let lock = NSLock()

    init(directory: URL, keychain: any KeychainStore) {
        directoryURL = directory
        self.keychain = keychain
    }

    private func file(_ slot: Bool) -> URL {
        directoryURL.appendingPathComponent(slot ? "a.sealed" : "b.sealed")
    }

    private func commit() throws -> Commit? {
        guard let data = try keychain.data(forAccount: account) else { return nil }
        return try JSONDecoder().decode(Commit.self, from: data)
    }

    private func remove(_ slot: Bool) throws {
        do { try FileManager.default.removeItem(at: file(slot)) }
        catch let error as CocoaError where error.code == .fileNoSuchFile {}
    }

    private func erase() throws {
        try keychain.delete(account: account)
        try remove(true)
        try remove(false)
    }

    func clear() throws {
        try lock.withLock { try erase() }
    }

    func receive(_ data: Data, pairing: UUID, now: Date = .now) throws -> RippleSnapshot {
        let snapshot = try RippleSnapshot(data: data, now: now)
        return try lock.withLock {
            let previous = try commit()
            if let previous {
                guard previous.pairing == pairing else { throw RippleSnapshotError.wrongPairing }
                // Health timestamps are rounded to whole seconds. A grant edit can re-export the same read.
                guard (snapshot.lastSuccessAt, snapshot.exportedAt) >= (previous.stamp, previous.exportedAt)
                else { throw RippleSnapshotError.stale }
            }
            var folder = directoryURL
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            var flags = URLResourceValues()
            flags.isExcludedFromBackup = true
            try folder.setResourceValues(flags)

            let key = SymmetricKey(size: .bits256)
            let next = Commit(pairing: pairing, stamp: snapshot.lastSuccessAt, exportedAt: snapshot.exportedAt,
                              slot: previous?.slot != true, key: key.withUnsafeBytes { Data($0) })
            guard let ciphertext = try AES.GCM.seal(data, using: key, authenticating: Data(pairing.uuidString.utf8)).combined else {
                throw RippleSnapshotError.invalid
            }
            try ciphertext.write(to: file(next.slot), options: .atomic)
            do {
                try keychain.setData(JSONEncoder().encode(next), forAccount: account)
            } catch {
                try? remove(next.slot)
                throw error
            }
            try? remove(!next.slot)
            return snapshot
        }
    }

    private func current(pairing: UUID, now: Date) throws -> Commit? {
        guard let current = try commit(), current.pairing == pairing else { return nil }
        guard now.timeIntervalSince(current.stamp) < RippleSnapshot.lifetime else {
            try erase()
            return nil
        }
        let path = file(current.slot)
        guard FileManager.default.fileExists(atPath: path.path) else { return nil }
        let values = try path.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        // The sealed box includes a 12-byte nonce and a 16-byte authentication tag.
        guard values.isRegularFile == true, let count = values.fileSize,
              count > 28, count <= RippleSnapshot.maximumBytes + 28,
              current.stamp.timeIntervalSince(now) <= 300 else { throw RippleSnapshotError.invalid }
        return current
    }

    func lastSuccess(pairing: UUID, now: Date = .now) throws -> Date? {
        try lock.withLock { try current(pairing: pairing, now: now)?.stamp }
    }

    func load(pairing: UUID, now: Date = .now) throws -> RippleSnapshot? {
        try lock.withLock {
            guard let current = try current(pairing: pairing, now: now) else { return nil }
            let sealed = try AES.GCM.SealedBox(combined: Data(contentsOf: file(current.slot)))
            let data = try AES.GCM.open(sealed, using: SymmetricKey(data: current.key),
                                        authenticating: Data(pairing.uuidString.utf8))
            let snapshot = try RippleSnapshot(data: data, now: now)
            guard snapshot.lastSuccessAt == current.stamp else { throw RippleSnapshotError.invalid }
            return snapshot
        }
    }
}
