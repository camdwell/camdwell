// XCTest comes with Xcode only. With the command-line tools alone these tests are left out so that the
// swift-testing suites (Tests/FakeCameraTests) can still build and run.
#if canImport(XCTest)
import XCTest
@testable import CamKit

/// Where a server has footage, as an app's timeline shows it: read from the server's own answer.
final class FootageBandTests: XCTestCase {
    /// The answer as it comes off the wire.
    private func answer(_ text: String) -> [String: Any] { (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:] }

    func testBothRecordingsOfTheCameraAskedForAreJoinedInOrder() {
        let a = answer("""
        {"now": 5000, "cameras": [
          {"id": "garden", "full": [[1000, 1600], [3000, 3600.5]], "small": [[1500, 2000], [2000, 2400], [4000, 4100]]},
          {"id": "door", "small": [[10, 20]]}]}
        """)
        XCTAssertEqual(FootageBand.spans(a, camera: "garden"), [1000...2400, 3000...3600.5, 4000...4100])
        XCTAssertEqual(FootageBand.spans(a, camera: "door"), [10...20])
        XCTAssertEqual(FootageBand.spans(a, camera: "nobody"), [])
        XCTAssertEqual(FootageBand.spans([:], camera: "garden"), [])
    }

    func testAnAnswerThatIsNotWhatItShouldBeGivesNothingAndDoesNotStopTheApp() {
        let a = answer("""
        {"cameras": [{"id": "garden", "full": [[5, 1], [7], "x", [1, 2, 3], ["a", "b"], [-4, 9], [100, 200]], "small": {"a": 1}}, "junk", {"full": [[1, 2]]}]}
        """)
        XCTAssertEqual(FootageBand.spans(a, camera: "garden"), [100...200])
        XCTAssertEqual(FootageBand.spans(answer("{\"cameras\": 3}"), camera: "garden"), [])
        XCTAssertEqual(FootageBand.spans(answer("[1, 2]"), camera: "garden"), [])
    }

    func testPartsOfATimelineAreCutToItAndBreaksTooSmallToSeeAreClosed() {
        // a timeline of 1000 seconds, from 1000 to 2000
        let spans: [ClosedRange<Double>] = [500...1100, 1200...1300, 1301...1400, 1900...2600, 3000...3100]
        let p = FootageBand.parts(spans, from: 1000, to: 2000)
        XCTAssertEqual(p.count, 3)
        XCTAssertEqual(p[0].start, 0, accuracy: 1e-9); XCTAssertEqual(p[0].length, 0.1, accuracy: 1e-9)       // began before the timeline
        XCTAssertEqual(p[1].start, 0.2, accuracy: 1e-9); XCTAssertEqual(p[1].length, 0.2, accuracy: 1e-9)     // a one-second break is not shown
        XCTAssertEqual(p[2].start, 0.9, accuracy: 1e-9); XCTAssertEqual(p[2].length, 0.1, accuracy: 1e-9)     // runs past its end
        for x in p { XCTAssertTrue(x.start >= 0 && x.length > 0 && x.start + x.length <= 1 + 1e-9) }
        // a break that can be seen stays a break
        XCTAssertEqual(FootageBand.parts([1200...1300, 1310...1400], from: 1000, to: 2000).count, 2)
        // nothing in the timeline, and timelines that are not timelines
        XCTAssertTrue(FootageBand.parts([10...20, 3000...3100], from: 1000, to: 2000).isEmpty)
        XCTAssertTrue(FootageBand.parts(spans, from: 2000, to: 2000).isEmpty)
        XCTAssertTrue(FootageBand.parts(spans, from: 2000, to: 1000).isEmpty)
        XCTAssertTrue(FootageBand.parts(spans, from: -.infinity, to: 1000).isEmpty)
        // many short pieces with unseen breaks are a handful of parts, not hundreds
        let many = (0..<500).map { Double($0) * 100 ... Double($0) * 100 + 99 }
        XCTAssertEqual(FootageBand.parts(many, from: 0, to: 50_000).count, 1)
    }

    func testTheColourBehindTheHandleCoversRecordedStretchesOnly() {
        let parts: [(start: Double, length: Double)] = [(0.1, 0.2), (0.5, 0.2), (0.9, 0.1)]
        let b = FootageBand.before(parts, upTo: 0.6)
        XCTAssertEqual(b.count, 2)
        XCTAssertEqual(b[0].start, 0.1, accuracy: 1e-9); XCTAssertEqual(b[0].length, 0.2, accuracy: 1e-9)
        XCTAssertEqual(b[1].start, 0.5, accuracy: 1e-9); XCTAssertEqual(b[1].length, 0.1, accuracy: 1e-9)
        XCTAssertTrue(FootageBand.before(parts, upTo: 0.1).isEmpty)
        XCTAssertTrue(FootageBand.before(parts, upTo: .nan).isEmpty)
        XCTAssertEqual(FootageBand.before(parts, upTo: 1).count, 3)
    }
}
#endif
