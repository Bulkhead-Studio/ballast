// LiftTests — Drive the real Train editor and set logger on a disposable simulator.
// INVARIANT: No fixture injection, Health permissions or physical devices.
// WHY: The active exercise and confirmed exceptions must survive process death.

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

    private func newLift(_ app: XCUIApplication, suffix: String) throws -> XCUIElement {
        app.launchArguments = ["-ballast.hasSeenWelcome", "YES", "-ballast.lift.includeHealth", "NO"]
        app.launch()
        try tap(app.tabBars.buttons["Train"])
        try tap(app.buttons["Add"])
        try tap(app.buttons["New Strength Session"])
        let field = app.textFields["Session Name"]
        try tap(field)
        field.typeText(suffix)
        try tap(app.buttons["Add Exercise"])
        return app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND NOT (label BEGINSWITH 'Start ')", suffix)).firstMatch
    }

    func testOpenLiftStartsWithoutTemplateAndFinishesOnce() throws {
        let app = XCUIApplication()
        defer { app.terminate() }
        app.launchArguments = ["-ballast.hasSeenWelcome", "YES", "-ballast.lift.includeHealth", "NO"]
        app.launch()
        try tap(app.tabBars.buttons["Train"])
        try tap(app.buttons["Add"])
        try tap(app.buttons["Start Empty Workout"])
        try tap(app.buttons["Strength Lift"])
        XCTAssertTrue(app.staticTexts["Ready to lift"].waitForExistence(timeout: 5))
        try tap(app.buttons["Add Exercise"])
        try tap(app.buttons["Pull-up"])
        // Exercise Hevy-style set type menu on the badge before logging.
        try tap(app.buttons["Set type for Set 1, Pull-up"])
        try tap(app.buttons["Failure (F)"])
        try tap(app.buttons["Log Set"])
        try tap(app.buttons["Add Set, Pull-up"])
        XCTAssertTrue(app.staticTexts["Set 2 of 4"].waitForExistence(timeout: 5))
        try tap(app.buttons["Add Exercise"])
        try tap(app.buttons["Dumbbell bench press"])
        XCTAssertTrue(app.buttons["Add Set, Dumbbell bench press"].waitForExistence(timeout: 5))
        capture("Live training")
        app.terminate()
        app.launch()
        XCTAssertTrue(app.staticTexts["Set 2 of 4"].waitForExistence(timeout: 12))
        try tap(app.buttons["Minimize Lift"])
        let resume = app.buttons["Resume Open Lift"]
        try tap(resume)
        XCTAssertTrue(app.staticTexts["Set 2 of 4"].waitForExistence(timeout: 5))
        try tap(app.buttons["Lift Options"])
        try tap(app.buttons["Finish Early"])
        try tap(app.buttons["Skip Remaining Sets and Finish"])
        let startPill = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Start '")).firstMatch
        XCTAssertTrue(startPill.waitForExistence(timeout: 5))
        XCTAssertFalse(resume.exists)
    }

    func testPlanAndResume() throws {
        let app = XCUIApplication()
        defer { app.terminate() }
        let session = try newLift(app, suffix: String(UUID().uuidString.prefix(6)))
        try tap(app.buttons["Push-up"])
        try tap(app.buttons["Add 1 Exercise"])
        try tap(app.buttons["Save"])
        reveal(session, in: app)
        try tap(session)
        try tap(app.buttons["Start Lift"])
        XCTAssertTrue(app.buttons["Log Set"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Logged"].exists)
        try tap(app.buttons["Exercise Options"])
        try tap(app.buttons["Swap Exercise"])
        try tap(app.navigationBars["Swap Remaining Sets"].buttons["Cancel"])
        XCTAssertTrue(app.staticTexts["Set 1 of 3"].exists)
        try tap(app.buttons["Log Set"])
        try tap(app.buttons["Exercise Options"])
        try tap(app.buttons["Skip Set"])
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["Log Set"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["Set 3 of 3"].waitForExistence(timeout: 5))
        capture("Recovered")
        try tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Set 1, Push-up'")).firstMatch)
        try tap(app.navigationBars["Correct Set"].buttons["Cancel"])
        XCTAssertTrue(app.staticTexts["Set 3 of 3"].exists)
        try tap(app.buttons["Log Set"])
        try tap(app.buttons["Finish Lift"])
        reveal(session, in: app)
        try tap(session)
        XCTAssertTrue(app.buttons["View Log"].waitForExistence(timeout: 5))
    }

    func testCreateCustomAndRestoreSkip() throws {
        let app = XCUIApplication()
        defer { app.terminate() }
        let session = try newLift(app, suffix: String(UUID().uuidString.prefix(6)))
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
        XCTAssertTrue(app.buttons["Start Lift"].waitForExistence(timeout: 5))
    }

    func testSkipAndRestoreOneWarmup() throws {
        let app = XCUIApplication()
        defer { app.terminate() }
        let session = try newLift(app, suffix: String(UUID().uuidString.prefix(6)))
        try tap(app.buttons["Push-up"])
        try tap(app.buttons["Add 1 Exercise"])
        try tap(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Push-up'")).firstMatch)
        try tap(app.buttons["Add Warm-Up"])
        try tap(app.navigationBars.buttons.element(boundBy: 0))
        try tap(app.buttons["Save"])
        reveal(session, in: app)
        try tap(session)
        try tap(app.buttons["Start Lift"])
        XCTAssertTrue(app.buttons["Set type for Warm-up 1, Push-up"].waitForExistence(timeout: 5))
        try tap(app.buttons["Exercise Options"])
        try tap(app.buttons["Skip Set"])
        XCTAssertTrue(app.staticTexts["Set 1 of 3"].waitForExistence(timeout: 5))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["Log Set"].waitForExistence(timeout: 12))
        let skipped = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Warm-up 1' AND label CONTAINS 'Skipped'")).firstMatch
        try tap(skipped)
        XCTAssertTrue(app.buttons["Set type for Warm-up 1, Push-up"].waitForExistence(timeout: 5))
        try tap(app.buttons["Exercise Options"])
        try tap(app.buttons["Skip Set"])
        try tap(app.buttons["Set type for Set 2, Push-up"])
        try tap(app.buttons["Skip Set"])
        XCTAssertTrue(app.staticTexts["Set 1 of 3"].exists)
        try tap(app.buttons["Log Set"])
        XCTAssertTrue(app.staticTexts["Set 3 of 3"].waitForExistence(timeout: 5))
        capture("Skipped warm-up and second set")
        try tap(app.buttons["Log Set"])
        try tap(app.buttons["Finish Lift"])
        reveal(session, in: app)
        try tap(session)
        XCTAssertTrue(app.buttons["View Log"].waitForExistence(timeout: 5))
    }

    func testGymAndEffort() throws {
        let app = XCUIApplication()
        defer { app.terminate() }
        let session = try newLift(app, suffix: String(UUID().uuidString.prefix(6)))
        let press = app.buttons["Dumbbell bench press"]
        XCTAssertTrue(press.waitForExistence(timeout: 5))
        capture("Picker")
        try tap(app.buttons["About Dumbbell bench press"])
        try tap(app.buttons["Add to Workout"])
        try tap(app.buttons["Add 1 Exercise"])
        try tap(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Dumbbell bench press'")).firstMatch)
        try tap(app.buttons["Gym Inventory (Optional)"])
        try tap(app.buttons["Add Station"])
        for (key, value) in [("Gym", "East"), ("Station name", "Rack"), ("Separate with spaces", "20 25")] {
            let input = app.textFields[key]
            try tap(input)
            input.typeText(value)
        }
        try tap(app.buttons["Done"])
        try tap(app.textFields["Load"])
        app.textFields["Load"].typeText("20")
        try tap(app.navigationBars.buttons.element(boundBy: 0))
        try tap(app.buttons["Save"])
        reveal(session, in: app)
        try tap(session)
        try tap(app.buttons["Start Lift"])
        try tap(app.buttons["Log Set"])
        XCTAssertTrue(app.staticTexts["Set 2 of 3"].waitForExistence(timeout: 5))
        capture("Active Set")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '8–10 reps'")).firstMatch.exists)
        let log = app.buttons["Log Set"]
        let adjust = app.buttons["Adjust Set 2, Dumbbell bench press"]
        let skip = app.buttons["Set type for Set 2, Dumbbell bench press"]
        let third = app.buttons["Log Set 3, Dumbbell bench press"]
        for action in [log, adjust, skip, third] {
            XCTAssertTrue(action.isHittable)
            XCTAssertGreaterThanOrEqual(action.frame.height, 44)
        }
        XCTAssertEqual(log.frame.midY, adjust.frame.midY, accuracy: 1)
        XCTAssertEqual(skip.frame.midY, adjust.frame.midY, accuracy: 1)
        XCTAssertEqual(log.frame.midX, third.frame.midX, accuracy: 1)
        try tap(app.buttons["Log Set"])
        try tap(app.buttons["Adjust Set 3, Dumbbell bench press"])
        try tap(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Actual effort'")).firstMatch)
        try tap(app.buttons["2 RIR"])
        try tap(app.navigationBars.buttons["Log Set"])
        try tap(app.buttons["Finish Lift"])
        XCTAssertTrue(app.staticTexts["One more rep within the range."].waitForExistence(timeout: 5))
        capture("Progression")
    }
}
#endif
