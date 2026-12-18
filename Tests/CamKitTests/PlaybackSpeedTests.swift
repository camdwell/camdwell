#if canImport(XCTest)
import XCTest
@testable import CamKit

final class PlaybackSpeedTests: XCTestCase {
    func testChoicesAndLabels() {
        XCTAssertEqual(PlaybackSpeed.choices, [0.25, 0.5, 1, 2, 4])
        XCTAssertEqual(PlaybackSpeed.choices.map(PlaybackSpeed.label), ["¼×", "½×", "1×", "2×", "4×"])
        XCTAssertEqual(PlaybackSpeed.spoken(1), "normal speed")
        XCTAssertEqual(PlaybackSpeed.spoken(0.5), "half speed")
        XCTAssertEqual(PlaybackSpeed.spoken(4), "4 times speed")
        for c in PlaybackSpeed.choices { XCTAssertTrue(PlaybackSpeed.range.contains(c)) }
    }

    func testNearestIsAlwaysAChoice() {
        XCTAssertEqual(PlaybackSpeed.nearest(1.9), 2)
        XCTAssertEqual(PlaybackSpeed.nearest(100), 4)
        XCTAssertEqual(PlaybackSpeed.nearest(0), 1)
        XCTAssertEqual(PlaybackSpeed.nearest(-2), 1)
        XCTAssertEqual(PlaybackSpeed.nearest(.nan), 1)
        XCTAssertEqual(PlaybackSpeed.nearest(.infinity), 1)
    }

    func testAddressCarriesTheSpeedAndPlainSpeedLeavesItAsItWas() throws {
        let plain = try XCTUnwrap(URL(string: "https://cam.example/play/yard.mp4?t=1700000000&tz=7200&q=hd"))
        XCTAssertEqual(PlaybackSpeed.url(plain, rate: 1), plain)
        XCTAssertEqual(PlaybackSpeed.rate(of: plain), 1)
        let fast = PlaybackSpeed.url(plain, rate: 4)
        XCTAssertEqual(fast.absoluteString, "https://cam.example/play/yard.mp4?t=1700000000&tz=7200&q=hd&rate=4")
        XCTAssertEqual(PlaybackSpeed.rate(of: fast), 4)
        let slow = PlaybackSpeed.url(fast, rate: 0.25)
        XCTAssertEqual(slow.absoluteString, "https://cam.example/play/yard.mp4?t=1700000000&tz=7200&q=hd&rate=0.25")
        XCTAssertEqual(PlaybackSpeed.rate(of: slow), 0.25)
        // back to plain speed: the speed is taken out again, nothing else is touched
        XCTAssertEqual(PlaybackSpeed.url(slow, rate: 1), plain)
    }

    func testNonsenseSpeedsAreHeldToWhatTheServerTakes() throws {
        let u = try XCTUnwrap(URL(string: "http://192.0.2.1:8719/play/a.mp4?t=5"))
        XCTAssertEqual(PlaybackSpeed.rate(of: PlaybackSpeed.url(u, rate: 400)), 16)
        XCTAssertEqual(PlaybackSpeed.rate(of: PlaybackSpeed.url(u, rate: 0.01)), 0.25)
        XCTAssertEqual(PlaybackSpeed.url(u, rate: .nan), u)
        XCTAssertEqual(PlaybackSpeed.rate(of: try XCTUnwrap(URL(string: "http://192.0.2.1/play/a.mp4?rate=fast"))), 1)
        XCTAssertEqual(PlaybackSpeed.rate(of: try XCTUnwrap(URL(string: "http://192.0.2.1/play/a.mp4?rate=-3"))), 1)
        XCTAssertEqual(PlaybackSpeed.rate(of: try XCTUnwrap(URL(string: "http://192.0.2.1/play/a.mp4?rate=inf"))), 1)
    }

