// BridgePresenterTests — Exercise file-provider style replacements in a synthetic container.
// INVARIANT: A changed pairing file must wake the Mac even when nobody reopens the popover.
// WHY: Local writes through NSFileCoordinator alone do not simulate an iCloud download.

import Darwin
import Foundation
import Synchronization
import Testing
@testable import BallastMac

@Suite(.timeLimit(.minutes(1)))
struct BridgePresenterTests {
    @Test(arguments: [true, false], [true, false])
    func phoneConfirmationWakesOpenMenu(replaceFolder: Bool, registerPresenter: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let config = root.appendingPathComponent("config", isDirectory: true)
        let incoming = root.appendingPathComponent("incoming", isDirectory: true)
        let link = config.appendingPathComponent("ripple-link.json")
        let confirmed = Data("confirmed".utf8)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        try Data("invited".utf8).write(to: link, options: .atomic)
        if replaceFolder {
            try FileManager.default.createDirectory(at: incoming, withIntermediateDirectories: true)
            try confirmed.write(to: incoming.appendingPathComponent(link.lastPathComponent))
        }

        let events = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let presenter = BridgePresenter(root: root) {
            if let bytes = try? Data(contentsOf: link) { events.continuation.yield(bytes) }
        }
        // Leaving the presenter unregistered simulates a missed file-provider callback.
        if registerPresenter { NSFileCoordinator.addFilePresenter(presenter) }
        defer { if registerPresenter { NSFileCoordinator.removeFilePresenter(presenter) } }
        let timeout = Task {
            try await Task.sleep(for: .seconds(3))
            events.continuation.finish()
        }
        defer { timeout.cancel(); events.continuation.finish() }

        if replaceFolder {
            try #require(renamex_np(config.path, incoming.path, UInt32(RENAME_SWAP)) == 0)
        } else {
            try await Task.detached { try confirmed.write(to: link, options: .atomic) }.value
        }
        var eventsSeen = events.stream.makeAsyncIterator()
        func saw(_ expected: Data) async -> Bool {
            while let version = await eventsSeen.next() {
                if version == expected { return true }
            }
            return false
        }
        try #require(await saw(confirmed), "A phone confirmation never triggered a reload")
        // The watch must now follow the replacement, even if the directory inode changed.
        let revoked = Data("revoked".utf8)
        try await Task.detached { try revoked.write(to: link, options: .atomic) }.value
        #expect(await saw(revoked), "The next change to the replacement file was missed")
    }

    @Test func readsNeverTriggerAnotherReload() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let config = root.appendingPathComponent("config", isDirectory: true)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        let link = config.appendingPathComponent("ripple-link.json")
        try Data("invited".utf8).write(to: link)
        let count = Mutex(0)
        let presenter = BridgePresenter(root: root) { count.withLock { $0 += 1 } }
        NSFileCoordinator.addFilePresenter(presenter)
        defer { NSFileCoordinator.removeFilePresenter(presenter) }
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: link, error: &error) { _ = try? Data(contentsOf: $0) }
        try #require(error == nil)
        try await Task.sleep(for: .milliseconds(150))
        #expect(count.withLock { $0 } == 0)
    }
}
