// StatusAccessTests — Walk the private access controls on a disposable simulator.
// INVARIANT: No Health authorization or network account is needed.
// WHY: A synthetic agent can be granted status access and revoked in one visit.
#if targetEnvironment(simulator)
import XCTest

@MainActor
final class StatusAccessTests: XCTestCase {
    func testPrivateStatusGrant() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-ballast.hasSeenWelcome", "YES"]
        app.launch()
        defer { app.terminate() }
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        settings.tap()
        let bridge = app.buttons["Agent Bridge & Diagnostics"]
        // Form rows are created lazily on smaller screens.
        if !bridge.waitForExistence(timeout: 1) || !bridge.isHittable { app.swipeUp() }
        XCTAssertTrue(bridge.waitForExistence(timeout: 5))
        bridge.tap()
        let link = app.buttons["Change Status Access"]
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        link.tap()
        let field = app.textFields["Agent ID"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let allow = app.buttons["Allow for 24 Hours"]
        XCTAssertFalse(allow.isEnabled)
        field.tap()
        field.typeText("demo")
        allow.tap()
        let confirm = app.buttons["Allow Status Checks"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 3))
        confirm.tap()
        let revoke = app.buttons["Revoke demo"]
        XCTAssertTrue(revoke.waitForExistence(timeout: 5))
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "Synthetic status access"
        capture.lifetime = .keepAlways
        add(capture)
        revoke.tap()
        XCTAssertTrue(revoke.waitForNonExistence(timeout: 5))
    }
}
#endif
