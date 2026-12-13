#if canImport(XCTest)
import XCTest
@testable import CamKit

final class FloatStateTests: XCTestCase {
    /// The window comes up and goes away in the order the system says it.
    func testComesAndGoes() {
        var f = FloatState()
        XCTAssertEqual(f.phase, .off); XCTAssertFalse(f.floating)
        f.willStart()
        XCTAssertEqual(f.phase, .starting); XCTAssertTrue(f.floating)
        f.didStart()
        XCTAssertEqual(f.phase, .on); XCTAssertTrue(f.floating)
        f.willStop()
        XCTAssertEqual(f.phase, .stopping); XCTAssertFalse(f.floating)
        XCTAssertFalse(f.didStop())
        XCTAssertEqual(f.phase, .off)
    }

    /// A window that could not start leaves nothing behind, and a stop that was never started changes nothing.
    func testFailureAndStrayStop() {
        var f = FloatState()
        f.willStart(); f.failed()
        XCTAssertEqual(f, FloatState())
        f.willStop()
        XCTAssertEqual(f.phase, .off)
    }

    /// Pause and play in the window: each is acted on once, and a window closed while paused says so.
    func testPauseAndPlay() {
        var f = FloatState()
        f.willStart(); f.didStart()
        XCTAssertFalse(f.setPlaying(true))              // it is playing already
        XCTAssertTrue(f.setPlaying(false)); XCTAssertTrue(f.paused)
        XCTAssertFalse(f.setPlaying(false))             // told twice
        XCTAssertTrue(f.setPlaying(true)); XCTAssertFalse(f.paused)
        f.setPlaying(false)
        f.willStop()
        XCTAssertTrue(f.didStop())                      // back in the app the picture should run again
        XCTAssertFalse(f.paused)
    }

    /// Leaving the app: a floating camera stays connected, one that may float by itself is given a moment, the rest let go.
    func testLeavingTheApp() {
        var f = FloatState()
        XCTAssertEqual(f.leaving(auto: false, live: true), .sleep)
        XCTAssertEqual(f.leaving(auto: true, live: false), .sleep)      // no picture to float
        XCTAssertEqual(f.leaving(auto: true, live: true), .wait)
        XCTAssertEqual(f.settled, .sleep)                               // the moment passed and it did not come up
        f.willStart()
        XCTAssertEqual(f.leaving(auto: false, live: true), .keep)
        XCTAssertEqual(f.settled, .keep)
        f.didStart()
        XCTAssertEqual(f.leaving(auto: false, live: false), .keep)      // paused in the window: still its camera
        f.willStop()
        XCTAssertEqual(f.leaving(auto: true, live: true), .sleep)       // on its way out: not started again
        f.didStop()
        XCTAssertEqual(f.leaving(auto: false, live: true), .sleep)
    }

    /// With the app set to lock when it is left, nothing floats by itself: the lock would leave a camera in view.
    func testNothingFloatsByItselfWhenTheAppLocks() {
        XCTAssertTrue(FloatState.byItself(setting: true, locks: false))
        XCTAssertFalse(FloatState.byItself(setting: true, locks: true))
        XCTAssertFalse(FloatState.byItself(setting: false, locks: false))
        XCTAssertFalse(FloatState.byItself(setting: false, locks: true))
    }
}
#endif
