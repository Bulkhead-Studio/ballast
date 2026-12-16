// BridgePresenter — Reload the paired Mac when iCloud materializes or replaces bridge files.
// INVARIANT: Events request inspection only. MacBridge still validates all keys and grants.
// WHY: A provider may replace the whole config folder without a notification for the link file.
import Darwin
import Foundation

final class BridgePresenter: NSObject, NSFilePresenter, Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()
    private let directories: BridgeDirectories

    init(root: URL, change: @escaping @Sendable () -> Void) {
        presentedItemURL = root
        directories = BridgeDirectories(root: root, change: change)
        super.init()
        presentedItemOperationQueue.maxConcurrentOperationCount = 1
    }

    func presentedItemDidChange() { directories.reload() }
    func presentedSubitemDidAppear(at url: URL) { presentedSubitemDidChange(at: url) }
    func presentedSubitemDidChange(at url: URL) {
        let name = url.lastPathComponent
        if ["config", "training"].contains(name) || BridgeDirectories.names.contains(where: {
            name == $0 || name == ".\($0).icloud"
        }) {
            directories.reload()
        }
    }
    func presentedSubitem(at old: URL, didMoveTo new: URL) {
        presentedSubitemDidChange(at: old)
        presentedSubitemDidChange(at: new)
    }
    func presentedSubitem(at url: URL, didGain version: NSFileVersion) { presentedSubitemDidChange(at: url) }
    func presentedSubitem(at url: URL, didLose version: NSFileVersion) { presentedSubitemDidChange(at: url) }
    func presentedSubitem(at url: URL, didResolveConflict version: NSFileVersion) { presentedSubitemDidChange(at: url) }
    func accommodatePresentedSubitemDeletion(at url: URL, completionHandler: @escaping @Sendable (Error?) -> Void) {
        completionHandler(nil)
        presentedSubitemDidChange(at: url)
    }
}

// Mutable state is confined to queue. Sources hold only a weak reference back to their owner.
private final class BridgeDirectories: @unchecked Sendable {
    static let names = ["ballast-config.json", "calendar.json", "ripple-link.json", "ripple-refresh.json"]
    private let queue = DispatchQueue(label: "Ballast.BridgeDirectories", qos: .utility)
    private let folders: [URL]
    private let change: @Sendable () -> Void
    private var sources: [URL: DispatchSourceFileSystemObject] = [:]

    init(root: URL, change: @escaping @Sendable () -> Void) {
        folders = [root, root.appendingPathComponent("config"), root.appendingPathComponent("training")]
        self.change = change
        queue.sync { rearm() }
    }

    deinit { for source in sources.values { source.cancel() } }

    func reload() {
        queue.async { [weak self] in
            self?.rearm()
            self?.change()
        }
    }

    // The parent catches missing folders created later. Watching directory entries survives
    // atomic file replacements. Do not subscribe to read or attribute changes.
    private func rearm() {
        for url in folders {
            if let existing = sources[url] {
                var current = stat(), watched = stat()
                if stat(url.path, &current) == 0, fstat(Int32(existing.handle), &watched) == 0,
                   current.st_dev == watched.st_dev, current.st_ino == watched.st_ino { continue }
                existing.cancel()
                sources[url] = nil
            }
            let fd = open(url.path, O_EVTONLY | O_DIRECTORY | O_CLOEXEC)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd, eventMask: [.write, .rename, .delete, .revoke], queue: queue)
            source.setEventHandler { [weak self] in self?.reload() }
            source.setCancelHandler { close(fd) }
            sources[url] = source
            source.activate()
        }
    }
}
