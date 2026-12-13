#if canImport(XCTest)
import XCTest
@testable import CamKit

final class ClipMarksTests: XCTestCase {
    /// Start then end, in the order a person would put them down.
    func testStartThenEnd() {
        var m = ClipMarks()
        XCTAssertTrue(m.isEmpty)
        XCTAssertNil(m.length)
        m.markStart(1000)
        XCTAssertFalse(m.isEmpty)
        XCTAssertNil(m.length)
        m.markEnd(1130)
        XCTAssertEqual(m.from, 1000); XCTAssertEqual(m.to, 1130); XCTAssertEqual(m.length, 130)
        m.clear()
        XCTAssertTrue(m.isEmpty)
    }

    /// Whichever mark is put down first, and wherever, the two end up in order.
    func testMarksAlwaysEndUpInOrder() {
        var a = ClipMarks()
        a.markEnd(500); a.markStart(400)
        XCTAssertEqual(a.from, 400); XCTAssertEqual(a.to, 500)

        var b = ClipMarks()                 // an end put before the start
        b.markStart(1000); b.markEnd(900)
        XCTAssertEqual(b.from, 900); XCTAssertEqual(b.to, 1000)

        var c = ClipMarks()                 // a start put after the end
        c.markStart(100); c.markEnd(200); c.markStart(300)
        XCTAssertEqual(c.from, 200); XCTAssertEqual(c.to, 300)

        var d = ClipMarks()                 // moving a mark that stays on its own side just moves it
        d.markStart(100); d.markEnd(200); d.markStart(150); d.markEnd(180)
        XCTAssertEqual(d.from, 150); XCTAssertEqual(d.to, 180)
    }

    /// What stands in the way of saving, said plainly; nothing when it can go ahead.
    func testProblems() {
        var m = ClipMarks()
        XCTAssertEqual(m.problem(.fetched), "Mark where the clip starts.")
        m.markStart(1000)
        XCTAssertEqual(m.problem(.played), "Mark where the clip ends.")
        var e = ClipMarks(); e.markEnd(1000)
        XCTAssertEqual(e.problem(.played), "Mark where the clip starts.")
        m.markEnd(1001)
        XCTAssertNotNil(m.problem(.fetched))                                   // too short to be worth a file
        m.markEnd(1000 + ClipMarks.shortest)
        XCTAssertNil(m.problem(.fetched)); XCTAssertNil(m.problem(.played))
        m.markEnd(1000 + ClipMarks.longestPlayed)
        XCTAssertNil(m.problem(.played))
        m.markEnd(1000 + ClipMarks.longestPlayed + 1)
        XCTAssertNotNil(m.problem(.played)); XCTAssertNil(m.problem(.fetched))  // a server can still hand it over
        m.markEnd(1000 + ClipMarks.longestFetched)
        XCTAssertNil(m.problem(.fetched))
        m.markEnd(1000 + ClipMarks.longestFetched + 1)
        XCTAssertNotNil(m.problem(.fetched))
    }

    /// The stretch as a part of the timeline, cut off at its ends.
    func testBandOnTheTimeline() {
        var m = ClipMarks()
        XCTAssertNil(m.band(from: 0, to: 100))
        m.markStart(20)
        XCTAssertNil(m.band(from: 0, to: 100))
        XCTAssertEqual(m.lone(from: 0, to: 100), 0.2)
        m.markEnd(70)
        XCTAssertNil(m.lone(from: 0, to: 100))
        let b = m.band(from: 0, to: 100)
        XCTAssertEqual(b?.start, 0.2); XCTAssertEqual(b?.length, 0.5)
        let cut = m.band(from: 50, to: 100)                                    // starts before the timeline does
        XCTAssertEqual(cut?.start, 0); XCTAssertEqual(cut?.length, 0.4)
        let tail = m.band(from: 0, to: 40)                                     // ends after it
        XCTAssertEqual(tail?.start, 0.5); XCTAssertEqual(tail?.length, 0.5)
        XCTAssertNil(m.band(from: 80, to: 100))                                // wholly outside
        XCTAssertNil(m.band(from: 100, to: 100))
        var lone = ClipMarks(); lone.markEnd(500)
        XCTAssertNil(lone.lone(from: 0, to: 100))                              // off the timeline
    }

    /// A stretch is covered only when one recording holds all of it.
    func testCovered() {
        let spans: [ClosedRange<Double>] = [100...200, 300...900]
        XCTAssertTrue(ClipMarks.covered(spans, from: 120, to: 180))
        XCTAssertTrue(ClipMarks.covered(spans, from: 99, to: 201))             // within the slack at each end
        XCTAssertFalse(ClipMarks.covered(spans, from: 90, to: 180))
        XCTAssertFalse(ClipMarks.covered(spans, from: 150, to: 350))           // across a break
        XCTAssertFalse(ClipMarks.covered([], from: 1, to: 2))
        XCTAssertTrue(ClipMarks.covered(spans, from: 300, to: 900))
    }

    func testWords() {
        XCTAssertEqual(ClipMarks.words(1), "1 second")
        XCTAssertEqual(ClipMarks.words(45), "45 seconds")
        XCTAssertEqual(ClipMarks.words(60), "1 minute")
        XCTAssertEqual(ClipMarks.words(120), "2 minutes")
        XCTAssertEqual(ClipMarks.words(130), "2 minutes 10 seconds")
        XCTAssertEqual(ClipMarks.words(69), "1 minute 9 seconds")
        XCTAssertEqual(ClipMarks.words(3600), "1 hour")
        XCTAssertEqual(ClipMarks.words(3725), "1 hour 2 minutes")
        XCTAssertEqual(ClipMarks.words(7200), "2 hours")
        XCTAssertEqual(ClipMarks.words(-3), "0 seconds")
    }

    /// Only the full-quality recording can be asked for by kind; asked for nothing in particular, both are joined.
    func testFootageByKind() {
        let a = (try? JSONSerialization.jsonObject(with: Data("""
        {"cameras": [{"id": "yard", "full": [[100, 200]], "small": [[50, 400]]}]}
        """.utf8))) as? [String: Any] ?? [:]
        XCTAssertEqual(FootageBand.spans(a, camera: "yard"), [50...400])
        XCTAssertEqual(FootageBand.spans(a, camera: "yard", kinds: ["full"]), [100...200])
        XCTAssertEqual(FootageBand.spans(a, camera: "yard", kinds: ["small"]), [50...400])
        XCTAssertEqual(FootageBand.spans(a, camera: "yard", kinds: []), [])
    }
}
#endif
