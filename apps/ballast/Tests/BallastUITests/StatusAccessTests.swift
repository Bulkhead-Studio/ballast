// StatusAccessTests — Walk the private access controls on a disposable simulator.
// INVARIANT: No Health authorization or network account is needed.
// WHY: A synthetic agent can be granted status access and revoked in one visit.
#if targetEnvironment(simulator)
import XCTest

@MainActor
final class StatusAccessTests: XCTestCase {
    private func bridgeSettings() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-ballast.hasSeenWelcome", "YES"]
        app.launch()
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        settings.tap()
        let master = app.switches["ai.master"].firstMatch
        XCTAssertTrue(master.waitForExistence(timeout: 5))
        if master.value as? String == "0" { master.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap() }
        let external = app.switches["ai.external"].firstMatch
        XCTAssertTrue(external.waitForExistence(timeout: 5))
        if external.value as? String == "0" { external.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap() }
        XCTAssertTrue(app.buttons["Agents"].waitForExistence(timeout: 5))
        return app
    }

    func testMasterRemovesBothAgentPaths() {
        let app = bridgeSettings()
        defer { app.terminate() }
        let master = app.switches["ai.master"].firstMatch
        master.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["Agents"].waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Ask Ballast"].exists)
        XCTAssertFalse(app.switches["ai.external"].firstMatch.exists)
        app.terminate()
        app.launch()
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        XCTAssertTrue(master.waitForExistence(timeout: 5))
        XCTAssertEqual(master.value as? String, "0")
        XCTAssertFalse(app.buttons["Agents"].exists)
    }

    func testDelegatedAccessAndRevocation() throws {
        let app = bridgeSettings()
        defer { app.terminate() }
        let agents = app.buttons["Agents"]
        XCTAssertTrue(agents.waitForExistence(timeout: 5))
        agents.tap()
        let add = app.buttons["Add Agent"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        let name = app.textFields["Agent ID"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        let save = app.buttons["Save"]
        XCTAssertFalse(save.isEnabled)
        let preset = app.buttons["Allow All Except Medications"]
        XCTAssertTrue(preset.waitForExistence(timeout: 5))
        preset.tap()
        let route = app.switches["agent.privateAccess"].firstMatch
        XCTAssertEqual(route.value as? String, "0")
        name.tap()
        let fixture = "coach-" + String(UUID().uuidString.prefix(6))
        name.typeText(fixture)
        XCTAssertTrue(save.isEnabled)
        save.tap()
        let allow = app.buttons["Allow Access"]
        XCTAssertTrue(allow.waitForExistence(timeout: 5))
        allow.tap()
        let row = app.buttons["agent." + fixture]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let revoke = app.buttons["Revoke Access"]
        for _ in 0..<6 where !revoke.isHittable { app.swipeUp() }
        XCTAssertTrue(revoke.isHittable)
        revoke.tap()
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        XCTAssertFalse(row.exists)
    }

    func testPrivateStatusGrant() throws {
        let app = bridgeSettings()
        defer { app.terminate() }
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
