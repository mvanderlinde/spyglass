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
        // Every camera on the wall should come to life.
        let count = tiles.count
        wait(for: (0 ..< count).map {
            expectation(
                for: NSPredicate(format: "value == 'Live'"),
                evaluatedWith: tiles.element(boundBy: $0)
            )
        }, timeout: 40)
        capture("2-cameras")

        tiles.firstMatch.tap()
        let video = app.descendants(matching: .any)["live.video"]
        XCTAssertTrue(video.waitForExistence(timeout: 5))
        let live = expectation(for: NSPredicate(format: "value == 'Live'"), evaluatedWith: video)
        wait(for: [live], timeout: 15)
        app.buttons["live.sound"].tap()
        XCTAssertEqual(app.buttons["live.sound"].label, "Turn Sound Off")
        Thread.sleep(forTimeInterval: 8)
        XCTAssertEqual(video.value as? String, "Live", "Live video didn't keep playing")
        capture("3-live")

        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 8)
        app.activate()
        wait(for: [expectation(
            for: NSPredicate(format: "value == 'Live'"), evaluatedWith: video
        )], timeout: 10)
        XCTAssertEqual(app.buttons["live.sound"].label, "Turn Sound Off")

        app.navigationBars.buttons.firstMatch.tap()
        wait(for: [expectation(
            for: NSPredicate(format: "value == 'Live'"), evaluatedWith: tiles.firstMatch
        )], timeout: 20)

        // Make a layout, which should still be selected after a restart.
        app.buttons["wall.layouts"].tap()
        app.buttons["New Layout"].tap()
        let name = app.textFields["layout.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Test Wall")
        capture("4-editor")
        app.buttons["layout.save"].tap()
        XCTAssertTrue(app.navigationBars["Test Wall"].waitForExistence(timeout: 5))

        app.terminate()
        app.launch()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 20), "Server wasn't remembered")
        XCTAssertTrue(app.navigationBars["Test Wall"].exists, "Layout wasn't remembered")

        app.buttons["wall.layouts"].tap()
        app.buttons["Edit This Layout"].tap()
        app.buttons["Delete Layout"].firstMatch.tap()
        let confirm = app.buttons.matching(identifier: "Delete Layout")
        (0 ..< confirm.count).map(confirm.element(boundBy:)).last { $0.isHittable }?.tap()
        XCTAssertTrue(app.navigationBars["All Cameras"].waitForExistence(timeout: 5))
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
