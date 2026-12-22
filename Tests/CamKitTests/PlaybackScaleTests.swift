#if canImport(XCTest)
import XCTest
@testable import CamKit

final class PlaybackScaleTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    func testZoomKeepsPositionAndCoarseRange() {
        let p = now.addingTimeInterval(-86400)
        for (scale, span, step) in [(PlaybackScale.overview, 21600.0, 60), (.tenMinutes, 600, 10), (.fiveMinutes, 300, 10), (.minute, 60, 10)] {
            let w = scale.window(hours: 6, position: p, now: now)
            XCTAssertEqual(w.end.timeIntervalSince(w.begin), span)
            XCTAssertEqual(scale.target(fraction: 0.5, begin: w.begin, end: w.end), p)
            XCTAssertEqual(scale.step, step)
            XCTAssertEqual(scale.span(hours: 6), span)
        }
    }
    /// Every written time stands under a mark, and an enlarged strip has a handful of them.
    func testWrittenTimesFallOnMarks() {
        XCTAssertNil(PlaybackScale.overview.marks)
        for scale in PlaybackScale.allCases {
            guard let m = scale.marks else { continue }
            XCTAssertEqual(m.written.truncatingRemainder(dividingBy: m.every), 0)
            XCTAssertTrue((4...5).contains(scale.span(hours: 1) / m.written))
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
            for scale in [PlaybackScale.minute, .fiveMinutes, .tenMinutes] {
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
