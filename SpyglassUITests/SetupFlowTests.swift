import XCTest

/// Runs the real setup flow. Skipped unless `TEST_RUNNER_SPYGLASS_SERVER` is set.
@MainActor
final class SetupFlowTests: XCTestCase {
    func testConnectsShowsCamerasAndRemembersServer() throws {
        guard let host = ProcessInfo.processInfo.environment["SPYGLASS_SERVER"] else {
            throw XCTSkip("No server given")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()

        let address = app.textFields["setup.address"]
        if address.waitForExistence(timeout: 5) {
            capture("1-setup")
            address.tap()
            address.typeText(host)
            app.buttons["setup.connect"].tap()
        }

        let tiles = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'camera.'"))
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 20))
        let loaded = expectation(
            for: NSPredicate(format: "value == 'Snapshot'"), evaluatedWith: tiles.firstMatch
        )
        wait(for: [loaded], timeout: 20)
        capture("2-cameras")

        app.terminate()
        app.launch()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 20), "Server wasn't remembered")
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
