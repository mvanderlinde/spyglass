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
        // Only safe to press with the microphone blocked, or it would be heard at the other end.
        if ProcessInfo.processInfo.environment["SPYGLASS_MICROPHONE_BLOCKED"] != nil {
            let talk = app.buttons["live.talk"]
            XCTAssertTrue(talk.isHittable)
            XCTAssertGreaterThanOrEqual(app.buttons["live.recordings"].frame.minX, 0)
            XCTAssertLessThanOrEqual(app.buttons["live.alarm"].frame.maxX, app.frame.maxX)
            talk.press(forDuration: 1)
            let alert = app.alerts["Microphone Is Off"]
            XCTAssertTrue(alert.waitForExistence(timeout: 3))
            alert.buttons["Cancel"].tap()
            XCTAssertEqual(talk.label, "Talk")
        }

        app.buttons["live.alarm"].tap()
        let alarm = app.switches["alarm.on"].switches.firstMatch
        XCTAssertTrue(alarm.waitForExistence(timeout: 5))
        alarm.tap()
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"]
        if allow.waitForExistence(timeout: 3) { allow.tap() }
        let threshold = app.descendants(matching: .any)["alarm.seconds"].firstMatch
        XCTAssertTrue(threshold.waitForExistence(timeout: 5))
        capture("7-alarm")
        app.switches["alarm.on"].switches.firstMatch.tap()
        XCTAssertTrue(threshold.waitForNonExistence(timeout: 5))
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

    /// Runs Apple's own checks on each screen, and shows them all at the largest text size.
    func testAccessibility() throws {
        guard let host = ProcessInfo.processInfo.environment["SPYGLASS_SERVER"] else {
            throw XCTSkip("No server given")
        }
        let app = XCUIApplication()
        connect(app, to: host)
        app.terminate()
        app.launchArguments = [
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
        ]
        let tiles = connect(app, to: host)
        waitFor("Live", tiles.firstMatch)
        capture("a1-wall")
        try audit(app, "wall")

        app.buttons["Server"].firstMatch.tap()
        capture("a0-menu")
        app.buttons["Edit Connection"].tap()
        XCTAssertTrue(app.textFields["setup.address"].waitForExistence(timeout: 5))
        capture("a2-connection")
        XCTAssertTrue(app.buttons["setup.cancel"].exists)
        try audit(app, "connection")
        // The same address should connect again and bring the wall back.
        app.buttons["setup.connect"].tap()
        XCTAssertTrue(app.textFields["setup.address"].waitForNonExistence(timeout: 15))
        waitFor("Live", tiles.firstMatch)

        tiles.firstMatch.tap()
        waitFor("Live", app.descendants(matching: .any)["live.video"])
        capture("a3-live")
        try audit(app, "live")
        app.buttons["live.recordings"].tap()
        waitFor("Playing", app.descendants(matching: .any)["playback.video"])
        capture("a4-playback")
        try audit(app, "playback")
    }

    func testAboutCreditsTheMaker() throws {
        guard let host = ProcessInfo.processInfo.environment["SPYGLASS_SERVER"] else {
            throw XCTSkip("No server given")
        }
        let app = XCUIApplication()
        connect(app, to: host)
        app.buttons["Server"].firstMatch.tap()
        app.buttons["About Spyglass"].tap()
        let link = app.links["Bright Harbour Ventures"]
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        // Only the page itself, not the cameras behind it.
        let picture = XCTAttachment(screenshot: app.collectionViews.firstMatch.screenshot())
        picture.name = "c1-about"
        picture.lifetime = .keepAlways
        add(picture)
        link.tap()
        XCTAssertTrue(XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
            .wait(for: .runningForeground, timeout: 10))
    }

    /// Goes straight from one camera to another using the iPad sidebar.
    func testSidebar() throws {
        guard let host = ProcessInfo.processInfo.environment["SPYGLASS_SERVER"] else {
            throw XCTSkip("No server given")
        }
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("iPad only") }
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        connect(app, to: host)
        let rows = app.buttons
            .matching(NSPredicate(format: "identifier BEGINSWITH 'sidebar.'"))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 2)
        capture("b1-sidebar")

        let video = app.descendants(matching: .any)["live.video"]
        for index in 0 ..< min(rows.count, 2) {
            let name = rows.element(boundBy: index).label
            rows.element(boundBy: index).tap()
            wait(for: [expectation(
                for: NSPredicate(format: "label == %@ AND value == 'Live'", name),
                evaluatedWith: video
            )], timeout: 20)
        }
        capture("b2-camera")
        app.buttons["All Cameras"].firstMatch.tap()
        waitFor("Live", app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'camera.'")).firstMatch)
        capture("b3-wall")
    }

    private func audit(_ app: XCUIApplication, _ screen: String) throws {
        // Contrast can't be judged over moving video, and text over the video stops growing
        // on purpose before it covers the picture.
        var checks: XCUIAccessibilityAuditType = [
            .elementDetection, .hitRegion, .sufficientElementDescription, .textClipped, .trait,
        ]
        // On iPad this finds the dimmed wall behind the sheet, which is rightly out of reach.
        if screen == "connection" { checks.remove(.elementDetection) }
        try app.performAccessibilityAudit(for: checks) { issue in
            print("AUDIT \(screen): \(issue.compactDescription) | \(issue.element?.label ?? "-") | \(issue.detailedDescription)")
            return false
        }
    }

    /// Walks through the demo. Its cameras are drawings, so pictures of it can go anywhere.
    func testDemo() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let demo = app.buttons["setup.demo"]
        if !demo.waitForExistence(timeout: 5) { leave(app) }
        XCTAssertTrue(demo.waitForExistence(timeout: 5))
        show("d0-setup")
        demo.tap()

        let tiles = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'camera.'"))
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(tiles.count, 4)
        for index in 0 ..< 4 { waitFor("Live", tiles.element(boundBy: index)) }
        Thread.sleep(forTimeInterval: 1)
        show("d1-wall")

        app.descendants(matching: .any)["camera.garden"].tap()
        let video = app.descendants(matching: .any)["live.video"]
        waitFor("Live", video)
        app.buttons["live.sound"].tap()
        XCTAssertTrue(app.buttons["live.talk"].waitForExistence(timeout: 5))
        // Long enough to cover the loop starting again.
        Thread.sleep(forTimeInterval: 4)
        show("d2-live")
        Thread.sleep(forTimeInterval: 28)
        XCTAssertEqual(video.value as? String, "Live")

        app.buttons["live.recordings"].tap()
        waitFor("Playing", app.descendants(matching: .any)["playback.video"])
        Thread.sleep(forTimeInterval: 3)
        show("d3-recordings")

        // Still the demo after a restart, until it's left.
        app.terminate()
        app.launch()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 10))
        leave(app)
        XCTAssertTrue(demo.waitForExistence(timeout: 5))
    }

    /// The window opens only when asked, on the part of the picture that was zoomed in on.
    func testPictureInPicture() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let demo = app.buttons["setup.demo"]
        if !demo.waitForExistence(timeout: 5) { leave(app) }
        demo.tap()
        let garden = app.descendants(matching: .any)["camera.garden"]
        XCTAssertTrue(garden.waitForExistence(timeout: 10))
        garden.tap()
        let video = app.descendants(matching: .any)["live.video"]
        waitFor("Live", video)
        app.buttons["live.sound"].tap()
        Thread.sleep(forTimeInterval: 2)

        let window = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            .windows["Picture in Picture"]
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 4)
        XCTAssertFalse(window.exists)
        show("p1-home-without-asking")
        app.activate()
        waitFor("Live", video)

        let button = app.buttons["live.pip"]
        guard button.isEnabled else {
            leaveDemo(app)
            throw XCTSkip("No picture-in-picture here")
        }
        video.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)).doubleTap()
        Thread.sleep(forTimeInterval: 2)
        show("p2-zoomed")
        button.tap()
        XCTAssertTrue(window.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 2)
        show("p3-opened")
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 4)
        show("p4-home")
        XCTAssertTrue(window.exists)
        app.activate()
        Thread.sleep(forTimeInterval: 0.7)
        show("p5-returning")
        Thread.sleep(forTimeInterval: 4)
        show("p6-returned")
        XCTAssertFalse(window.exists)
        XCTAssertEqual(video.value as? String, "Live")
        leaveDemo(app)
    }

    /// Adds a real server beside the demo, goes back and forth, then removes it.
    func testSwitchesServers() throws {
        guard let host = ProcessInfo.processInfo.environment["SPYGLASS_SERVER"] else {
            throw XCTSkip("No server given")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let demo = app.buttons["setup.demo"]
        while !demo.waitForExistence(timeout: 5) { leave(app) }
        demo.tap()
        let garden = app.descendants(matching: .any)["camera.garden"]
        waitFor("Live", garden)

        app.buttons["Server"].firstMatch.tap()
        app.buttons["Add Server"].tap()
        let name = app.textFields["setup.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Real")
        app.textFields["setup.address"].tap()
        app.textFields["setup.address"].typeText(host)
        show("m1-add")
        app.buttons["setup.connect"].tap()
        XCTAssertTrue(garden.waitForNonExistence(timeout: 20))
        let tiles = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'camera.'"))
        waitFor("Live", tiles.firstMatch)

        app.buttons["Server"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Demo"].waitForExistence(timeout: 5))
        app.buttons["Demo"].tap()
        waitFor("Live", garden)
        app.buttons["Server"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 1)
        show("m2-menu")
        app.buttons["Real"].tap()
        XCTAssertTrue(garden.waitForNonExistence(timeout: 10))

        // A new name is saved without needing the server.
        app.buttons["Server"].firstMatch.tap()
        app.buttons["Edit Connection"].tap()
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("ly")
        XCTAssertEqual(app.buttons["setup.connect"].label, "Save")
        app.buttons["setup.connect"].tap()
        XCTAssertTrue(name.waitForNonExistence(timeout: 5))

        app.terminate()
        app.launch()
        waitFor("Live", tiles.firstMatch)
        XCTAssertFalse(garden.exists)
        app.buttons["Server"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Really"].waitForExistence(timeout: 5))
        app.buttons["Demo"].tap()
        waitFor("Live", garden)
        leave(app)
        XCTAssertTrue(garden.waitForNonExistence(timeout: 10))
        waitFor("Live", tiles.firstMatch)
        leave(app)
        XCTAssertTrue(demo.waitForExistence(timeout: 5))
    }

    /// Takes the App Store pictures, all of the demo's drawn cameras. `Tools/store-images.sh` runs it.
    func testStorePictures() throws {
        guard let zone = ProcessInfo.processInfo.environment["SPYGLASS_STORE_ZONE"] else {
            throw XCTSkip("Not taking App Store pictures")
        }
        continueAfterFailure = false
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        app.launchEnvironment["TZ"] = zone
        app.launch()
        let demo = app.buttons["setup.demo"]
        if !demo.waitForExistence(timeout: 5) { leave(app) }
        demo.tap()
        // Turning it any earlier makes the menu miss its tap.
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCUIDevice.shared.orientation = .landscapeLeft
            Thread.sleep(forTimeInterval: 2)
        }

        let tiles = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'camera.'"))
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 10))
        for index in 0 ..< 4 { waitFor("Live", tiles.element(boundBy: index)) }
        Thread.sleep(forTimeInterval: 3)
        show("s1-wall")

        let video = app.descendants(matching: .any)["live.video"]
        app.descendants(matching: .any)["camera.garden"].tap()
        waitFor("Live", video)
        app.buttons["live.sound"].tap()
        XCTAssertTrue(app.buttons["live.talk"].waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 3)
        show("s2-live")

        app.buttons["live.recordings"].tap()
        let playback = app.descendants(matching: .any)["playback.video"]
        waitFor("Playing", playback)
        let timeline = app.descendants(matching: .any)["playback.timeline"]
        let from = timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.6))
        let to = timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.6))
        from.press(forDuration: 0.1, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 1)
        waitFor("Playing", playback)
        Thread.sleep(forTimeInterval: 4)
        show("s3-recordings")

        app.terminate()
        app.launch()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 10))
        app.descendants(matching: .any)["camera.nursery"].tap()
        waitFor("Live", video)
        app.buttons["live.alarm"].tap()
        let isOn = app.switches["alarm.on"]
        XCTAssertTrue(isOn.waitForExistence(timeout: 5))
        if isOn.value as? String == "0" { isOn.switches.firstMatch.tap() }
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"]
        if allow.waitForExistence(timeout: 3) { allow.tap() }
        Thread.sleep(forTimeInterval: 2)
        show("s4-alarm")
        app.buttons["alarm.done"].tap()
        app.terminate()
        app.launch()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 10))
        leave(app)
    }

    /// The next test may need a real server's settings.
    private func leaveDemo(_ app: XCUIApplication) {
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["Server"].firstMatch.waitForExistence(timeout: 10))
        leave(app)
        XCTAssertTrue(app.buttons["setup.demo"].waitForExistence(timeout: 5))
    }

    private func leave(_ app: XCUIApplication) {
        app.buttons["Server"].firstMatch.tap()
        let names = NSPredicate(format: "label IN {'Leave Demo', 'Remove Server'}")
        app.buttons.matching(names).firstMatch.tap()
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label == 'Leave the demo?' OR label BEGINSWITH 'Remove '")
        ).firstMatch.waitForExistence(timeout: 5))
        app.buttons.matching(names).allElementsBoundByIndex.last { $0.isHittable }?.tap()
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

    /// Off unless asked for, because these show whatever the real cameras can see.
    private func capture(_ name: String) {
        guard ProcessInfo.processInfo.environment["SPYGLASS_SCREENSHOTS"] != nil else { return }
        show(name)
    }

    private func show(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
