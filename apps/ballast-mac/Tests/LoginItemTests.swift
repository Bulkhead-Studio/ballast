// LoginItemTests — Exercise default-on registration, opt-out, approval and path guards without touching BTM.
// INVARIANT: Real SMAppService and UserDefaults.standard are never touched by tests.
// WHY: Login-item regressions otherwise stay hidden until a real Mac reboot.
import Foundation
import ServiceManagement
import Testing
@testable import BallastMac

@MainActor
private final class MockLoginService {
    var current: SMAppService.Status
    var registerCalls = 0
    var unregisterCalls = 0
    var openSettingsCalls = 0
    var onRegister: (() throws -> Void)?
    var onUnregister: (() throws -> Void)?

    init(_ initial: SMAppService.Status) {
        self.current = initial
    }

    var service: LoginItem.Service {
        LoginItem.Service(
            status: { [unowned self] in self.current },
            register: { [unowned self] in
                self.registerCalls += 1
                if let onRegister = self.onRegister { try onRegister() }
                else { self.current = .enabled }
            },
            unregister: { [unowned self] in
                self.unregisterCalls += 1
                if let onUnregister = self.onUnregister { try onUnregister() }
                else { self.current = .notRegistered }
            },
            openSettings: { [unowned self] in
                self.openSettingsCalls += 1
            }
        )
    }
}

private enum MockSMError: Error { case denied, alreadyRegistered, invalidSignature }

@MainActor
struct LoginItemTests {
    private func freshDefaults() -> (UserDefaults, () -> Void) {
        let suite = "ballast.login.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        return (defaults, { defaults.removePersistentDomain(forName: suite) })
    }

    @Test(arguments: [SMAppService.Status.notFound, SMAppService.Status.notRegistered])
    func defaultOnRegistersOnceWhenInstalled(initial: SMAppService.Status) {
        let (defaults, cleanup) = freshDefaults()
        defer { cleanup() }
        let mock = MockLoginService(initial)
        let item = LoginItem(service: mock.service, defaults: defaults, isInstalled: true)

        item.ensureDefaultOn()
        #expect(item.status == .enabled)
        #expect(mock.registerCalls == 1)
        #expect(mock.openSettingsCalls == 0)

        // Subsequent reloads/launches do not re-register an already enabled service.
        item.ensureDefaultOn()
        #expect(mock.registerCalls == 1)
    }

    @Test func defaultOnSkipsAndManualEnableBlocksOutsideApplications() {
        let (defaults, cleanup) = freshDefaults()
        defer { cleanup() }
        let mock = MockLoginService(.notFound)
        let item = LoginItem(service: mock.service, defaults: defaults, isInstalled: false)

        item.ensureDefaultOn()
        #expect(item.status == .notFound)
        #expect(mock.registerCalls == 0)

        let message = item.enable()
        #expect(message == "Move Ballast to Applications to open at login.")
        #expect(mock.registerCalls == 0)
        #expect(mock.openSettingsCalls == 0)
    }

    @Test func explicitOptOutPersistsAcrossRelaunchUntilReenabled() {
        let (defaults, cleanup) = freshDefaults()
        defer { cleanup() }
        let mock = MockLoginService(.enabled)
        let first = LoginItem(service: mock.service, defaults: defaults, isInstalled: true)

        #expect(first.toggle() == nil)
        #expect(first.status == .notRegistered)
        #expect(first.optedOut)
        #expect(mock.unregisterCalls == 1)

        // Simulate relaunch with the same UserDefaults.
        let relaunched = LoginItem(service: mock.service, defaults: defaults, isInstalled: true)
        #expect(relaunched.optedOut)
        relaunched.ensureDefaultOn()
        #expect(relaunched.status == .notRegistered)
        #expect(mock.registerCalls == 0)

        // Explicit opt-in clears opt-out and registers.
        #expect(relaunched.enable() == nil)
        #expect(!relaunched.optedOut)
        #expect(relaunched.status == .enabled)
        #expect(mock.registerCalls == 1)
    }

