// RippleViewTests — Exercise the menu with isolated grants and a synthetic clock.
// INVARIANT: Neither opening settings nor changing the local pause claims a successful refresh.
// WHY: Layout and selection should be testable without connecting to any real agent.
import XCTest
import SwiftUI
import ServiceManagement
import BulkheadHealth
@testable import BallastMac

@MainActor
final class RippleViewTests: XCTestCase {
    func testControls() async {
        let model = RippleModel(fixture: true)
        let stamp = model.status.lastSync
        XCTAssertEqual(model.label, "2 agents allowed")
        model.togglePause()
        XCTAssertFalse(model.canUse)
        XCTAssertEqual(model.label, "Agent access paused")
        model.togglePause()
        XCTAssertTrue(model.canUse)
        XCTAssertEqual(model.status.lastSync, stamp)
        model.status.request = UUID()
        XCTAssertEqual(model.status.lastSync, stamp)
        model.status.enabled = false
        XCTAssertFalse(model.canUse)
        model.status.link = .unpaired
        XCTAssertNil(model.status.active)
    }

    func testAnotherSessionInvalidatesOutstandingCalls() {
        let gate = AccessGate()
        XCTAssertNil(gate.ticket)
        gate.setOpen(true)
        let first = gate.ticket
        XCTAssertNotNil(first)
        gate.setOpen(false)
        XCTAssertNil(gate.ticket)
        gate.setOpen(true)
        XCTAssertNotEqual(gate.ticket, first)
    }

    func testNativePopoverButtons() async throws {
        let model = RippleModel(fixture: true)
        let view = NSHostingView(rootView: RippleView(model: model))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: view.fittingSize),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        window.alphaValue = 0
        window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await Task.sleep(for: .milliseconds(150))
        // Deliver events directly to this test window, without moving the system pointer.
        func click(_ x: CGFloat, _ y: CGFloat) async throws {
            let point = view.convert(NSPoint(x: x, y: view.isFlipped ? y : view.bounds.height - y), to: nil)
            for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                window.sendEvent(event)
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        try await click(215, 28)
        XCTAssertTrue(model.paused)
        try await click(215, 28)
        XCTAssertFalse(model.paused)
        try await click(254, 100)
        XCTAssertNotNil(model.receipt)
        try await click(248, 28)
        XCTAssertGreaterThan(view.fittingSize.height, 200)
    }

    func testPopoverInBothAppearances() throws {
        let model = RippleModel(fixture: true)
        for dark in [false, true] {
            for page: RippleView.Page in [.home, .settings, .agents, .clients, .afterRun] {
                let view = NSHostingView(rootView: RippleView(model: model, page: page)
                    .environment(\.colorScheme, dark ? .dark : .light))
                view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                view.setFrameSize(view.fittingSize)
                view.layoutSubtreeIfNeeded()
                XCTAssertEqual(view.bounds.width, 280, accuracy: 1)
                XCTAssertGreaterThan(view.bounds.height, 120)
                XCTAssertLessThan(view.bounds.height, 350)
                let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                let shot = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                let attachment = XCTAttachment(data: shot, uniformTypeIdentifier: "public.png")
                attachment.name = "Ripple-\(dark ? "dark" : "light")-\(page).png"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }

    func testLoginWarningSurfacesFitPopoverBounds() {
        let cases: [(SMAppService.Status, Bool)] = [
            (.notRegistered, true),
            (.requiresApproval, true),
            (.notFound, false)
        ]
        for (status, installed) in cases {
            let model = RippleModel(fixture: true, loginItem: LoginItem.fixture(status: status, isInstalled: installed))
            for page: RippleView.Page in [.home, .settings, .clients] {
                let view = NSHostingView(rootView: RippleView(model: model, page: page))
                view.setFrameSize(view.fittingSize)
                view.layoutSubtreeIfNeeded()
                XCTAssertEqual(view.bounds.width, 280, accuracy: 1)
                XCTAssertGreaterThan(view.bounds.height, 120)
                XCTAssertLessThan(view.bounds.height, 350)
            }
            let onboarding = NSHostingView(rootView: RippleView(model: model, firstLaunch: true))
            XCTAssertEqual(onboarding.fittingSize.width, 280, accuracy: 1)
            XCTAssertLessThan(onboarding.fittingSize.height, 320)
        }
    }
}
