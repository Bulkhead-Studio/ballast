// RippleUITests — Open the real menu bar extra with a synthetic, isolated phone state.
// INVARIANT: UI automation must never configure a real agent, iCloud pairing or login item.
// WHY: The system owns menu bar activation and popover dismissal.
import XCTest

@MainActor
final class RippleUITests: XCTestCase {
    func testPauseAndSettingsStayInPopover() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-RippleFixture"]
        app.launch()
        defer { app.terminate() }
        let icon = app.menuBars.menuBarItems.matching(NSPredicate(format: "title BEGINSWITH 'Ballast' OR label BEGINSWITH 'Ballast' OR identifier == 'ripple.menu'")).firstMatch
        XCTAssertTrue(icon.waitForExistence(timeout: 6))
        icon.click()
        let pause = app.buttons["ripple.pause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 4))
        pause.click()
        XCTAssertTrue(app.staticTexts["Agent access paused"].waitForExistence(timeout: 3))
        pause.click()
        app.buttons["ripple.settings"].click()
        XCTAssertTrue(app.buttons["ripple.open.afterRun"].waitForExistence(timeout: 3))
        app.buttons["ripple.back"].click()
        app.buttons["ripple.agents"].click()
        XCTAssertTrue(app.staticTexts["Codex"].waitForExistence(timeout: 3))
    }
}