    @Test func requiresApprovalNeverSpamsSettingsAndRecoversOnRefresh() {
        let (defaults, cleanup) = freshDefaults()
        defer { cleanup() }
        let mock = MockLoginService(.notFound)
        mock.onRegister = {
            mock.current = .requiresApproval
            throw MockSMError.denied
        }
        let item = LoginItem(service: mock.service, defaults: defaults, isInstalled: true)

        // Automatic default-on records requiresApproval without popping System Settings unsolicited.
        item.ensureDefaultOn()
        #expect(item.status == .requiresApproval)
        #expect(mock.registerCalls == 1)
        #expect(mock.openSettingsCalls == 0)

        // Repeating ensureDefaultOn stays quiet.
        item.ensureDefaultOn()
        #expect(mock.registerCalls == 1)
        #expect(mock.openSettingsCalls == 0)

        // User clicking the banner/button opens System Settings.
        let notice = item.enable()
        #expect(notice == "Allow Ballast in System Settings → Login Items.")
        #expect(mock.openSettingsCalls == 1)

        // User approves in System Settings and returns to Ballast.
        mock.current = .enabled
        item.refresh()
        #expect(item.status == .enabled)
    }

    @Test func manualEnableHandlesLaunchDeniedAndAlreadyRegisteredErrors() {
        let (defaults, cleanup) = freshDefaults()
        defer { cleanup() }

        let denied = MockLoginService(.notRegistered)
        denied.onRegister = {
            denied.current = .requiresApproval
            throw MockSMError.denied
        }
        let deniedItem = LoginItem(service: denied.service, defaults: defaults, isInstalled: true)
        #expect(deniedItem.enable() == "Allow Ballast in System Settings → Login Items.")
        #expect(deniedItem.status == .requiresApproval)
        #expect(denied.openSettingsCalls == 1)

        let already = MockLoginService(.notRegistered)
        already.onRegister = {
            already.current = .enabled
            throw MockSMError.alreadyRegistered
        }
        let alreadyItem = LoginItem(service: already.service, defaults: defaults, isInstalled: true)
        #expect(alreadyItem.enable() == nil)
        #expect(alreadyItem.status == .enabled)
        #expect(already.openSettingsCalls == 0)

        let invalid = MockLoginService(.notFound)
        invalid.onRegister = { throw MockSMError.invalidSignature }
        let invalidItem = LoginItem(service: invalid.service, defaults: defaults, isInstalled: true)
        #expect(invalidItem.enable() != nil)
        #expect(invalidItem.status == .notFound)
        #expect(invalid.openSettingsCalls == 0)
    }

    @Test func detectsOnlySystemOrUserApplicationsDirectories() {
        let home = URL(filePath: "/Users/example")
        #expect(LoginItem.isInstalledInApplications(URL(filePath: "/Applications/Ballast.app"), homeDirectory: home))
        #expect(LoginItem.isInstalledInApplications(URL(filePath: "/Applications/Ballast.app", directoryHint: .isDirectory), homeDirectory: home))
        #expect(LoginItem.isInstalledInApplications(URL(filePath: "/Users/example/Applications/Ballast.app"), homeDirectory: home))
        #expect(LoginItem.isInstalledInApplications(URL(filePath: "/Users/example/Applications/Ballast.app", directoryHint: .isDirectory), homeDirectory: home))
        #expect(!LoginItem.isInstalledInApplications(URL(filePath: "/tmp/Applications/Ballast.app"), homeDirectory: home))
        #expect(!LoginItem.isInstalledInApplications(URL(filePath: "/Users/example/Downloads/Ballast.app"), homeDirectory: home))
        #expect(!LoginItem.isInstalledInApplications(URL(filePath: "/Users/example/Library/Developer/Xcode/DerivedData/Ballast.app"), homeDirectory: home))
    }
}
