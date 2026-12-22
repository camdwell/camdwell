import XCTest

/// Touches on the large view of a camera, made the way a finger makes them. They need a simulator whose wall has at
/// least two cameras that play (the demonstration cameras will do), and are run with the CamdwellUI scheme.
final class LargeViewTests: XCTestCase {
    /// Every launch has the speaker off for that launch only: `-sound NO` overrides the saved setting and saves nothing,
    /// so a run never plays a camera out loud on the Mac, and never leaves the speaker on for the next run.
    private let quiet = ["-sound", "NO"]
    private func open() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--dev-demo", "--dev-skip", "--dev-enlarge", "0"] + quiet
        app.launch()
        XCTAssertTrue(app.buttons["Back to all cameras"].waitForExistence(timeout: 25), "the large view did not open")
        sleep(8)                                  // the picture is playing by now
        return app
    }
    private func picture(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Live picture from'")).firstMatch
    }
    private func wallIsBack(_ app: XCUIApplication) -> Bool { app.buttons["Settings"].waitForExistence(timeout: 5) && app.buttons["Settings"].isHittable }

    func testTimelineZoomAndSecondSteps() {
        let app = XCUIApplication()
        app.launchArguments = ["--dev-demo", "--dev-enlarge", "0", "--dev-timeline"] + quiet
        app.launch()
        let hour = app.buttons["Look back 1 hour"]
        XCTAssertTrue(hour.waitForExistence(timeout: 25))
        hour.tap()
        let detail = app.segmentedControls.buttons["1 min"]
        XCTAssertTrue(detail.waitForExistence(timeout: 5))
        detail.tap()
        XCTAssertTrue(app.buttons["Back 10 seconds"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Back 1 second"].exists)
        XCTAssertFalse(app.buttons["Forward 1 minute"].exists)
        XCTAssertEqual(app.buttons["Back 10 seconds"].frame.midY, app.buttons["Forward 10 seconds"].frame.midY, accuracy: 1)
        app.buttons["Back 10 seconds"].tap()
        app.buttons["Forward 10 seconds"].tap()
        app.segmentedControls.buttons["5 min"].tap()
        XCTAssertTrue(app.buttons["Forward 10 seconds"].exists)
        XCTAssertTrue(app.buttons["Forward 1 minute"].exists)
        XCTAssertEqual(app.buttons["Back 1 minute"].frame.midY, app.buttons["Forward 1 minute"].frame.midY, accuracy: 1)
        app.segmentedControls.buttons["Overview"].tap()
        XCTAssertTrue(app.buttons["Back 1 minute"].exists)
        app.buttons["Live"].tap()
        XCTAssertFalse(detail.exists)
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }

    /// A clip made with one touch of a length: the timeline enlarges to minutes, and dragging the end's handle, or a
    /// swipe up on its time, moves that end only.
    func testClipLengthsAndHandles() {
        let app = XCUIApplication()
        app.launchArguments = ["--dev-demo", "--dev-enlarge", "0", "--dev-timeline"] + quiet
        app.launch()
        let hour = app.buttons["Look back 1 hour"]
        XCTAssertTrue(hour.waitForExistence(timeout: 25))
        hour.tap()
        let two = app.buttons["Make the clip 2 minutes long"]
        XCTAssertTrue(two.waitForExistence(timeout: 5))
        while !two.isHittable { app.swipeUp() }
        two.tap()
        let start = app.buttons["clipStart"], end = app.buttons["clipEnd"]
        XCTAssertTrue(end.waitForExistence(timeout: 5))
        XCTAssertTrue(app.segmentedControls.buttons["10 min"].isSelected)
        XCTAssertTrue(app.staticTexts["The clip is 2 minutes long"].exists)
        XCTAssertTrue(app.buttons["Save the clip to Photos"].isHittable, "the clip's buttons are not on screen with the timeline")
        XCTAssertTrue(two.isHittable)
        sleep(1)
        shot("clip 2 min")
        // the handle hangs under the strip, to the right of the clip's end (two of ten minutes, in the middle)
        let picker = app.segmentedControls.firstMatch.frame, from = start.value as? String, to = end.value as? String
        let strip = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Recording timeline'")).firstMatch.frame
        let at = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: picker.minX + picker.width * 0.6 + 20, dy: strip.maxY + 16))
        at.press(forDuration: 0.1, thenDragTo: at.withOffset(CGVector(dx: picker.width * 0.1, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertNotEqual(end.value as? String, to)
        XCTAssertEqual(start.value as? String, from)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'The clip is 3 minutes' OR label BEGINSWITH 'The clip is 2 minutes 5'")).firstMatch.exists)
        shot("clip end dragged")
        app.buttons["Make the clip 10 minutes long"].tap()
        XCTAssertTrue(app.staticTexts["The clip is 10 minutes long"].waitForExistence(timeout: 3))
        shot("clip 10 min")
        start.tap()
        app.segmentedControls.buttons["1 min"].tap()
        shot("clip start at 1 min")
        app.buttons["Clear the clip marks"].tap()
        XCTAssertFalse(end.exists)
        app.segmentedControls.buttons["5 min"].tap()
        shot("5 min, no clip")
    }

    /// At the largest text size nothing is wider than the screen, with a recording playing and a clip marked.
    func testClipAtTheLargestTextSize() {
        let app = XCUIApplication()
        app.launchArguments = ["--dev-demo", "--dev-enlarge", "0", "--dev-timeline", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] + quiet
        app.launch()
        let hour = app.buttons["Look back 1 hour"], wide = app.windows.firstMatch.frame
        XCTAssertTrue(hour.waitForExistence(timeout: 25))
        // moves the controls by hand, well below the picture, until the button can be touched
        func show(_ b: XCUIElement) {
            let low = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.995, dy: 0.93))      // (at the very edge, where nothing takes a drag)
            for _ in 0..<14 where !(b.exists && b.isHittable && b.frame.maxY < wide.maxY - 20) {
                low.press(forDuration: 0.05, thenDragTo: low.withOffset(CGVector(dx: 0, dy: -wide.height * 0.22)), withVelocity: .slow, thenHoldForDuration: 0.2)
            }
            XCTAssertTrue(b.isHittable, "\(b) is out of reach")
        }
        func fits(_ b: XCUIElement) { XCTAssertTrue(b.frame.minX >= 0 && b.frame.maxX <= wide.maxX, "\(b.label): \(b.frame) in \(wide)") }
        show(hour); hour.tap()
        let live = app.buttons["Live"]
        show(live); fits(live); fits(app.buttons["Pause the recording"])
        XCTAssertLessThan(live.frame.height, 100, "Live is broken over several lines")
        shot("largest: playing")
        let two = app.buttons["Make the clip 2 minutes long"]
        show(two); two.tap(); sleep(1)
        shot("largest: strip")
        for b in [app.buttons["clipStart"], app.buttons["clipEnd"]] { show(b); fits(b) }
        shot("largest: times")
    }

    /// A purchase begun on Camdwell's App Store page opens the purchase screen, over whatever was open.
    func testPurchaseBegunInTheAppStoreOpensItsScreen() {
        let app = XCUIApplication()
        app.launchArguments = ["--dev-demo", "--dev-enlarge", "0", "--dev-intent", "8"] + quiet
        app.launch()
        XCTAssertTrue(app.buttons["Restore an Earlier Purchase"].waitForExistence(timeout: 25))
        shot("purchase screen")
        app.buttons["Close"].tap()
        XCTAssertTrue(wallIsBack(app))
    }

    /// The speed menu and the two picture-step buttons beside Pause, on the demonstration's stand-in recording.
    func testSpeedMenuAndPictureSteps() {
        let app = XCUIApplication()
        app.launchArguments = ["--dev-demo", "--dev-enlarge", "0", "--dev-timeline"] + quiet
        app.launch()
        let hour = app.buttons["Look back 1 hour"]
        XCTAssertTrue(hour.waitForExistence(timeout: 25))
        // live: nothing to play faster or step through
        XCTAssertFalse(app.buttons["playbackSpeed"].exists)
        XCTAssertFalse(app.buttons["stepForward"].exists)
        hour.tap()
        let speed = app.buttons["playbackSpeed"], forward = app.buttons["stepForward"], back = app.buttons["stepBack"]
        XCTAssertTrue(speed.waitForExistence(timeout: 5))
        XCTAssertEqual(speed.value as? String, "normal speed")
        XCTAssertTrue(forward.exists && back.exists)
        XCTAssertTrue(forward.isHittable && back.isHittable && speed.isHittable)
        // one row with Pause, the back button left of the forward one, and room for a finger on each
        let pause = app.buttons["Pause the recording"]
        XCTAssertTrue(pause.exists)
        XCTAssertEqual(pause.frame.midY, speed.frame.midY, accuracy: 2)
        XCTAssertEqual(back.frame.midY, forward.frame.midY, accuracy: 1)
        XCTAssertLessThan(back.frame.maxX, forward.frame.minX + 1)
        XCTAssertEqual(forward.frame.height, pause.frame.height, accuracy: 1)
        XCTAssertGreaterThanOrEqual(forward.frame.width, 40)
        // a step holds the recording where it is
        forward.tap()
        let play = app.buttons["Play the recording on"]
        XCTAssertTrue(play.waitForExistence(timeout: 5), "stepping did not hold the recording")
        back.tap(); back.tap(); forward.tap()
        XCTAssertTrue(play.exists)
        // the speed is chosen from a menu, and said on the button
        speed.tap()
        let double = app.buttons["2×"]
        XCTAssertTrue(double.waitForExistence(timeout: 5), "the speed menu did not open")
        for label in ["¼×", "½×", "1× · Normal", "4×"] { XCTAssertTrue(app.buttons[label].exists, "no \(label) in the speed menu") }
        double.tap()
        XCTAssertTrue(speed.waitForExistence(timeout: 5))
        XCTAssertEqual(speed.value as? String, "2 times speed")
        XCTAssertTrue(speed.label.contains("Playback speed"))
        play.tap()
        XCTAssertTrue(pause.waitForExistence(timeout: 5))
        XCTAssertEqual(speed.value as? String, "2 times speed")
        // back to live: the speed is forgotten with the recording
        app.buttons["Live"].tap()
        XCTAssertFalse(speed.waitForExistence(timeout: 2))
        hour.tap()
        XCTAssertTrue(speed.waitForExistence(timeout: 5))
        XCTAssertEqual(speed.value as? String, "normal speed")
    }

    func test1_BackWhilePlaying() {
        let app = open()
        app.buttons["Back to all cameras"].tap()
        XCTAssertTrue(wallIsBack(app), "Back did nothing while the picture was playing")
    }
    func test2_BackWhileZoomed() {
        let app = open()
        let p = picture(app)
        XCTAssertTrue(p.exists, "no picture element")
        p.doubleTap(); sleep(1)
        app.buttons["Back to all cameras"].tap()
        XCTAssertTrue(wallIsBack(app), "Back did nothing with the picture zoomed")
    }
    func test3_BackAfterPinchAndDrag() {
        let app = open()
        let p = picture(app)
        p.pinch(withScale: 3, velocity: 2); sleep(1)
        p.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.1, thenDragTo: p.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
        sleep(1)
        app.buttons["Back to all cameras"].tap()
        XCTAssertTrue(wallIsBack(app), "Back did nothing after a pinch and a drag")
    }
    func test4_ControlsUnderAZoomedPicture() {
        let app = open()
        picture(app).doubleTap(); sleep(1)
        let snap = app.buttons["Snapshot"]
        XCTAssertTrue(snap.exists && snap.isHittable, "Snapshot cannot be reached under a zoomed picture")
        let sd = app.buttons["SD"]
        if sd.exists { sd.tap(); sleep(2); XCTAssertTrue(sd.isSelected, "SD was not chosen under a zoomed picture") }
    }
    func test5_SwipeStepsAndPullDownCloses() {
        let app = open()
        let first = app.staticTexts.element(boundBy: 0).label
        picture(app).swipeLeft(); sleep(3)
        XCTAssertTrue(app.buttons["Back to all cameras"].exists, "the large view closed on a sideways swipe")
        XCTAssertNotEqual(app.staticTexts.element(boundBy: 0).label, first, "a sideways swipe did not bring the next camera")
        picture(app).swipeRight(); sleep(3)
        XCTAssertEqual(app.staticTexts.element(boundBy: 0).label, first, "a swipe back did not return to the first camera")
        picture(app).swipeDown(); sleep(1)
        XCTAssertTrue(wallIsBack(app), "pulling the picture down did not close the view")
    }
    func test6_FullScreenKeepsAWayBack() {
        let app = open()
        app.buttons["Fill the screen with the picture"].tap(); sleep(2)
        picture(app).tap(); sleep(1)                          // hides the buttons over the picture
        XCTAssertFalse(app.buttons["Leave full screen"].exists, "a tap did not hide the buttons")
        let back = app.buttons["Back to all cameras"]
        XCTAssertTrue(back.exists && back.isHittable, "with the buttons hidden there is no way back")
        back.tap()
        XCTAssertTrue(wallIsBack(app), "Back did nothing in full screen with its buttons hidden")
    }
    func test7_FullScreenBackWithButtonsShown() {
        let app = open()
        app.buttons["Fill the screen with the picture"].tap(); sleep(2)
        app.buttons["Back to all cameras"].tap()
        XCTAssertTrue(wallIsBack(app), "Back did nothing in full screen with its buttons shown")
    }

    /// How bright the middle of the screen is, 0 (black) to 255: the picture is there, or it is not.
    private func middleBrightness() -> Double {
        guard let whole = XCUIScreen.main.screenshot().image.cgImage else { return -1 }
        let w = whole.width, h = whole.height
        guard let mid = whole.cropping(to: CGRect(x: w / 4, y: h / 4, width: w / 2, height: h / 2)) else { return -1 }
        let n = 32
        var px = [UInt8](repeating: 0, count: n * n * 4)
        guard let c = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return -1 }
        c.draw(mid, in: CGRect(x: 0, y: 0, width: n, height: n))
        var sum = 0
        for i in 0..<(n * n) { sum += Int(px[4 * i]) + Int(px[4 * i + 1]) + Int(px[4 * i + 2]) }
        return Double(sum) / Double(n * n * 3)
    }
    /// A phone turned on its side while a camera is shown large, and turned back: the picture stays (it once went black,
    /// because the layout changes and the view that was leaving kept the picture's layer).
    func test8_TurningThePhoneKeepsThePicture() {
        let app = XCUIApplication()
        app.launchArguments = ["--dev-demo", "--dev-enlarge", "0"] + quiet
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        defer { XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(app.buttons["Back to all cameras"].waitForExistence(timeout: 25), "the large view did not open")
        sleep(8)
        for (turn, name) in [(UIDeviceOrientation.landscapeLeft, "on its side"), (.portrait, "upright again"), (.landscapeRight, "on its other side"), (.portrait, "upright at the end")] {
            XCUIDevice.shared.orientation = turn
            sleep(4)
            let b = middleBrightness()
            print("claude-turn: \(name) middle brightness \(String(format: "%.1f", b))")
            XCTAssertGreaterThan(b, 12, "the picture is black with the phone \(name)")
        }
    }

    /// Every field of Add a Stream has a name of its own and keeps it once something is typed: VoiceOver reads the
    /// name and then the text, where a field named only by its grey example loses the name at the first letter.
    func testAddAStreamFieldsKeepTheirNames() {
        let app = XCUIApplication()
        app.launchArguments = ["--dev-demo", "--dev-panel", "stream"] + quiet
        app.launch()
        let name = app.textFields["Camera name"]
        XCTAssertTrue(name.waitForExistence(timeout: 15))
        XCTAssertTrue(app.textFields["Stream address"].exists)
        XCTAssertTrue(app.textFields["Lighter stream address for the wall, optional"].exists)
        XCTAssertTrue(app.textFields["Wall name"].exists)
        name.tap(); name.typeText("Gate")
        XCTAssertTrue(app.textFields["Camera name"].exists)
        XCTAssertEqual(app.textFields["Camera name"].value as? String, "Gate")
    }
}