    func testPacingAndPosition() {
        // two seconds into the stretch: due after one second at double speed, after eight at a quarter
        XCTAssertEqual(PlaybackSpeed.wait(media: 2, elapsed: 0, rate: 2), 1)
        XCTAssertEqual(PlaybackSpeed.wait(media: 2, elapsed: 0, rate: 0.25), 8)
        XCTAssertEqual(PlaybackSpeed.wait(media: 2, elapsed: 0.5, rate: 1), 1.5)
        XCTAssertEqual(PlaybackSpeed.wait(media: 2, elapsed: 9, rate: 1), 0)            // late: shown at once, never a negative wait
        XCTAssertEqual(PlaybackSpeed.position(start: 100, elapsed: 3, rate: 4), 112)
        XCTAssertEqual(PlaybackSpeed.position(start: 100, elapsed: -1, rate: 4), 100)
    }

    func testAPictureIsSaidToLastAsLongAsItDidWhenThatIsAskedFor() {
        // an ordinary picture is written the same either way
        XCTAssertEqual(PictureLength.ticks(gap: 0.04, whole: false), 3600)
        XCTAssertEqual(PictureLength.ticks(gap: 0.04, whole: true), 3600)
        // a break in the recording: a second at most for a web page, its true length for a viewer that asked
        XCTAssertEqual(PictureLength.ticks(gap: 9.5, whole: false), 90_000)
        XCTAssertEqual(PictureLength.ticks(gap: 9.5, whole: true), 855_000)
        // never longer than a stretch plays across, never nothing, and nonsense does no harm
        XCTAssertEqual(PictureLength.ticks(gap: 400, whole: true), UInt32(PictureLength.longest * 90_000))
        XCTAssertEqual(PictureLength.ticks(gap: 0, whole: true), 1)
        XCTAssertEqual(PictureLength.ticks(gap: -3, whole: false), 1)
        XCTAssertEqual(PictureLength.ticks(gap: .nan, whole: true), 1)
        XCTAssertEqual(PictureLength.ticks(gap: .infinity, whole: true), 1)
        // lengths a hair under a whole count (times are sums of fractions) are not cut down by one
        XCTAssertEqual(PictureLength.ticks(gap: 1000.04 - 1000, whole: true), 3600)
        XCTAssertTrue(PictureLength.wantsWhole("1"))
        XCTAssertFalse(PictureLength.wantsWhole(nil))
        XCTAssertFalse(PictureLength.wantsWhole("nan"))
    }

    func testAViewersClockKeepsToThePictureAcrossABreak() {
        // 25 pictures a second for two seconds, nothing for 9.5 s (the camera dropped off), then two seconds more
        var gaps = [Double](repeating: 0.04, count: 50)
        gaps[49] = 9.5
        gaps += [Double](repeating: 0.04, count: 50)
        let truth = gaps.reduce(0, +)
        func clock(whole: Bool) -> Double { gaps.reduce(0) { $0 + PictureLength.seconds(ticks: Double(PictureLength.ticks(gap: $1, whole: whole))) } }
        XCTAssertEqual(clock(whole: true), truth, accuracy: 0.001)                   // asked for: the clock is where the picture is
        XCTAssertEqual(clock(whole: false), truth - 8.5, accuracy: 0.001)           // not asked for: all but a second of the break is lost
        // what an older server writes (a second at most) is counted as before; a broken or negative length is not counted at all
        XCTAssertEqual(PictureLength.seconds(ticks: 90_000), 1)
        XCTAssertEqual(PictureLength.seconds(ticks: 3600), 0.04)
        XCTAssertEqual(PictureLength.seconds(ticks: 4_000_000_000), PictureLength.longest)
        XCTAssertEqual(PictureLength.seconds(ticks: -5), 0)
        XCTAssertEqual(PictureLength.seconds(ticks: .nan), 0)
    }

    func testTheAddressAsksForTrueLengthsOnce() throws {
        let u = try XCTUnwrap(URL(string: "http://192.0.2.1:8719/play/a.mp4?t=100&tz=7200&q=hd"))
        let asked = PictureLength.url(u)
        XCTAssertEqual(asked.absoluteString, "http://192.0.2.1:8719/play/a.mp4?t=100&tz=7200&q=hd&gaps=1")
        XCTAssertEqual(PictureLength.url(asked), asked)
        // the speed is changed without losing it
        XCTAssertTrue(PlaybackSpeed.url(asked, rate: 2).absoluteString.contains("gaps=1"))
    }
}

