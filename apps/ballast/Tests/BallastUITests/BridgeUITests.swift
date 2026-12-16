// BridgeUITests — Exercise Open water without requiring Health or Watch access.
// INVARIANT: Reading the home screen must never enable sharing.
// WHY: Every permission and the full schedule must remain reachable from the single screen.
import XCTest

final class BridgeUITests: XCTestCase {
    @MainActor func testSingleScreenAndAccess() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.buttons["bridge.activity"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.buttons["bridge.sync"].isHittable)
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        XCTAssertFalse(app.switches["bridge.mcp"].exists)
        app.buttons["bridge.access"].tap()
        XCTAssertTrue(app.navigationBars["Agent access"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.switches["bridge.mcp"].exists)
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["bridge.activity"].tap()
        XCTAssertTrue(app.navigationBars["Activity"].waitForExistence(timeout: 4))
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["bridge.settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["bridge.health"].exists)
        XCTAssertTrue(app.buttons["bridge.watch"].exists)
        app.buttons["bridge.schedule"].tap()
        XCTAssertTrue(app.navigationBars["Watch schedule"].waitForExistence(timeout: 4))
        app.navigationBars.buttons.firstMatch.tap()
        let notifications = app.buttons["bridge.notifications"]
        if !notifications.isHittable { app.swipeUp() }
        notifications.tap()
        XCTAssertTrue(app.navigationBars["Workout notifications"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["bridge.afterRun.access"].isHittable)
        app.buttons["bridge.webhooks"].tap()
        XCTAssertTrue(app.navigationBars["HTTPS webhooks"].waitForExistence(timeout: 4))
    }
}
