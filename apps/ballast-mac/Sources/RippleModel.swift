// RippleModel — Drive one menu bar popover from pairing, local consent and actual receipts.
// INVARIANT: A request never changes the displayed Health timestamp. Only a committed snapshot can.
// WHY: The paired phone may be locked, suspended or on another network for hours.
import AppKit
import BallastMCPCore
import BulkheadHealth
import Observation
import ServiceManagement

@MainActor @Observable
final class RippleModel {
    var status = BridgeStatus()
    var ready = false
    var busy = false
    var issue: String?
    var notice: String?
    var paused = false
    var login = SMAppService.mainApp.status
    var clients: [ClientSetup.Client: ClientSetup.State] = [:]
    var hasSkill = false
    var receipt: Date?
    let after = AfterRun()
    let setup = PairingSetup()
    @ObservationIgnored private var setupPanel: NSPanel?
    @ObservationIgnored private var shuttingDown = false
    private let access = AccessGate()
    private var backend: MacBridge?
    private var worker: RippleIPC?
    private var presenter: BridgePresenter?
    private var receiver: Task<Void, Never>?
    private var receiving: UUID?
    private var needsReload = false
    private var pendingAction: MacBridge.Action?
    private var unpairing = false
    private var expiry: Task<Void, Never>?
    private var started = false
    private let pauseKey = "ballast.agents.paused"
    private let fixture: Bool

    init(fixture: Bool = false) {
        self.fixture = fixture
        if fixture {
            setup.resumeExistingLink()
            clients = [.codex: .available, .agy: .installed("AGY")]
            hasSkill = true
            ready = true
            status = BridgeStatus(link: .paired(UUID()), enabled: true, grants: [
                AgentGrant(agentID: "Codex", capabilities: [.workoutsRead]),
                AgentGrant(agentID: "AGY", capabilities: [.trainingRead, .trainingWrite])
            ], lastSync: Calendar.current.date(bySettingHour: 9, minute: 38, second: 0, of: .now))
            return
        }
        paused = UserDefaults.standard.bool(forKey: pauseKey)
    }

    var canUse: Bool { status.active != nil && !paused && !unpairing && issue == nil }
    var label: String {
        guard status.enabled else { return "MCP off on iPhone" }
        if paused { return "Agent access paused" }
        switch status.grants.count {
        case 0: return "Connect an agent"
        case 1: return "1 agent allowed"
        default: return "\(status.grants.count) agents allowed"
        }
    }

    func start() {
        guard !fixture, !started else { return }
        started = true
        Task {
            if Bundle.main.bundleURL.deletingLastPathComponent().lastPathComponent == "Applications" {
                await installSkill()
            }
            // An upgrade with a saved identity must reopen its receiver without a setup prompt.
            let existing = await Task.detached { try? RippleLink.hasPairedIdentity() }.value
            guard !shuttingDown else { return }
            if existing == true {
                setup.resumeExistingLink()
                await reload()
            } else {
                ready = true
                let key = "ballast.didShowSetup"
                if !UserDefaults.standard.bool(forKey: key) {
                    setupPanel = PairingPanel.make(self)
                    NSApp.activate()
                    setupPanel?.makeKeyAndOrderFront(nil)
                    UserDefaults.standard.set(true, forKey: key)
                }
            }
        }
    }

