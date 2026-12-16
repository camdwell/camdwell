#if canImport(XCTest)
import XCTest
@testable import CamKit

final class PlaybackScaleTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    func testZoomKeepsPositionAndCoarseRange() {
        let p = now.addingTimeInterval(-86400)
        for (scale, span, step) in [(PlaybackScale.overview, 21600.0, 60), (.fiveMinutes, 300, 10), (.minute, 60, 10)] {
            let w = scale.window(hours: 6, position: p, now: now)
            XCTAssertEqual(w.end.timeIntervalSince(w.begin), span)
            XCTAssertEqual(scale.target(fraction: 0.5, begin: w.begin, end: w.end), p)
            XCTAssertEqual(scale.step, step)
        }
    }
    func testDragSnapsToSecondsWithinFrozenWindow() {
        let w = PlaybackScale.minute.window(hours: 1, position: now.addingTimeInterval(-3), now: now)
        XCTAssertEqual(w.end, now)
        for (fraction, seconds) in [(-0.1, -60.0), (0.501, -30), (0.517, -29), (0.982, -1), (1.1, 0)] {
            XCTAssertEqual(PlaybackScale.minute.target(fraction: fraction, begin: w.begin, end: w.end), now.addingTimeInterval(seconds))
        }
    }
    func testLastSecondsRemainSeekableInDetail() {
        for skipping in [false, true] {
            for scale in [PlaybackScale.minute, .fiveMinutes] {
                XCTAssertFalse(scale.returnsToLive(now.addingTimeInterval(-1), now: now, skipping: skipping))
                XCTAssertTrue(scale.returnsToLive(now, now: now, skipping: skipping))
                XCTAssertTrue(scale.returnsToLive(now.addingTimeInterval(3), now: now, skipping: skipping))
            }
            XCTAssertTrue(PlaybackScale.overview.returnsToLive(now.addingTimeInterval(-10), now: now, skipping: skipping))
            XCTAssertFalse(PlaybackScale.overview.returnsToLive(now.addingTimeInterval(-31), now: now, skipping: skipping))
        }
    }
}
#endif
