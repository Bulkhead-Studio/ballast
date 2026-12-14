// LiftTests — Drive the real Train planner, Hevy handoff, Workout History, and unified Settings on a disposable simulator.
// INVARIANT: No fixture injection, Health permissions, live Hevy network calls, or physical devices.
// WHY: Proves Ballast's Option B Train, Session Detail, History, and Settings flows end-to-end on iOS Simulator.

#if targetEnvironment(simulator)
import XCTest

@MainActor
final class LiftTests: XCTestCase {
    private func tap(_ element: XCUIElement) throws {
        guard element.waitForExistence(timeout: 8) else {
            XCTFail("Missing \(element)")
            throw CocoaError(.userCancelled)
        }
        element.tap()
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<5 where !(element.waitForExistence(timeout: 1) && element.isHittable) {
            app.swipeUp()
        }
    }

    private func capture(_ title: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = title
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func newStrengthSession(_ app: XCUIApplication, suffix: String) throws -> XCUIElement {
        app.launchArguments = ["-ballast.hasSeenWelcome", "YES"]
        app.launch()
        try tap(app.tabBars.buttons["Train"])
        try tap(app.buttons["train.addMenu"])
        try tap(app.buttons["New Strength Session"])
        let field = app.textFields["Session Name"]
        try tap(field)
        field.typeText(suffix)
        try tap(app.buttons["Add Exercise"])
        return app.buttons.matching(NSPredicate(format: "label CONTAINS %@", suffix)).firstMatch
    }

    func testPlanStrengthSessionShowsHevyHandoffAndSurvivesRelaunch() throws {
        let app = XCUIApplication()
        defer { app.terminate() }
        let suffix = String(UUID().uuidString.prefix(6))
        let session = try newStrengthSession(app, suffix: suffix)
        try tap(app.buttons["Dumbbell bench press"])
        try tap(app.buttons["Add 1 Exercise"])
        try tap(app.buttons["Save"])
        reveal(session, in: app)
        try tap(session)
        XCTAssertTrue(app.buttons["Connect Hevy in Settings"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Dumbbell bench press"].waitForExistence(timeout: 5))
        capture("Strength Session Detail")

        app.terminate()
        app.launch()
        try tap(app.tabBars.buttons["Train"])
        reveal(session, in: app)
        try tap(session)
        XCTAssertTrue(app.staticTexts["Dumbbell bench press"].waitForExistence(timeout: 5))
    }

    func testCreateCustomExerciseAndSkipRestoreSession() throws {
        let app = XCUIApplication()
        defer { app.terminate() }
        let session = try newStrengthSession(app, suffix: String(UUID().uuidString.prefix(6)))
        let custom = "Press " + String(UUID().uuidString.prefix(6))
        try tap(app.buttons["Create Exercise"])
        try tap(app.textFields["Exercise Name"])
        app.textFields["Exercise Name"].typeText(custom)
        try tap(app.navigationBars["Custom Exercise"].buttons["Add"])
        try tap(app.buttons["Save"])
        reveal(session, in: app)
        try tap(session)
        XCTAssertTrue(app.staticTexts[custom].waitForExistence(timeout: 5))
        try tap(app.buttons["Skip Session"])
        try tap(app.buttons["Restore Session"])
        XCTAssertTrue(app.buttons["Skip Session"].waitForExistence(timeout: 5))
    }

    func testWorkoutHistoryAndUnifiedHevySettings() throws {
        let app = XCUIApplication()
        defer { app.terminate() }
        app.launchArguments = ["-ballast.hasSeenWelcome", "YES"]
        app.launch()

        // 1. Open dedicated Workout History from Train's top-right clock button.
        try tap(app.tabBars.buttons["Train"])
        try tap(app.buttons["Workout History"])
        XCTAssertTrue(app.navigationBars["Workout History"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Strength"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Cardio"].waitForExistence(timeout: 5))
        capture("Workout History")

        // 2. Navigate back and open unified Settings -> Hevy.
        try tap(app.navigationBars["Workout History"].buttons.element(boundBy: 0))
        try tap(app.buttons["Settings"])
        let hevyRow = app.buttons["settings.hevy"]
        XCTAssertTrue(hevyRow.waitForExistence(timeout: 5))
        hevyRow.tap()
        XCTAssertTrue(app.secureTextFields["hevy.apiKeyField"].waitForExistence(timeout: 5))
        let connectBtn = app.buttons["hevy.connectButton"]
        XCTAssertTrue(connectBtn.exists)
        XCTAssertFalse(connectBtn.isEnabled)
        capture("Hevy Settings")
    }

    func testGymStationAndCardioWorkoutKitSession() throws {
        let app = XCUIApplication()
        defer { app.terminate() }
        app.launchArguments = ["-ballast.hasSeenWelcome", "YES"]
        app.launch()

        try tap(app.tabBars.buttons["Train"])
        try tap(app.buttons["train.addMenu"])
        try tap(app.buttons["New Run"])
        let suffix = "Run " + String(UUID().uuidString.prefix(5))
        let field = app.textFields["Session Name"]
        try tap(field)
        field.typeText(suffix)
        try tap(app.buttons["Save"])

        let runCard = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", suffix)).firstMatch
        reveal(runCard, in: app)
        try tap(runCard)
        XCTAssertTrue(app.buttons["Preview & Send to Apple Watch"].waitForExistence(timeout: 5))
        capture("Cardio WorkoutKit Session")
    }
}
#endif
