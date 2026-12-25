// LoginItem — Register Ballast for Mac at login once paired, while honoring explicit opt-out.
// INVARIANT: Only installed Applications copies auto-register. User opt-out is never overwritten.
// WHY: MCP fails closed when Ballast is closed, so a reboot silently empties agent tool lists.
import Foundation
import Observation
import ServiceManagement

@MainActor @Observable
final class LoginItem {
    struct Service {
        var status: @MainActor () -> SMAppService.Status
        var register: @MainActor () throws -> Void
        var unregister: @MainActor () throws -> Void
        var openSettings: @MainActor () -> Void

        static let mainApp = Service(
            status: { SMAppService.mainApp.status },
            register: { try SMAppService.mainApp.register() },
            unregister: { try SMAppService.mainApp.unregister() },
            openSettings: { SMAppService.openSystemSettingsLoginItems() }
        )
    }

    static let optOutKey = "ballast.login.optedOut"

    private(set) var status: SMAppService.Status
    private(set) var optedOut: Bool
    let isInstalled: Bool
    private let service: Service
    private let defaults: UserDefaults?

    init(
        service: Service = .mainApp,
        defaults: UserDefaults? = .standard,
        isInstalled: Bool = LoginItem.isInstalledInApplications(Bundle.main.bundleURL)
    ) {
        self.service = service
        self.defaults = defaults
        self.isInstalled = isInstalled
        self.optedOut = defaults?.bool(forKey: Self.optOutKey) ?? false
        self.status = service.status()
    }

    static func fixture(
        status initial: SMAppService.Status = .enabled,
        isInstalled: Bool = true,
        optedOut: Bool = false
    ) -> LoginItem {
        var current = initial
        let service = Service(
            status: { current },
            register: { current = .enabled },
            unregister: { current = .notRegistered },
            openSettings: {}
        )
        let item = LoginItem(service: service, defaults: nil, isInstalled: isInstalled)
        item.optedOut = optedOut
        return item
    }

    static func isInstalledInApplications(
        _ bundleURL: URL,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Bool {
        func normalizedPath(_ url: URL) -> String {
            var path = url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
            while path.count > 1, path.hasSuffix("/") { path.removeLast() }
            return path
        }
        let parent = normalizedPath(bundleURL.deletingLastPathComponent())
        let allowed = [
            normalizedPath(URL(filePath: "/Applications", directoryHint: .isDirectory)),
            normalizedPath(homeDirectory.appendingPathComponent("Applications", isDirectory: true))
        ]
        return allowed.contains(parent)
    }

    func refresh() {
        status = service.status()
    }

    // Automatically register once paired unless the user opted out or System Settings requires approval.
    func ensureDefaultOn() {
        refresh()
        guard isInstalled, !optedOut else { return }
        guard status != .enabled, status != .requiresApproval else { return }
        try? service.register()
        refresh()
    }

    @discardableResult
    func enable() -> String? {
        refresh()
        setOptedOut(false)
        if status == .enabled { return nil }
        if status == .requiresApproval {
            service.openSettings()
            return "Allow Ballast in System Settings → Login Items."
        }
        guard isInstalled else {
            return "Move Ballast to Applications to open at login."
        }
        do {
            try service.register()
        } catch {
            refresh()
            if status == .enabled { return nil }
            if status == .requiresApproval {
                service.openSettings()
                return "Allow Ballast in System Settings → Login Items."
            }
            return "Couldn’t enable Open at login. Check Ballast in System Settings → Login Items."
        }
        refresh()
        if status == .requiresApproval {
            service.openSettings()
            return "Allow Ballast in System Settings → Login Items."
        }
        return status == .enabled ? nil : "Couldn’t enable Open at login. Check Ballast in System Settings → Login Items."
    }

    @discardableResult
    func disable() -> String? {
        setOptedOut(true)
        refresh()
        guard status == .enabled || status == .requiresApproval else { return nil }
        do {
            try service.unregister()
        } catch {
            refresh()
            if status == .notRegistered || status == .notFound { return nil }
            return "Check Ballast under System Settings → Login Items."
        }
        refresh()
        return (status == .notRegistered || status == .notFound) ? nil : "Check Ballast under System Settings → Login Items."
    }

    @discardableResult
    func toggle() -> String? {
        refresh()
        return status == .enabled ? disable() : enable()
    }

    private func setOptedOut(_ value: Bool) {
        optedOut = value
        defaults?.set(value, forKey: Self.optOutKey)
    }
}