    private nonisolated static func container(_ id: String) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            guard let root = CoordinatedContainerFileStore.discoverMacOSUbiquityContainerURL(preferredContainerID: id)
            else { throw ConnectionError.iCloud }
            // Existence alone does not exercise the iCloud Drive privacy gate.
            _ = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            guard FileManager.default.isWritableFile(atPath: root.path) else { throw ConnectionError.iCloud }
            return root
        }.value
    }

    func finishSetup() {
        setupPanel?.close()
        setupPanel = nil
    }

    func pair() {
        guard !fixture, !busy, !shuttingDown, status.pairing == nil,
              let id = Bundle.main.object(forInfoDictionaryKey: "BallastContainerID") as? String else { return }
        issue = nil
        setup.begin(cloud: { _ = try await Self.container(id) }) { [weak self] in
            await self?.reload(.invite)
        }
    }

    func installSkill() async {
        guard !fixture else { return }
        hasSkill = await Task.detached(priority: .utility) {
            do { try ClientSetup.installSkills(); return ClientSetup.skillsInstalled }
            catch { return false }
        }.value
        if !hasSkill { notice = "Couldn’t install the skill. Check for an existing Ballast skill." }
    }

    private func connect() async throws -> MacBridge {
        if let backend { return backend }
        guard let id = Bundle.main.object(forInfoDictionaryKey: "BallastContainerID") as? String
        else { throw ConnectionError.iCloud }
        let root: URL
        do { root = try await Self.container(id) }
        catch { throw ConnectionError.iCloud }
        guard !shuttingDown else { throw CancellationError() }
        let bridge = MacBridge(root: root, access: access)
        after.payload = { pairing, grant, ids in
            try await bridge.runSummary(pairing: pairing, grant: grant, ids: ids)
        }
        do { worker = try RippleIPC { call in await bridge.respond(call) } }
        catch { throw ConnectionError.worker }
        let watcher = BridgePresenter(root: root) { [weak self] in
            Task { @MainActor in await self?.reload() }
        }
        NSFileCoordinator.addFilePresenter(watcher)
        presenter = watcher
        backend = bridge
        return bridge
    }

    private enum ConnectionError: Error { case iCloud, worker }

    func reload(_ action: MacBridge.Action = .inspect) async {
        guard !fixture, !shuttingDown, setup.phase == .ready else { return }
        if case .unpair = action {
            unpairing = true
            access.setOpen(false)
            after.suspend()
        }
        guard !busy else {
            if case .inspect = action { needsReload = true }
            else if case .unpair = action { pendingAction = action }
            else if !unpairing { pendingAction = action }
            return
        }
        busy = true
        defer {
            busy = false
            ready = true
            if let next = pendingAction {
                pendingAction = nil
                Task { await reload(next) }
            } else if needsReload {
                needsReload = false
                Task { await reload() }
            }
        }
        login = SMAppService.mainApp.status
        do {
            let bridge = try await connect()
            let updated = try await bridge.perform(action)
            guard !shuttingDown else { return }
            if setupPanel?.isVisible == false { setupPanel = nil }
            if updated.link == .unpaired { setup.stop() }
            if case .unpair = action { unpairing = false }
            status = updated
            issue = nil
            if canUse != (access.ticket != nil) { access.setOpen(canUse) }
            if unpairing { after.suspend() }
            else { after.update(grants: status.grants, pairing: status.active, paused: paused) }
            receive(using: bridge)
            scheduleExpiry()
        } catch {
            if case .unpair = action { unpairing = false }
            access.setOpen(false)
            after.suspend()
            switch error {
            case ConnectionError.iCloud: issue = "Open Ballast on iPhone and check iCloud Drive on both devices."
            case ConnectionError.worker: issue = "Couldn’t start MCP. Check for another copy of Ballast."
            case let error as RippleLinkError: issue = error.localizedDescription
            default: issue = "Couldn’t read the pairing or sync request. Check iCloud Drive."
            }
        }
    }

    // A single deadline withdraws an expired grant even while a popover stays open.
    private func scheduleExpiry() {
        expiry?.cancel()
        let now = Date()
        var deadlines = status.grants.compactMap(\.expiresAt) + [status.lastSync?.addingTimeInterval(7 * 86400)].compactMap { $0 }
        if case let .invitation(pending) = status.link { deadlines.append(pending.expiresAt) }
        guard let next = deadlines.filter({ $0 > now }).min() else { return }
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(next.timeIntervalSince(now))) } catch { return }
            await self?.reload()
        }
    }

    private func receive(using bridge: MacBridge) {
        guard receiving != status.active else { return }
        receiver?.cancel()
        receiving = status.active
        guard let id = receiving else { return }
        receiver = Task { [weak self] in
            do {
                let events = try await bridge.listen(pairing: id)
                for try await event in events {
                    guard let self, !Task.isCancelled, receiving == id else { event.acknowledge(false); break }
                    do {
                        let previous = status.lastSync
                        let (stamp, runs) = try await bridge.receive(event.data, pairing: id, includeRuns: after.agentID != nil)
                        guard !Task.isCancelled, receiving == id else { event.acknowledge(false); break }
                        event.acknowledge(true)
                        status.lastSync = stamp
                        if stamp > (previous ?? .distantPast) { receipt = stamp }
                        await reload()
                        if canUse && status.active == id { after.receive(runs) }
                    } catch {
                        event.acknowledge(false)
                        notice = "Couldn’t save this sync. Open Ballast on iPhone and retry."
                    }
                }
            } catch {
                guard let self, receiving == id, !Task.isCancelled else { return }
                receiving = nil
                notice = "Check Local Network access for Ballast on this Mac."
            }
        }
    }

    func shutdown() async {
        guard !fixture else { return }
        shuttingDown = true
        setup.stop()
        finishSetup()
        expiry?.cancel()
        access.setOpen(false)
        worker = nil
        receiver?.cancel()
        await after.shutdown()
        if let presenter { NSFileCoordinator.removeFilePresenter(presenter) }
        presenter = nil
    }

    func togglePause() {
        paused.toggle()
        if fixture { return }
        access.setOpen(canUse)
        UserDefaults.standard.set(paused, forKey: pauseKey)
        if issue == nil && !unpairing { after.update(grants: status.grants, pairing: status.active, paused: paused) }
    }

    func sync() async {
        if fixture {
            status.lastSync = .now
            receipt = status.lastSync
            return
        }
        await reload(status.request.map(MacBridge.Action.cancel) ?? .refresh)
    }

    func toggleLogin() {
        guard !fixture else { login = login == .enabled ? .notRegistered : .enabled; return }
        let service = SMAppService.mainApp
        do {
            switch service.status {
            case .enabled: try service.unregister()
            case .requiresApproval: SMAppService.openSystemSettingsLoginItems()
            default: try service.register()
            }
            login = service.status
            if login == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } catch { notice = "Check Ballast under System Settings → Login Items." }
    }

    func scanClients() async {
        guard !fixture else { return }
        for client in ClientSetup.Client.allCases { clients[client] = await ClientSetup.status(client) }
    }

    func configure(_ client: ClientSetup.Client, agent: AgentGrant?) async {
        guard !fixture else { return }
        do {
            if let agent {
                guard canUse, status.grants.contains(agent) else { throw RippleLinkError.changed }
                try await ClientSetup.connect(client, agentID: agent.agentID)
            } else {
                try await ClientSetup.disconnect(client)
                if after.client == client, let pairing = status.pairing { after.select(nil, client: nil, pairing: pairing) }
            }
            notice = "Restart \(client.title) to refresh its tools."
        } catch { notice = "Couldn’t change \(client.title). Check its existing Ballast configuration." }
        await scanClients()
    }
}