final class StepWindowTests: XCTestCase {
    typealias P = StepPicture<Int>
    /// Pictures 0.04 s apart from `start`, a complete one every `gop`. The payload is the picture's number.
    func run(_ count: Int, from start: Double = 1000, gop: Int = 5, number: Int = 0) -> [P] {
        (0..<count).map { P(time: start + Double($0) * 0.04, key: $0 % gop == 0, payload: number + $0) }
    }

    func testAWindowMustBeginAtACompletePicture() {
        XCTAssertNil(StepWindow(pictures: Array(run(5).dropFirst()), index: 0))
        XCTAssertNil(StepWindow(pictures: run(5), index: 5))
        XCTAssertNil(StepWindow<Int>(pictures: [], index: 0))
        XCTAssertNotNil(StepWindow(pictures: run(5), index: 4))
    }

    func testForwardDecodesFromTheCompletePictureOnceThenOnePictureAtATime() throws {
        var w = try XCTUnwrap(StepWindow(pictures: run(12), index: 6))
        // what the decoder holds is not known at first: everything since the complete picture (5) goes in unseen
        XCTAssertEqual(w.step(1), .decode(hidden: 5..<7, show: 7))
        w.shown(7)
        XCTAssertEqual(w.time, 1000 + 7 * 0.04, accuracy: 1e-9)
        XCTAssertEqual(w.step(1), .decode(hidden: 8..<8, show: 8))
        w.shown(8)
        XCTAssertEqual(w.step(1), .decode(hidden: 9..<9, show: 9))
        w.shown(9)
        // onto a complete picture: nothing before it is needed either way
        XCTAssertEqual(w.step(1), .decode(hidden: 10..<10, show: 10))
    }

    func testBackwardDecodesAgainFromTheCompletePicture() throws {
        var w = try XCTUnwrap(StepWindow(pictures: run(12), index: 7))
        XCTAssertEqual(w.step(-1), .decode(hidden: 5..<6, show: 6))
        w.shown(6)
        XCTAssertEqual(w.step(-1), .decode(hidden: 5..<5, show: 5))
        w.shown(5)
        // across into the run before: from its own complete picture
        XCTAssertEqual(w.step(-1), .decode(hidden: 0..<4, show: 4))
        w.shown(4)
        // and forward again from there is the very next picture
        XCTAssertEqual(w.step(1), .decode(hidden: 5..<5, show: 5))
    }

    func testTheEndsAskForMore() throws {
        var w = try XCTUnwrap(StepWindow(pictures: run(6), index: 0))
        XCTAssertEqual(w.step(-1), .earlier(before: 1000))
        w.shown(5)
        XCTAssertEqual(w.step(1), .later(after: w.last))
    }

    func testAppendFollowsTheLastPicture() throws {
        var w = try XCTUnwrap(StepWindow(pictures: run(6), index: 5))
        w.shown(5)
        XCTAssertEqual(w.append(run(8, from: 1000 + 6 * 0.04, gop: 5, number: 6)), 8)
        XCTAssertEqual(w.pictures.map(\.payload), Array(0...13))
        XCTAssertEqual(w.step(1), .decode(hidden: 6..<6, show: 6))
    }

    func testPrependKeepsThePictureOnScreen() throws {
        var w = try XCTUnwrap(StepWindow(pictures: run(5, from: 1000.2, number: 5), index: 0))
        w.shown(0)
        XCTAssertEqual(w.prepend(run(5, from: 1000, gop: 5)), 5)
        XCTAssertEqual(w.pictures.map(\.payload), Array(0...9))
        XCTAssertEqual(w.index, 5)
        XCTAssertEqual(w.pictures[w.index].payload, 5)
        XCTAssertEqual(w.step(-1), .decode(hidden: 0..<4, show: 4))
        // and the decoder's place moved with it: the picture after the one on screen needs nothing before it
        XCTAssertEqual(w.step(1), .decode(hidden: 6..<6, show: 6))
    }

