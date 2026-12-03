import XCTest

/// Touches on the large view of a camera, made the way a finger makes them. They need a simulator whose wall has at
/// least two cameras that play (the demonstration cameras will do), and are run with the CamdwellUI scheme.
final class LargeViewTests: XCTestCase {
    private func open() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--dev-skip", "--dev-enlarge", "0"]
        app.launch()
        XCTAssertTrue(app.buttons["Back to all cameras"].waitForExistence(timeout: 25), "the large view did not open")
        sleep(8)                                  // the picture is playing by now
        return app
    }
    private func picture(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Live picture from'")).firstMatch
    }
    private func wallIsBack(_ app: XCUIApplication) -> Bool { app.buttons["Settings"].waitForExistence(timeout: 5) && app.buttons["Settings"].isHittable }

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
}
