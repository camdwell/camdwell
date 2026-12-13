#if canImport(XCTest)
import XCTest
@testable import CamKit

final class MonitorModeTests: XCTestCase {
    /// Walls take turns in order and go round; one wall alone has nowhere to go.
    func testNextWallGoesRound() {
        let walls = ["Home", "Shop", "Yard"]
        XCTAssertEqual(MonitorMode.next(after: "Home", in: walls), "Shop")
        XCTAssertEqual(MonitorMode.next(after: "Shop", in: walls), "Yard")
        XCTAssertEqual(MonitorMode.next(after: "Yard", in: walls), "Home")
        XCTAssertNil(MonitorMode.next(after: "Home", in: ["Home"]))
        XCTAssertNil(MonitorMode.next(after: "Home", in: []))
    }

    /// A wall that has gone (its last camera was moved away) gives way to the first wall there is.
    func testNextWallWhenCurrentIsGone() {
        XCTAssertEqual(MonitorMode.next(after: "Gone", in: ["Home", "Shop"]), "Home")
        XCTAssertEqual(MonitorMode.next(after: "Gone", in: ["Shop"]), "Shop")
    }

    /// The wall changes after its turn, never when turns are off, and not while someone is using the screen.
    func testDueWaitsForTurnAndForTouch() {
        XCTAssertFalse(MonitorMode.due(now: 1000, shown: 0, touched: 0, every: 0))
        XCTAssertFalse(MonitorMode.due(now: 14.9, shown: 0, touched: -100, every: 15))
        XCTAssertTrue(MonitorMode.due(now: 15, shown: 0, touched: -100, every: 15))
        // a short turn still leaves a wall alone for touchHold after a touch
        XCTAssertFalse(MonitorMode.due(now: 100, shown: 0, touched: 100 - MonitorMode.touchHold + 1, every: 15))
        XCTAssertTrue(MonitorMode.due(now: 100, shown: 0, touched: 100 - MonitorMode.touchHold, every: 15))
        // a long turn starts again from the touch
        XCTAssertFalse(MonitorMode.due(now: 400, shown: 0, touched: 200, every: 300))
        XCTAssertTrue(MonitorMode.due(now: 500, shown: 0, touched: 200, every: 300))
    }

    func testButtonsHideAfterAPause() {
        XCTAssertFalse(MonitorMode.hidden(now: 10, touched: 10 - MonitorMode.hideAfter + 0.1))
        XCTAssertTrue(MonitorMode.hidden(now: 10, touched: 10 - MonitorMode.hideAfter))
    }

    /// A night that crosses midnight, one that does not, and none at all.
    func testNight() {
        let ten = 22 * 60, six = 6 * 60
        XCTAssertTrue(MonitorMode.isNight(minute: ten, from: ten, to: six))             // its first minute
        XCTAssertTrue(MonitorMode.isNight(minute: 23 * 60 + 59, from: ten, to: six))
        XCTAssertTrue(MonitorMode.isNight(minute: 0, from: ten, to: six))
        XCTAssertTrue(MonitorMode.isNight(minute: six - 1, from: ten, to: six))
        XCTAssertFalse(MonitorMode.isNight(minute: six, from: ten, to: six))            // its last minute is day
        XCTAssertFalse(MonitorMode.isNight(minute: 12 * 60, from: ten, to: six))
        XCTAssertFalse(MonitorMode.isNight(minute: ten - 1, from: ten, to: six))
        // an afternoon rest, inside one day
        XCTAssertTrue(MonitorMode.isNight(minute: 13 * 60, from: 12 * 60, to: 14 * 60))
        XCTAssertFalse(MonitorMode.isNight(minute: 14 * 60, from: 12 * 60, to: 14 * 60))
        XCTAssertFalse(MonitorMode.isNight(minute: 11 * 60, from: 12 * 60, to: 14 * 60))
        // from and to the same: never
        for m in stride(from: 0, to: 1440, by: 97) { XCTAssertFalse(MonitorMode.isNight(minute: m, from: 300, to: 300)) }
        // values outside a day are brought into it
        XCTAssertTrue(MonitorMode.isNight(minute: 1440 + 30, from: ten, to: six))
        XCTAssertTrue(MonitorMode.isNight(minute: -30, from: ten, to: six))
    }