    func testPrependRefusesPicturesThatDoNotBeginAtACompleteOne() throws {
        var w = try XCTUnwrap(StepWindow(pictures: run(5, from: 1000.2, number: 5), index: 0))
        XCTAssertEqual(w.prepend(Array(run(5).dropFirst())), 0)
        XCTAssertEqual(w.pictures.count, 5)
        XCTAssertEqual(w.index, 0)
    }

    func testTheWindowDoesNotGrowWithoutEnd() throws {
        var w = try XCTUnwrap(StepWindow(pictures: run(20), index: 19))
        w.shown(19)
        XCTAssertEqual(w.append(run(20, from: 1000 + 20 * 0.04, number: 20), limit: 30), 20)
        // the earliest went, back to the complete picture the one on screen hangs on
        XCTAssertEqual(w.pictures.first?.payload, 15)
        XCTAssertEqual(w.pictures.first?.key, true)
        XCTAssertEqual(w.pictures[w.index].payload, 19)
        XCTAssertEqual(w.step(1), .decode(hidden: 5..<5, show: 5))

        var b = try XCTUnwrap(StepWindow(pictures: run(20, from: 1000.8, number: 20), index: 0))
        XCTAssertEqual(b.prepend(run(20), limit: 30), 20)
        XCTAssertEqual(b.pictures.count, 30)
        XCTAssertEqual(b.pictures[b.index].payload, 20)
        XCTAssertEqual(b.pictures.first?.payload, 0)
    }
}

final class StepCollectorTests: XCTestCase {
    typealias P = StepPicture<Int>
    func run(_ count: Int, from start: Double = 1000, gop: Int = 5, number: Int = 0) -> [P] {
        (0..<count).map { P(time: start + Double($0) * 0.04, key: $0 % gop == 0, payload: number + $0) }
    }
    /// The same pictures as a camera on a poor link delivers them: in bursts of `size`, all of a burst stamped
    /// within a few millionths of a second of one another.
    func bursts(_ pictures: [P], size: Int = 9) -> [P] {
        pictures.enumerated().map { i, p in P(time: pictures[i - i % size].time + Double(i % size) / 90_000, key: p.key, payload: p.payload) }
    }
    /// Feeds an answer until the collector has enough; returns how many pictures it read.
    func feed(_ c: inout StepCollector<Int>, _ pictures: [P]) -> Int {
        for (i, p) in pictures.enumerated() where c.arrived(p) { return i + 1 }
        c.ended()
        return pictures.count
    }

    func testTheFirstWindowFindsThePictureOnScreenByItsBytes() {
        // the time kept while playing has fallen behind by three pictures: the bytes still find the right one
        var c = StepCollector<Int>(.around(time: 1000 + 4 * 0.04), same: { $0 == 7 }, ahead: 4)
        XCTAssertEqual(c.ask, 1000 + 4 * 0.04)
        XCTAssertEqual(feed(&c, run(40)), 12)
        XCTAssertEqual(c.anchor, 7)
        XCTAssertEqual(c.fresh.count, 12)
        XCTAssertTrue(c.done)
    }

    func testWithoutBytesTheTimeDecides() {
        var c = StepCollector<Int>(.around(time: 1000 + 6 * 0.04 + 0.002), ahead: 3)
        XCTAssertEqual(feed(&c, run(40)), 10)
        XCTAssertEqual(c.anchor, 6)
    }

    func testBytesNeverSeenAgainFallBackToTheTime() {
        var c = StepCollector<Int>(.around(time: 1000 + 6 * 0.04), same: { _ in false }, ahead: 3)
        _ = feed(&c, run(100))
        XCTAssertEqual(c.anchor, 6)
        XCTAssertTrue(c.done)
        // and when the recording stops before that is known
        var short = StepCollector<Int>(.around(time: 1000 + 6 * 0.04), same: { _ in false }, ahead: 3)
        _ = feed(&short, run(10))
        XCTAssertEqual(short.anchor, 6)
        XCTAssertTrue(short.done)
    }

    func testAPictureAlikeToTheLastByteButMuchEarlierIsNotTheOneOnScreen() {
        // nothing moves in the scene: picture 2 has the very bytes of picture 22, which is the one on screen
        let still = run(60).map { P(time: $0.time, key: $0.key, payload: $0.payload == 2 ? 22 : $0.payload) }
        var c = StepCollector<Int>(.around(time: 1000 + 22 * 0.04), same: { $0 == 22 }, ahead: 3)
        _ = feed(&c, still)
        XCTAssertEqual(c.anchor, 22)
    }

