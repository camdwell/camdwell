// XCTest comes with Xcode only. With the command-line tools alone these tests are left out so that the
// swift-testing suites (Tests/FakeCameraTests) can still build and run.
#if canImport(XCTest)
import XCTest
@testable import CamKit

/// The rule that keeps live sound close behind the picture. Playback is modelled the way the player does it: every
/// piece that is queued is counted as played once its own length of time has passed, so the queue drains as time goes.
final class SoundBacklogTests: XCTestCase {
    let rate = 16000
    /// One millisecond is `rate / 1000` sample frames; time moves in steps of 20 ms.
    let tick = 320

    /// Steady sound: a 20 ms piece every 20 ms, with `backlog` already waiting, for `seconds`. Returns what was let go.
    @discardableResult
    private func steady(_ b: inout SoundBacklog, seconds: Double, backlog: Int = 0) -> Int {
        let before = b.late
        if backlog > 0 {
            // the backlog is already there when the stretch begins, not part of what is heard in it
            let live = b.live; b.live = false
            XCTAssertTrue(b.admit(backlog, rate: rate))
            b.live = live
        }
        for _ in 0..<Int(seconds * Double(rate) / Double(tick)) {
            _ = b.admit(tick, rate: rate)
            b.played(tick)                       // 20 ms of playing, whether or not this piece was queued
        }
        return b.late - before
    }

    func testSteadyBacklogIsTrimmedToAboutFiftyMilliseconds() {
        var b = SoundBacklog(live: true)
        steady(&b, seconds: 5, backlog: rate / 2)        // half a second behind
        XCTAssertGreaterThan(b.late, 0)
        XCTAssertTrue((rate * 3 / 100...rate * 7 / 100).contains(b.pending), "pending \(b.pending)")
        // and it stays there: nothing more is let go
        let late = b.late
        steady(&b, seconds: 10)
        XCTAssertEqual(b.late, late)
    }

    func testBurstySoundIsLeftAlone() {
        var b = SoundBacklog(live: true)
        // 0.4 s arrives in one piece every 0.4 s; the queue is full at each arrival and empty again before the next
        for step in 0..<(20 * rate / tick) {
            if step % (rate * 4 / 10 / tick) == 0 { XCTAssertTrue(b.admit(rate * 4 / 10, rate: rate)) }
            b.played(min(tick, b.pending))
        }
        XCTAssertEqual(b.late, 0)
        // clumps further apart than they are long: the queue sits at nothing for a while
        var c = SoundBacklog(live: true)
        for step in 0..<(20 * rate / tick) {
            if step % (rate / 2 / tick) == 0 { XCTAssertTrue(c.admit(rate * 4 / 10, rate: rate)) }
            c.played(min(tick, c.pending))
        }
        XCTAssertEqual(c.late, 0)
    }

    func testRecordedSoundIsNeverTrimmedBelowASecond() {
        var b = SoundBacklog(live: false)
        XCTAssertEqual(steady(&b, seconds: 10, backlog: rate * 99 / 100), 0)
        XCTAssertEqual(b.pending, rate * 99 / 100)
    }

    func testMoreThanASecondPendingIsAlwaysLetGo() {
        for live in [false, true] {
            var b = SoundBacklog(live: live)
            XCTAssertTrue(b.admit(rate + 1, rate: rate))     // nothing was waiting, so this joins
            XCTAssertFalse(b.admit(tick, rate: rate), "live \(live)")
            XCTAssertEqual(b.late, tick)
            XCTAssertEqual(b.pending, rate + 1)
            b.played(rate)                                   // once it has played down to a second or less, sound joins again
            XCTAssertTrue(b.admit(tick, rate: rate))
        }
    }

    func testSwitchingLiveStartsTheJudgingAgain() {
        var b = SoundBacklog(live: true)
        steady(&b, seconds: 1.8, backlog: rate / 2)          // 1.8 s heard: not yet two
        b.live = true                                        // no change, nothing forgotten
        b.live = false; b.live = true                        // changed twice: forgotten
        steady(&b, seconds: 0.5)                             // would have made two seconds, but the count began again
        XCTAssertEqual(b.late, 0)
        steady(&b, seconds: 2)                               // a whole stretch with 0.5 s never emptied: now it is trimmed
        XCTAssertGreaterThan(b.late, 0)

        // a catch-up in progress stops when the mode changes
        var c = SoundBacklog(live: true)
        steady(&c, seconds: 2.1, backlog: rate / 2)          // two seconds heard: dropping has begun
        XCTAssertGreaterThan(c.late, 0)
        let late = c.late
        c.live = false; c.live = true
        XCTAssertTrue(c.admit(tick, rate: rate))
        XCTAssertEqual(c.late, late)
    }

    func testClearAndEmptiedForgetWhatWasWaiting() {
        var b = SoundBacklog(live: true)
        XCTAssertTrue(b.admit(rate / 2, rate: rate))
        b.played(rate)                                       // more than was waiting: stops at nothing
        XCTAssertEqual(b.pending, 0)
        XCTAssertTrue(b.admit(rate / 2, rate: rate))
        b.emptied(); XCTAssertEqual(b.pending, 0)
        XCTAssertTrue(b.admit(rate / 2, rate: rate))
        b.clear(); XCTAssertEqual(b.pending, 0)
    }
}
#endif
