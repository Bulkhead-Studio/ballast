// FeatureSelectionTests — Check real module changes through setup and settings.
// INVARIANT: All tests use only a disposable simulator and leave platform permissions untouched.
// WHY: Selecting just points must remove the rest of the app and still offer a way back.
#if targetEnvironment(simulator)
import XCTest

@MainActor
final class FeatureSelectionTests: XCTestCase {
    private func toggle(_ label: String, on app: XCUIApplication) throws {
        let control = app.switches[label].firstMatch
        XCTAssertTrue(control.waitForExistence(timeout: 4), "Missing switch " + label)
        control.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
    }

    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testAfterWorkoutIsIndependentOfAI() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-ballast.hasSeenWelcome", "YES"]
        app.launch()
        defer { app.terminate() }
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        settings.tap()
        let ai = app.switches["ai.master"].firstMatch
        XCTAssertTrue(ai.waitForExistence(timeout: 4))
        if ai.value as? String == "1" { try toggle("ai.master", on: app) }
        let link = app.buttons["Automations and diagnostics"]
        XCTAssertTrue(link.waitForExistence(timeout: 4))
        link.tap()
        XCTAssertFalse(app.switches["Review my programme"].firstMatch.exists)
        try toggle("Send a webhook", on: app)
        let delivery = app.switches["Delivery enabled"].firstMatch
        XCTAssertTrue(delivery.waitForExistence(timeout: 5))
        XCTAssertEqual(delivery.value as? String, "0")
        XCTAssertTrue(app.secureTextFields["Private HTTPS webhook URL"].exists)
        capture("Finish settings", app)
        try toggle("Send a webhook", on: app)
        XCTAssertTrue(delivery.waitForNonExistence(timeout: 5))
    }

    func testPointsOnlyPersistsAndCanReturnToTraining() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-ballast.hasSeenWelcome", "NO"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["Dismiss Welcome Guide"].waitForExistence(timeout: 8))
        for label in ["Strength", "Running", "Recovery and sleep"] { try toggle(label, on: app) }
        let picker = app.descendants(matching: .any)["features.nutrition"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 4))
        picker.coordinate(withNormalizedOffset: CGVector(dx: 0.86, dy: 0.5)).tap()
        app.descendants(matching: .any)["Points"].firstMatch.tap()
        let next = app.buttons["Continue"]
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        XCTAssertTrue(next.isEnabled)
        next.tap()
        let settings = app.buttons["Ballast settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        XCTAssertFalse(app.buttons["Connect Apple Health"].exists)
        app.terminate()
        app.launchArguments = ["-ballast.hasSeenWelcome", "YES"]
        app.launch()
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        capture("Points only", app)
        settings.tap()
        let features = app.buttons["Features"]
        XCTAssertTrue(features.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["Reconnect Apple Health"].exists)
        features.tap()
        for label in ["Strength", "Running", "Recovery and sleep"] { try toggle(label, on: app) }
        picker.coordinate(withNormalizedOffset: CGVector(dx: 0.86, dy: 0.5)).tap()
        app.descendants(matching: .any)["Off"].firstMatch.tap()
        app.buttons["Save"].firstMatch.tap()
        XCTAssertTrue(app.tabBars.buttons["Train"].waitForExistence(timeout: 8))
    }
}
#endif