    func testNothingIsKeptBeforeACompletePicture() {
        var c = StepCollector<Int>(.around(time: 1000.4), ahead: 2)
        _ = feed(&c, Array(run(40).dropFirst(2)))
        XCTAssertEqual(c.pictures.first?.payload, 5)
        XCTAssertEqual(c.pictures.first?.key, true)
    }

    func testLaterBringsOnlyWhatFollowsTheLastPictureHeld() {
        var c = StepCollector<Int>(.later(after: 1000 + 7 * 0.04), same: { $0 == 7 }, ahead: 5)
        XCTAssertEqual(c.ask, 1000 + 7 * 0.04)
        // the answer begins at the complete picture before (5): 5, 6 and 7 are held already
        XCTAssertEqual(feed(&c, run(40, from: 1000.2, number: 5)), 8)
        XCTAssertEqual(c.fresh.map(\.payload), Array(8...12))
        // the recording stopping short is the end, with whatever came
        var end = StepCollector<Int>(.later(after: 1000 + 7 * 0.04), same: { $0 == 7 }, ahead: 5)
        _ = feed(&end, run(4, from: 1000.2, number: 5))
        XCTAssertTrue(end.done)
        XCTAssertEqual(end.fresh.map(\.payload), [8])
        // and stopping at the very picture held: nothing new
        var none = StepCollector<Int>(.later(after: 1000 + 7 * 0.04), same: { $0 == 7 }, ahead: 5)
        _ = feed(&none, run(3, from: 1000.2, number: 5))
        XCTAssertEqual(none.fresh.count, 0)
        // by time alone (the bytes were not kept)
        var timed = StepCollector<Int>(.later(after: 1000 + 7 * 0.04), ahead: 5)
        _ = feed(&timed, run(40, from: 1000.2, number: 5))
        XCTAssertEqual(timed.fresh.map(\.payload), Array(8...12))
    }

    func testEarlierStopsAtThePictureItCameFrom() {
        var c = StepCollector<Int>(.earlier(before: 1000.2), same: { $0 == 5 })
        XCTAssertLessThan(c.ask, 1000.2)
        XCTAssertEqual(feed(&c, run(40)), 6)
        XCTAssertEqual(c.fresh.map(\.payload), [0, 1, 2, 3, 4])
        // by time alone, the boundary rebuilt a few thousandths early is still the boundary, not a picture before it
        var near = StepCollector<Int>(.earlier(before: 1000.2))
        _ = feed(&near, run(40).map { P(time: $0.time - 0.003, key: $0.key, payload: $0.payload) })
        XCTAssertEqual(near.fresh.map(\.payload), [0, 1, 2, 3, 4])
        // an answer that begins at the picture itself has nothing before it
        var none = StepCollector<Int>(.earlier(before: 1000.2), same: { $0 == 5 })
        _ = feed(&none, run(40, from: 1000.2, number: 5))
        XCTAssertEqual(none.fresh.count, 0)
    }

