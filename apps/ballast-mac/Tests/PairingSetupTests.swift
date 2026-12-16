// PairingSetupTests — Simulate first-use privacy prompts without changing real system settings.
// INVARIANT: The Mac cannot publish a code on denial or after a cancelled setup.
// WHY: Network.framework can stay waiting until the user responds to an alert.
import Network
import SwiftUI
import XCTest
import dnssd
@testable import BallastMac

@MainActor
final class PairingSetupTests: XCTestCase {
    private func waitFor(_ phase: PairingSetup.Phase, on setup: PairingSetup) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while setup.phase != phase, ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertEqual(setup.phase, phase)
    }

    func testMissingCloudStopsBeforeBonjourAndRetryCanPair() async {
        let setup = PairingSetup()
        var invites = 0
        setup.begin(cloud: { throw CocoaError(.fileReadNoPermission) }, browse: {
            XCTFail("Local Network requested before iCloud was available")
            return AsyncStream { $0.finish() }
        }) { invites += 1 }
        await waitFor(.cloudUnavailable, on: setup)
        XCTAssertEqual(invites, 0)
        setup.begin(cloud: {}, browse: { AsyncStream { $0.yield(.ready); $0.finish() } }) { invites += 1 }
        await waitFor(.ready, on: setup)
        XCTAssertEqual(invites, 1)
    }

    func testApprovalAfterPolicyWaitInvitesExactlyOnce() async {
        let setup = PairingSetup()
        let events = AsyncStream<NWBrowser.State>.makeStream()
        var invites = 0
        setup.begin(cloud: {}, browse: { events.stream }) { invites += 1 }
        XCTAssertEqual(setup.phase, .checkingCloud)
        await waitFor(.checkingNetwork, on: setup)
        events.continuation.yield(.waiting(.dns(DNSServiceErrorType(kDNSServiceErr_PolicyDenied))))
        await waitFor(.networkDenied, on: setup)
        XCTAssertEqual(invites, 0)
        events.continuation.yield(.ready)
        events.continuation.yield(.ready)
        events.continuation.finish()
        await waitFor(.ready, on: setup)
        XCTAssertEqual(invites, 1)
    }

    func testLateApprovalAfterCancelCannotPublishACode() async {
        let setup = PairingSetup()
        let events = AsyncStream<NWBrowser.State>.makeStream()
        setup.begin(cloud: {}, browse: { events.stream }) { XCTFail("Cancelled invitation") }
        await waitFor(.checkingNetwork, on: setup)
        setup.stop()
        XCTAssertEqual(setup.phase, .intro)
        events.continuation.yield(.ready)
        events.continuation.finish()
        setup.begin(cloud: {}, browse: {
            AsyncStream { $0.yield(.failed(.posix(.ENETDOWN))); $0.finish() }
        }) { XCTFail("Invited while offline") }
        await waitFor(.networkUnavailable, on: setup)
    }

    func testPanelResizesForConfirmationAndKeepsThePairWhenClosed() async throws {
        let model = RippleModel(fixture: true)
        let connected = model.status
        model.status = BridgeStatus()
        model.setup.stop()
        let panel = PairingPanel.make(model)
        panel.alphaValue = 0
        panel.orderFront(nil)
        defer { panel.orderOut(nil) }
        let content = try XCTUnwrap(panel.contentView)
        let initial = content.bounds.size
        XCTAssertEqual(initial.width, 280, accuracy: 1)
        model.setup.resumeExistingLink()
        model.status = connected
        let deadline = ContinuousClock.now + .seconds(2)
        while content.bounds.height == initial.height, ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertLessThan(content.bounds.height, initial.height)
        XCTAssertEqual(content.bounds.height, content.fittingSize.height, accuracy: 1)
        panel.close()
        XCTAssertEqual(model.status.pairing, connected.pairing)
    }

    func testFirstRunAndRecoveryFitPanelAndMenu() async throws {
        let model = RippleModel(fixture: true)
        model.status = BridgeStatus()
        model.setup.stop()
        for phase: PairingSetup.Phase in [.intro, .cloudUnavailable, .networkDenied] {
            if phase == .cloudUnavailable {
                model.setup.begin(cloud: { throw CocoaError(.fileNoSuchFile) }) { XCTFail("Unexpected invite") }
            } else if phase == .networkDenied {
                model.setup.begin(cloud: {}, browse: {
                    AsyncStream { $0.yield(.failed(.dns(DNSServiceErrorType(kDNSServiceErr_PolicyDenied)))); $0.finish() }
                }) { XCTFail("Unexpected invite") }
            }
            await waitFor(phase, on: model.setup)
            for firstLaunch in [true, false] {
                let view = NSHostingView(rootView: RippleView(model: model, firstLaunch: firstLaunch))
                XCTAssertEqual(view.fittingSize.width, 280, accuracy: 1)
                XCTAssertGreaterThan(view.fittingSize.height, 220)
                XCTAssertLessThan(view.fittingSize.height, 430)
            }
        }
    }
}
