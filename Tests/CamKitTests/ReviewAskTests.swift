#if canImport(XCTest)
import XCTest
@testable import CamKit

final class ReviewAskTests: XCTestCase {
    /// Nothing is asked until the fourth different day; many views on one day count once.
    func testWaitsForFourDays() {
        var r = ReviewAsk()
        for _ in 0..<10 { XCTAssertFalse(r.watched(day: 100, version: "1.0.20")) }
        XCTAssertFalse(r.watched(day: 101, version: "1.0.20"))
        XCTAssertFalse(r.watched(day: 105, version: "1.0.20"))
        XCTAssertTrue(r.watched(day: 106, version: "1.0.20"))
        XCTAssertEqual(r.lastDay, 106)
    }

    /// Held back (something was just saved, or something else is on screen), nothing is asked and nothing is used up:
    /// the day still counts, and the next good moment asks.
    func testHoldPutsTheAskOff() {
        var r = ReviewAsk()
        for d in 100...103 { XCTAssertFalse(r.watched(day: d, version: "1.0.26", hold: true)) }
        XCTAssertEqual(r.days, [100, 101, 102, 103])
        XCTAssertNil(r.lastVersion)
        XCTAssertTrue(r.watched(day: 103, version: "1.0.26"))
        XCTAssertFalse(r.watched(day: 104, version: "1.0.26"))
    }

    /// Once asked, the same version never asks again, and a new version waits out the gap.
    func testOncePerVersionAndGap() {
        var r = ReviewAsk()
        for d in 1...4 { _ = r.watched(day: d, version: "1.0.20") }
        XCTAssertEqual(r.lastVersion, "1.0.20")
        XCTAssertFalse(r.watched(day: 300, version: "1.0.20"))
        XCTAssertFalse(r.watched(day: 4 + ReviewAsk.gap - 1, version: "1.0.21"))
        XCTAssertTrue(r.watched(day: 4 + ReviewAsk.gap, version: "1.0.21"))
        XCTAssertFalse(r.watched(day: 4 + ReviewAsk.gap + 1, version: "1.0.22"))
    }

    /// The remembered days stay a short list, and the state survives being saved.
    func testKeepsShortListAndRoundTrips() throws {
        var r = ReviewAsk()
        for d in 0..<100 { _ = r.watched(day: d * 200, version: "v\(d)") }
        XCTAssertEqual(r.days.count, 30)
        let back = try JSONDecoder().decode(ReviewAsk.self, from: JSONEncoder().encode(r))
        XCTAssertEqual(back, r)
    }

    /// Day numbers follow the person's own midnight, not UTC's.
    func testDayUsesLocalMidnight() {
        let ahead = TimeZone(secondsFromGMT: 2 * 3600)!
        let lateUTC = Date(timeIntervalSince1970: 86_400 * 20_000 - 3600)   // 23:00 UTC, 01:00 the next day two hours ahead
        XCTAssertEqual(ReviewAsk.day(lateUTC, in: TimeZone(secondsFromGMT: 0)!), 19_999)
        XCTAssertEqual(ReviewAsk.day(lateUTC, in: ahead), 20_000)
    }
}
#endif
