// MacCompanion — Pair the managing phone and deliver authorized snapshots to its Mac.
// INVARIANT: A Mac refresh completes only after a fresh Health read and a positive receipt.
// WHY: The Mac can keep answering from an older copy while this iPhone is locked or away.
import Foundation
import Observation
import BulkheadCore
import BulkheadHealth

struct MacTransfer: Sendable {
    let store: CoordinatedContainerFileStore
    let device: UUID
    var pairing: @Sendable (URL) throws -> RipplePairing = RippleLink.state(root:)
    var send: @Sendable (Data, URL) async throws -> Void = RippleLink.send(_:root:)

    func requireOwner() throws {
        let router = BallastCommandRouter(store: store)
        let config = try router.getConfig()
        guard config.scopes.ballastMCP, config.scopes.macHealthBridge,
              try router.trainingCalendar().ownerID == device else { throw RippleLinkError.changed }
    }

    func deliver(to id: UUID, success: Date, request: UUID?) async throws {
        let root = store.rootURL
        try Task.checkCancellation()
        try requireOwner()
        guard try pairing(root) == .paired(id),
              let stored = try store.loadSyncStatus()?.lastSuccessAt,
              // The shared codec persists timestamps at whole-second precision.
              stored.timeIntervalSince1970 >= floor(success.timeIntervalSince1970) else {
            throw RippleLinkError.changed
        }
        let payload = try RippleSnapshot.export(from: store)
        try Task.checkCancellation()
        try requireOwner()
        guard try pairing(root) == .paired(id) else { throw RippleLinkError.changed }
        try await send(payload, root)
        try Task.checkCancellation()
        if let request {
            try requireOwner()
            guard try pairing(root) == .paired(id) else { throw RippleLinkError.changed }
            try RippleRefresh.complete(root: root, pairing: id, request: request)
        }
    }
}

@MainActor @Observable
final class MacCompanion {
    private struct InFlight {
        let id: UUID
        let success: Date
        let request: UUID?
        let task: Task<Void, Never>
    }

    private let transfer: MacTransfer
    private var presenter: MacFilePresenter?
    private var sending: InFlight?
    private var revision = 0
    private(set) var link = RipplePairing.unpaired
    private(set) var pending: UUID?
    private(set) var issue: String?
    private(set) var delivered: Date?
    private(set) var changing = false

    init(transfer: MacTransfer) { self.transfer = transfer }

    var paired: Bool {
        if case .paired = link { return true }
        return false
    }
    var isSending: Bool { sending != nil }
    var needsRefresh: Bool { pending != nil && pending != sending?.request }

    func observe(_ changed: @escaping @MainActor @Sendable () async -> Void) {
        guard presenter == nil else { return }
        let observer = MacFilePresenter(root: transfer.store.rootURL, changed: changed)
        presenter = observer
        NSFileCoordinator.addFilePresenter(observer)
    }

    func stopObserving() {
        if let presenter { NSFileCoordinator.removeFilePresenter(presenter) }
        presenter = nil
    }

    func pause() {
        stopObserving()
        revision += 1
        resetDelivery()
        link = .unpaired
    }

    func resetDelivery() {
        sending?.task.cancel()
        sending = nil
        delivered = nil
        pending = nil
        issue = nil
    }

    func reload() async {
        revision += 1
        let generation = revision, transfer = transfer
        do {
            let (state, request) = try await Task.detached(priority: .utility) { () -> (RipplePairing, UUID?) in
                let root = transfer.store.rootURL
                let state = try transfer.pairing(root)
                guard case .paired(let id) = state else { return (state, nil) }
                try transfer.requireOwner()
                return (state, try RippleRefresh.pending(root: root, pairing: id))
            }.value
            guard generation == revision else { return }
            if link != state { resetDelivery() }
            link = state
            pending = request
            if !paired { issue = nil }
        } catch {
            guard generation == revision else { return }
            resetDelivery()
            link = .unpaired
            issue = "Couldn’t check pairing. Unlock this iPhone and check iCloud Drive."
        }
    }

    func changePairing(code: String?, processor: WorkoutInboxProcessor) async {
        guard !changing else { return }
        changing = true
        defer { changing = false }
        revision += 1
        resetDelivery()
        let transfer = transfer
        do {
            if let code {
                guard case let .invitation(invite) = link, invite.code == code else { throw RippleLinkError.changed }
                try await processor.adoptUnownedCalendar()
            }
            try await Task.detached(priority: .userInitiated) {
                try transfer.requireOwner()
                if let code { try RippleLink.accept(root: transfer.store.rootURL, code: code) }
                else { try RippleLink.unpair(root: transfer.store.rootURL) }
            }.value
            await reload()
        } catch {
            await reload()
            issue = code == nil ? "Couldn’t unpair. Check iCloud Drive and try again." :
                "Couldn’t pair. Check the code on the Mac and try again."
        }
    }

    @discardableResult
    func publish(_ status: SyncStatusRecord, request: UUID? = nil) -> Task<Void, Never>? {
        guard case .paired(let id) = link, !changing,
              !status.wasDatabaseInaccessible, status.lastError == nil, let success = status.lastSuccessAt,
              success > (delivered ?? .distantPast) else { return nil }
        if let sending, success <= sending.success { return sending.task }
        // A newer observer read may replace an in-flight snapshot. Carry forward only a
        // request that was already pending when that successful Health read began.
        let eligible = request ?? sending?.request
        let ticket = eligible == pending ? eligible : nil
        sending?.task.cancel()
        issue = nil
        let transfer = transfer, generation = UUID()
        let task = Task { [weak self] in
            defer { if self?.sending?.id == generation { self?.sending = nil } }
            let work = Task.detached(priority: .utility) {
                try await transfer.deliver(to: id, success: success, request: ticket)
            }
            do {
                try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                guard !Task.isCancelled, let self else { return }
                delivered = success
                if pending == ticket { pending = nil }
            } catch {
                guard !Task.isCancelled else { return }
                self?.issue = (error as? RippleLinkError)?.errorDescription ??
                    "Couldn’t send to the Mac. Sync Health and try again."
            }
        }
        sending = InFlight(id: generation, success: success, request: ticket, task: task)
        return task
    }
}

// A directory presenter survives atomic replacements. Unregister before iOS suspends the app.
private final class MacFilePresenter: NSObject, NSFilePresenter, Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()
    let changed: @MainActor @Sendable () async -> Void

    init(root: URL, changed: @escaping @MainActor @Sendable () async -> Void) {
        presentedItemURL = root.appendingPathComponent(BulkheadContainerLayout.configDirectory, isDirectory: true)
        self.changed = changed
        super.init()
        presentedItemOperationQueue.maxConcurrentOperationCount = 1
    }

    func presentedSubitemDidAppear(at url: URL) { notify(url) }
    func presentedSubitemDidChange(at url: URL) { notify(url) }
    func presentedSubitem(at oldURL: URL, didMoveTo newURL: URL) { notify(newURL) }

    private func notify(_ url: URL) {
        guard ["ripple-link.json", "ripple-refresh.json", ".ripple-link.json.icloud",
               ".ripple-refresh.json.icloud"].contains(url.lastPathComponent) else { return }
        Task { @MainActor [weak self] in await self?.changed() }
    }
}