    /// Steps through `all` from picture `start`, fetching as the app does, and returns the pictures shown in turn.
    func walk(_ all: [P], start: Int, steps: [Int], ahead: Int = 4) throws -> [Int] {
        /// What the server sends for a moment: from the complete picture at or before it, to the end.
        func answer(_ t: Double) -> [P] {
            let k = all.lastIndex { $0.key && $0.time <= t } ?? 0
            return Array(all[k...])
        }
        var c = StepCollector<Int>(.around(time: all[start].time), same: { $0 == all[start].payload }, ahead: ahead)
        _ = feed(&c, answer(c.ask))
        var w = try XCTUnwrap(StepWindow(pictures: c.fresh, index: try XCTUnwrap(c.anchor)))
        var seen = [Int]()
        for by in steps {
            var tries = 0
            while true {
                tries += 1
                XCTAssertLessThan(tries, 4, "a step must not ask for more for ever")
                switch w.step(by) {
                case .decode(let hidden, let show):
                    // every picture the one shown hangs on is decoded first, from a complete picture or the one before
                    if hidden.isEmpty { XCTAssertTrue(w.pictures[show].key || w.decoded == show - 1) } else { XCTAssertTrue(w.pictures[hidden.lowerBound].key) }
                    w.shown(show); seen.append(w.pictures[show].payload)
                case .later(let after):
                    let last = try XCTUnwrap(w.pictures.last).payload
                    var more = StepCollector<Int>(.later(after: after), same: { $0 == last }, ahead: ahead)
                    _ = feed(&more, answer(more.ask))
                    if w.append(more.fresh) == 0 { seen.append(-1) } else { continue }
                case .earlier(let before):
                    let first = try XCTUnwrap(w.pictures.first).payload
                    var prior = StepCollector<Int>(.earlier(before: before), same: { $0 == first })
                    _ = feed(&prior, answer(prior.ask))
                    if w.prepend(prior.fresh) == 0 { seen.append(-1) } else { continue }
                }
                break
            }
            // the window never loses its order or a picture
            XCTAssertEqual(w.pictures.map(\.payload), Array(w.pictures[0].payload...w.pictures[w.pictures.count - 1].payload))
        }
        return seen
    }

    func testSteppingForwardAndBackAcrossRunsNeverSkipsOrRepeats() throws {
        let all = run(60, number: 100)
        XCTAssertEqual(try walk(all, start: 27, steps: Array(repeating: 1, count: 20)), Array(128...147))
        XCTAssertEqual(try walk(all, start: 27, steps: Array(repeating: -1, count: 27)), Array((100...126).reversed()))
        XCTAssertEqual(try walk(all, start: 10, steps: [1, 1, -1, -1, -1, 1]), [111, 112, 111, 110, 109, 110])
        // either end of the recording says so (-1) and stays where it is
        XCTAssertEqual(try walk(all, start: 1, steps: [-1, -1, 1]), [100, -1, 101])
        XCTAssertEqual(try walk(all, start: 58, steps: [1, 1, -1]), [159, -1, 158])
    }

    func testPicturesDeliveredInBurstsAreStillSteppedThroughOneByOne() throws {
        // nine pictures at a time share almost one moment: time alone cannot tell them apart, their bytes do
        let all = bursts(run(60, number: 100))
        XCTAssertEqual(try walk(all, start: 27, steps: Array(repeating: 1, count: 20)), Array(128...147))
        XCTAssertEqual(try walk(all, start: 27, steps: Array(repeating: -1, count: 27)), Array((100...126).reversed()))
        XCTAssertEqual(try walk(all, start: 30, steps: [1, -1, -1, -1, 1, 1, 1]), [131, 130, 129, 128, 129, 130, 131])
    }

    /// An answer that stops before the picture it is measured from says so: its pictures would be joined on in the
    /// wrong place.
    func testAnAnswerCutShortSaysSo() {
        var around = StepCollector<Int>(.around(time: 10.40), same: { $0 == 999 })
        for i in 0..<5 { _ = around.arrived(StepPicture(time: 10 + Double(i) * 0.04, key: i == 0, payload: i)) }
        around.ended()
        XCTAssertTrue(around.cutShort)
        var earlier = StepCollector<Int>(.earlier(before: 12.0), same: { $0 == 999 })
        for i in 0..<5 { _ = earlier.arrived(StepPicture(time: 10 + Double(i) * 0.04, key: i == 0, payload: i)) }
        earlier.ended()
        XCTAssertTrue(earlier.cutShort)
        // reached: not cut short, however it ends
        var whole = StepCollector<Int>(.around(time: 10.08), same: { $0 == 2 })
        for i in 0..<5 { _ = whole.arrived(StepPicture(time: 10 + Double(i) * 0.04, key: i == 0, payload: i)) }
        whole.ended()
        XCTAssertFalse(whole.cutShort)
        XCTAssertEqual(whole.anchor, 2)
        // nothing came at all
        var none = StepCollector<Int>(.later(after: 10))
        none.ended()
        XCTAssertTrue(none.cutShort)
        XCTAssertTrue(none.fresh.isEmpty)
    }
}
#endif
