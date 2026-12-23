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
        let tiles = connect(app, to: host)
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

        app.buttons["live.alarm"].tap()
        let alarm = app.switches["alarm.on"].switches.firstMatch
        XCTAssertTrue(alarm.waitForExistence(timeout: 5))
        alarm.tap()
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"]
        if allow.waitForExistence(timeout: 3) { allow.tap() }
        XCTAssertTrue(app.buttons["alarm.test"].waitForExistence(timeout: 5))
        capture("7-alarm")
        app.switches["alarm.on"].switches.firstMatch.tap()
        XCTAssertTrue(app.buttons["alarm.test"].waitForNonExistence(timeout: 5))
        app.buttons["alarm.done"].tap()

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

    func testPlaysRecordings() throws {
        guard let host = ProcessInfo.processInfo.environment["SPYGLASS_SERVER"] else {
            throw XCTSkip("No server given")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        connect(app, to: host).firstMatch.tap()
        let recordings = app.buttons["live.recordings"]
        XCTAssertTrue(recordings.waitForExistence(timeout: 10))
        recordings.tap()

        let video = app.descendants(matching: .any)["playback.video"]
        XCTAssertTrue(video.waitForExistence(timeout: 5))
        waitFor("Playing", video)
        Thread.sleep(forTimeInterval: 2)
        capture("5-playback")

        // Drag back through time and hold, which should show a preview picture.
        let timeline = app.descendants(matching: .any)["playback.timeline"]
        let before = app.staticTexts["playback.time"].label
        let from = timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.6))
        let to = timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.6))
        from.press(forDuration: 0.1, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 1)
        waitFor("Playing", video)
        XCTAssertNotEqual(app.staticTexts["playback.time"].label, before)
        timeline.pinch(withScale: 0.3, velocity: -1)
        waitFor("Playing", video)
        Thread.sleep(forTimeInterval: 4)
        capture("6-scrubbed")

        app.buttons["playback.play"].tap()
        waitFor("Paused", video)
        app.buttons["playback.live"].tap()
        waitFor("Live", app.descendants(matching: .any)["live.video"])
    }

    @discardableResult
    private func connect(_ app: XCUIApplication, to host: String) -> XCUIElementQuery {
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
        return tiles
    }

    private func waitFor(_ value: String, _ element: XCUIElement) {
        wait(for: [expectation(
            for: NSPredicate(format: "value == %@", value), evaluatedWith: element
        )], timeout: 20)
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