    /// A touch at night brings the person's own brightness back for a while.
    func testTouchLiftsDimming() {
        let ten = 22 * 60, six = 6 * 60
        XCTAssertTrue(MonitorMode.dimNow(minute: 0, from: ten, to: six, now: 1000, touched: 0))
        XCTAssertFalse(MonitorMode.dimNow(minute: 0, from: ten, to: six, now: 1000, touched: 1000 - MonitorMode.touchLight + 1))
        XCTAssertTrue(MonitorMode.dimNow(minute: 0, from: ten, to: six, now: 1000, touched: 1000 - MonitorMode.touchLight))
        XCTAssertFalse(MonitorMode.dimNow(minute: 12 * 60, from: ten, to: six, now: 1000, touched: 0))
    }

    /// The minute of the day follows the person's own clock, not UTC's.
    func testMinuteUsesOwnClock() {
        let d = Date(timeIntervalSince1970: 86_400 * 20_000 + 23 * 3600 + 5 * 60)       // 23:05 UTC
        XCTAssertEqual(MonitorMode.minute(d, in: TimeZone(secondsFromGMT: 0)!), 23 * 60 + 5)
        XCTAssertEqual(MonitorMode.minute(d, in: TimeZone(secondsFromGMT: 2 * 3600)!), 65)
        XCTAssertEqual(MonitorMode.minute(d, in: TimeZone(secondsFromGMT: -5 * 3600)!), 18 * 60 + 5)
        XCTAssertEqual(MonitorMode.clock(22 * 60 + 5), "22:05")
        XCTAssertEqual(MonitorMode.clock(1440), "00:00")
    }

    /// Dimming remembers the brightness the person had and puts exactly that back.
    func testDimmerPutsBrightnessBack() {
        var d = Dimmer()
        XCTAssertNil(d.step(dim: false, level: 0.1, screen: 0.8))       // day: nothing to do
        XCTAssertEqual(d.step(dim: true, level: 0.1, screen: 0.8), 0.1)
        XCTAssertEqual(d.own, 0.8)
        XCTAssertNil(d.step(dim: true, level: 0.1, screen: 0.1))        // still night: left alone
        XCTAssertEqual(d.step(dim: false, level: 0.1, screen: 0.1), 0.8)
        XCTAssertNil(d.own)
        XCTAssertNil(d.step(dim: false, level: 0.1, screen: 0.8))       // and only once
    }

    /// A screen already darker than the night level is not made brighter, and is not changed in the morning either.
    func testDimmerNeverBrightens() {
        var d = Dimmer()
        XCTAssertNil(d.step(dim: true, level: 0.2, screen: 0.05))
        XCTAssertEqual(d.own, 0.05)
        XCTAssertNil(d.step(dim: false, level: 0.2, screen: 0.05))
        XCTAssertNil(d.own)
    }

    /// While dimmed, a change the person makes is theirs; the morning still brings back what they had before the night.
    func testDimmerLeavesOwnChangesAloneWhileDimmed() {
        var d = Dimmer()
        XCTAssertEqual(d.step(dim: true, level: 0.1, screen: 0.7), 0.1)
        XCTAssertNil(d.step(dim: true, level: 0.1, screen: 0.4))        // they turned it up in the night
        XCTAssertNil(d.step(dim: true, level: 0.3, screen: 0.4))        // nor does a new level move it mid-night
        XCTAssertEqual(d.step(dim: false, level: 0.1, screen: 0.4), 0.7)
    }

    /// A level outside 0...1 is brought inside it.
    func testDimmerClampsLevel() {
        var d = Dimmer()
        XCTAssertEqual(d.step(dim: true, level: -1, screen: 0.5), 0)
        var e = Dimmer()
        XCTAssertNil(e.step(dim: true, level: 3, screen: 0.5))
    }
}
#endif
