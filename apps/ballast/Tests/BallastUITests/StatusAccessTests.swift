// StatusAccessTests — Exercise the single Ballast MCP toggle and optional approval gate on simulator.
// INVARIANT: No Health authorization or network account is needed.
// WHY: Enabling or disabling MCP should be one switch, with approval strictly optional (default off).
#if targetEnvironment(simulator)
import XCTest

@MainActor
final class StatusAccessTests: XCTestCase {
    private func openSettings() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-ballast.hasSeenWelcome", "YES"]
        app.launch()
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        settings.tap()
        return app
    }

    func testSingleMCPToggleAndOptionalApprovalPersist() {
        let app = openSettings()
        defer { app.terminate() }

        let master = app.switches["mcp.master"].firstMatch
        XCTAssertTrue(master.waitForExistence(timeout: 5))
        if master.value as? String == "0" {
            master.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        }

        let approval = app.switches["mcp.requireApproval"].firstMatch
        XCTAssertTrue(approval.waitForExistence(timeout: 5))
        XCTAssertEqual(approval.value as? String, "0")

        // Turning MCP off hides approval and persists across relaunch.
        master.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertTrue(approval.waitForNonExistence(timeout: 5))
        app.terminate()
        app.launch()
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        settings.tap()
        XCTAssertTrue(master.waitForExistence(timeout: 5))
        XCTAssertEqual(master.value as? String, "0")
        XCTAssertFalse(approval.exists)
    }
}
#endif
