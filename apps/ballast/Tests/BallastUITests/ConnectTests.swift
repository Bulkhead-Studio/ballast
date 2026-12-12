// ConnectTests — Exercises both entry points on a fresh, signed iOS simulator.
// INVARIANT: Leave all Health sharing choices untouched and never run against a personal phone.
// WHY: A button label alone cannot prove the tap reached the system consent sheet.

#if targetEnvironment(simulator)
import XCTest

@MainActor
final class ConnectTests: XCTestCase {
    func testTodayConnectsWithoutOpeningWelcome() throws {
        try checkConnection(showWelcome: false)
    }

    func testWelcomeConnectsDirectly() throws {
        try checkConnection(showWelcome: true)
    }

    private func checkConnection(showWelcome: Bool) throws {
        let app = XCUIApplication()
        app.launchArguments = ["-ballast.hasSeenWelcome", showWelcome ? "NO" : "YES"]
        app.launch()
        defer { app.terminate() }

        let welcome = app.buttons["Dismiss Welcome Guide"]
        let buttons = app.buttons.matching(identifier: "Connect Apple Health")
        if showWelcome { XCTAssertTrue(welcome.waitForExistence(timeout: 5)) }
        XCTAssertTrue(buttons.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(welcome.exists, showWelcome)
        XCTAssertFalse(app.buttons["Explore With 35-Day Sample Data"].exists)
        // A sheet can expose both its button and the one behind it in the accessibility tree.
        let connect = try XCTUnwrap(buttons.allElementsBoundByIndex.first(where: { $0.isHittable }))
        connect.tap()
        XCTAssertTrue(app.buttons["UIA.Health.Allow.Button"].waitForExistence(timeout: 10))
        XCTAssertFalse(welcome.exists)
    }
}
#endif
