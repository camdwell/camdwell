// XCTest comes with Xcode only. With the command-line tools alone these tests are left out so that the
// swift-testing suites (Tests/FakeCameraTests) can still build and run.
#if canImport(XCTest)
import XCTest
@testable import CamKit

/// The deciding around the server's own detector, each piece by itself.
final class RecognitionTests: XCTestCase {
    func testAPictureIsFittedTopLeftKeepingItsShape() {
        XCTAssertEqual(Recognition.fit(width: 640, height: 360), Recognition.Fit(scale: 0.65, width: 416, height: 234))
        XCTAssertEqual(Recognition.fit(width: 360, height: 640), Recognition.Fit(scale: 0.65, width: 234, height: 416))
        XCTAssertEqual(Recognition.fit(width: 208, height: 208), Recognition.Fit(scale: 2, width: 416, height: 416))      // a small picture is made larger
        XCTAssertEqual(Recognition.fit(width: 1280, height: 720, side: 640).height, 360)
        XCTAssertEqual(Recognition.fit(width: 0, height: 10).width, 0)
    }

    func testTheInputIsBlueGreenRedUnchangedOnGrey() {
        // 4 x 2, into a square of 4: nothing is scaled. The left half is pure red, the right half (10, 20, 30).
        var rgb = [UInt8]()
        for _ in 0..<2 { for x in 0..<4 { rgb += x < 2 ? [255, 0, 0] : [10, 20, 30] } }
        let i = rgb.withUnsafeBytes { Recognition.input(rgb: $0, width: 4, height: 2, side: 4) }
        XCTAssertEqual(i.count, 48)
        // blue plane, then green, then red; values 0...255, not divided
        XCTAssertEqual(Array(i[0..<4]), [0, 0, 30, 30])
        XCTAssertEqual(Array(i[16..<20]), [0, 0, 20, 20])
        XCTAssertEqual(Array(i[32..<36]), [255, 255, 10, 10])
        XCTAssertEqual(Array(i[4..<8]), [0, 0, 30, 30])                 // the second row is the picture too
        // below the picture it is grey in all three
        for plane in 0..<3 { XCTAssertEqual(Array(i[(plane * 16 + 8)..<(plane * 16 + 16)]), [Float](repeating: 114, count: 8)) }
        // a picture too short for its stated size gives plain grey, not a crash
        let bad = [UInt8](repeating: 9, count: 5).withUnsafeBytes { Recognition.input(rgb: $0, width: 4, height: 2, side: 4) }
        XCTAssertEqual(bad, [Float](repeating: 114, count: 48))
    }

    func testAPictureMadeSmallerKeepsItsColoursAndPlaces() {
        // 8 x 8 into 4: the top half white, the bottom half black; an even colour stays that colour
        var rgb = [UInt8](repeating: 255, count: 8 * 4 * 3) + [UInt8](repeating: 0, count: 8 * 4 * 3)
        var i = rgb.withUnsafeBytes { Recognition.input(rgb: $0, width: 8, height: 8, side: 4) }
        XCTAssertEqual(Array(i[0..<8]), [Float](repeating: 255, count: 8))
        XCTAssertEqual(Array(i[8..<16]), [Float](repeating: 0, count: 8))
        rgb = [UInt8](repeating: 77, count: 8 * 8 * 3)
        i = rgb.withUnsafeBytes { Recognition.input(rgb: $0, width: 8, height: 8, side: 4) }
        XCTAssertEqual(i, [Float](repeating: 77, count: 48))
    }

    /// An answer as the model gives it for a square of 416, empty but for the rows set here.
    private func answer(_ rows: [(row: Int, x: Float, y: Float, w: Float, h: Float, there: Float, kind: Int, sure: Float)]) -> [Float] {
        var out = [Float](repeating: 0, count: Recognition.rows() * 85)
        for r in rows {
            let i = r.row * 85
            out[i] = r.x; out[i + 1] = r.y; out[i + 2] = r.w; out[i + 3] = r.h; out[i + 4] = r.there; out[i + 5 + r.kind] = r.sure
        }
        return out
    }

    func testTheAnswerHasARowForEachCellOfThreeGrids() {
        XCTAssertEqual(Recognition.rows(), 52 * 52 + 26 * 26 + 13 * 13)
        XCTAssertEqual(Recognition.rows(side: 640), 8400)
    }

    func testTheRawAnswerBecomesBoxes() {
        let fit = Recognition.fit(width: 640, height: 360)              // 416 x 234 of the square
        let out = answer([
            // cells of 8: column 10, row 5; the middle of the cell; 64 x 64 (e^ln8 x 8); a person, 0.9 x 0.8
            (row: 5 * 52 + 10, x: 0.5, y: 0.5, w: Float(log(8.0)), h: Float(log(8.0)), there: 0.9, kind: 0, sure: 0.8),
            // cells of 16 (after the 2704 of the first grid): column 3, row 2; 32 wide, 64 tall; a car
            (row: 2704 + 2 * 26 + 3, x: 0, y: 0, w: Float(log(2.0)), h: Float(log(4.0)), there: 1, kind: 2, sure: 0.6),
            // cells of 32 (after 2704 + 676): column 12, row 1; 64 x 32; a dog, and it runs off the right edge
            (row: 3380 + 1 * 13 + 12, x: 0.75, y: 0.5, w: Float(log(2.0)), h: Float(log(1.0)), there: 0.9, kind: 16, sure: 0.9),
            // a bird, however sure, has no label; a person the model half believes is not sure enough (0.9 x 0.5)
            (row: 7, x: 0.5, y: 0.5, w: 1, h: 1, there: 1, kind: 14, sure: 1),
            (row: 9, x: 0.5, y: 0.5, w: 1, h: 1, there: 0.9, kind: 0, sure: 0.5),
            // and one the model is sure of the kind of but not that anything is there
            (row: 11, x: 0.5, y: 0.5, w: 1, h: 1, there: 0.3, kind: 0, sure: 1),
        ])
        let t = Recognition.decode(out, fit: fit, minScore: 0.5).sorted { $0.kind < $1.kind }
        XCTAssertEqual(t.map { $0.kind }, [0, 2, 16])
        // the person: centre (84, 44) in the square, so 52...116 across and 12...76 down
        XCTAssertEqual(t[0].score, 0.72, accuracy: 1e-6)
        XCTAssertEqual(t[0].x, 52.0 / 416, accuracy: 1e-6); XCTAssertEqual(t[0].w, 64.0 / 416, accuracy: 1e-6)
        XCTAssertEqual(t[0].y, 12.0 / 234, accuracy: 1e-6); XCTAssertEqual(t[0].h, 64.0 / 234, accuracy: 1e-6)
        // the car: centre (48, 32), 32 x 64
        XCTAssertEqual(t[1].score, 0.6, accuracy: 1e-6)
        XCTAssertEqual(t[1].x, 32.0 / 416, accuracy: 1e-6); XCTAssertEqual(t[1].w, 32.0 / 416, accuracy: 1e-6)
        XCTAssertEqual(t[1].y, 0, accuracy: 1e-6); XCTAssertEqual(t[1].h, 64.0 / 234, accuracy: 1e-6)
        // the dog: centre (408, 48), 64 x 32, cut at the picture's right edge (416)
        XCTAssertEqual(t[2].x, 376.0 / 416, accuracy: 1e-6); XCTAssertEqual(t[2].x + t[2].w, 1, accuracy: 1e-6)
        XCTAssertEqual(t[2].y, 32.0 / 234, accuracy: 1e-6); XCTAssertEqual(t[2].h, 32.0 / 234, accuracy: 1e-6)
        // an answer that is too short, or a picture of no size, gives nothing
        XCTAssertTrue(Recognition.decode(Array(out.prefix(1000)), fit: fit, minScore: 0.5).isEmpty)
        XCTAssertTrue(Recognition.decode(out, fit: Recognition.fit(width: 0, height: 0), minScore: 0.5).isEmpty)
        // a lower bar lets the half-believed person in
        XCTAssertEqual(Recognition.decode(out, fit: fit, minScore: 0.4).filter { $0.kind == 0 }.count, 2)
    }

    func testABoxBelowThePictureIsLeftOut() {
        // 640 x 360 fills only the top 234 rows of the square: a box wholly in the grey below is of nothing
        let fit = Recognition.fit(width: 640, height: 360)
        let out = answer([(row: 3380 + 10 * 13 + 5, x: 0.5, y: 0.5, w: 0, h: 0, there: 1, kind: 0, sure: 1)])     // centre y 336, 32 tall
        XCTAssertTrue(Recognition.decode(out, fit: fit, minScore: 0.5).isEmpty)
    }

    func testOfBoxesOnOneThingTheSurestIsKept() {
        let a = Recognition.Thing(kind: 0, score: 0.9, x: 0.10, y: 0.10, w: 0.20, h: 0.40)
        let nearly = Recognition.Thing(kind: 0, score: 0.7, x: 0.11, y: 0.11, w: 0.20, h: 0.40)
        let beside = Recognition.Thing(kind: 0, score: 0.6, x: 0.60, y: 0.10, w: 0.20, h: 0.40)
        let otherKind = Recognition.Thing(kind: 2, score: 0.8, x: 0.10, y: 0.10, w: 0.20, h: 0.40)
        XCTAssertEqual(Recognition.overlap(a, a), 1, accuracy: 1e-9)
        XCTAssertEqual(Recognition.overlap(a, beside), 0)
        XCTAssertGreaterThan(Recognition.overlap(a, nearly), 0.8)
        // half over one another: a third in both of what is in either
        XCTAssertEqual(Recognition.overlap(a, Recognition.Thing(kind: 0, score: 1, x: 0.20, y: 0.10, w: 0.20, h: 0.40)), 1.0 / 3, accuracy: 1e-9)
        XCTAssertEqual(Recognition.surest([nearly, beside, a, otherKind]), [a, otherKind, beside])
        // two people who overlap a little are two people
        let close = Recognition.Thing(kind: 0, score: 0.7, x: 0.25, y: 0.10, w: 0.20, h: 0.40)
        XCTAssertEqual(Recognition.surest([a, close]).count, 2)
        XCTAssertEqual(Recognition.surest([a, close], most: 0.1).count, 1)
    }

    func testKindsAndTheirLabels() {
        XCTAssertEqual(Recognition.label(0), "person")
        for k in [1, 2, 3, 5, 7] { XCTAssertEqual(Recognition.label(k), "vehicle") }
        XCTAssertEqual(Recognition.label(15), "cat"); XCTAssertEqual(Recognition.label(16), "dog")
        // an aeroplane, a train, a boat, a bird, a horse and everything after are passed over
        XCTAssertEqual((0..<80).filter { Recognition.label($0) != nil }, [0, 1, 2, 3, 5, 7, 15, 16])
    }

    func testWhatCountsIsSureEnoughAndLargeEnough() {
        let things = [
            Recognition.Thing(kind: 0, score: 0.9, x: 0.1, y: 0.1, w: 0.1, h: 0.30),
            Recognition.Thing(kind: 0, score: 0.95, x: 0.5, y: 0.1, w: 0.01, h: 0.04),        // a person, very sure, but a speck
            Recognition.Thing(kind: 2, score: 0.6, x: 0.3, y: 0.3, w: 0.2, h: 0.10),          // a car
            Recognition.Thing(kind: 7, score: 0.8, x: 0.3, y: 0.3, w: 0.2, h: 0.12),          // the same thing taken for a truck
            Recognition.Thing(kind: 15, score: 0.45, x: 0.3, y: 0.3, w: 0.2, h: 0.2),         // a cat, not sure enough
            Recognition.Thing(kind: 14, score: 0.99, x: 0.3, y: 0.3, w: 0.2, h: 0.2),         // a bird
        ]
        let s = Recognition.seen(things)
        XCTAssertEqual(s.map { $0.label }, ["person", "vehicle"])
        XCTAssertEqual(s[0].score, 0.9); XCTAssertEqual(s[0].box, [0.1, 0.1, 0.1, 0.30])
        XCTAssertEqual(s[1].score, 0.8); XCTAssertEqual(s[1].box, [0.3, 0.3, 0.2, 0.12])      // one vehicle, the surer of the two
        // a smaller least size lets the speck in, and it is then the surer person; a larger one shuts the car out
        XCTAssertEqual(Recognition.seen(things, minHeight: 0.03).first?.score, 0.95)
        XCTAssertEqual(Recognition.seen(things, minHeight: 0.2).map { $0.label }, ["person"])
        XCTAssertEqual(Recognition.seen(things, minScore: 0.4).map { $0.label }, ["person", "vehicle", "cat"])
        XCTAssertEqual(Recognition.seen(things, minScore: 0.92), [])
        // exactly at the bar counts
        XCTAssertEqual(Recognition.seen([Recognition.Thing(kind: 16, score: 0.5, x: 0, y: 0, w: 0.1, h: 0.05)]).map { $0.label }, ["dog"])
    }

    func testOnlyWhatIsWhereThePictureMovedCounts() {
        // a car passes top left (the movement); something bottom right that never moves is taken for a person
        let still = Recognition.Thing(kind: 0, score: 0.7, x: 0.72, y: 0.78, w: 0.10, h: 0.22)
        let car = Recognition.Thing(kind: 2, score: 0.6, x: 0.20, y: 0.30, w: 0.15, h: 0.10)
        let walker = Recognition.Thing(kind: 0, score: 0.55, x: 0.30, y: 0.25, w: 0.05, h: 0.20)
        let moved = [0.18, 0.28, 0.20, 0.14]
        XCTAssertEqual(Recognition.seen([still, car], moved: moved).map { $0.label }, ["vehicle"])
        // the person who is where the movement is counts, though the one who stands still is the surer
        let s = Recognition.seen([still, car, walker], moved: moved)
        XCTAssertEqual(s.map { $0.label }, ["vehicle", "person"])
        XCTAssertEqual(s[1].score, 0.55)
        // with nothing said about where it moved, everything counts
        XCTAssertEqual(Recognition.seen([still, car]).map { $0.label }, ["person", "vehicle"])
        // the edges: touching counts, a little short of touching counts (the movement's cells are coarse), far off does not
        func at(_ x: Double, _ y: Double) -> Recognition.Thing { Recognition.Thing(kind: 0, score: 0.9, x: x, y: y, w: 0.1, h: 0.1) }
        let m = [0.4, 0.4, 0.2, 0.2]
        XCTAssertTrue(Recognition.touches(at(0.45, 0.45), moved: m))            // inside
        XCTAssertTrue(Recognition.touches(at(0.3, 0.3), moved: m))              // corner to corner
        XCTAssertTrue(Recognition.touches(at(0.26, 0.45), moved: m))            // 0.04 to the left
        XCTAssertFalse(Recognition.touches(at(0.24, 0.45), moved: m))           // 0.06 to the left
        XCTAssertTrue(Recognition.touches(at(0.64, 0.45), moved: m)); XCTAssertFalse(Recognition.touches(at(0.66, 0.45), moved: m))
        XCTAssertTrue(Recognition.touches(at(0.45, 0.26), moved: m)); XCTAssertFalse(Recognition.touches(at(0.45, 0.24), moved: m))
        XCTAssertTrue(Recognition.touches(at(0.45, 0.64), moved: m)); XCTAssertFalse(Recognition.touches(at(0.45, 0.66), moved: m))
        XCTAssertFalse(Recognition.touches(at(0.45, 0.45), moved: m, slack: -0.2))
        XCTAssertTrue(Recognition.touches(at(0, 0), moved: []))                 // not a box: nothing is ruled out
    }

    func testALabelCountsOnceSeenInTwoOfTheLastThreePictures() {
        var c = Confirmer()
        XCTAssertEqual(c.feed(["person"], at: 100), [])                          // once is not enough
        XCTAssertEqual(c.feed(["person", "dog"], at: 101), ["person"])           // twice running
        XCTAssertEqual(c.feed(["dog"], at: 102), ["dog"])                        // the dog's second; the person is not in this one
        XCTAssertEqual(c.feed([], at: 103), [])
        XCTAssertEqual(c.feed(["dog"], at: 104), ["dog"])                        // dog, nothing, dog: two of three
        XCTAssertEqual(c.feed([], at: 105), [])
        XCTAssertEqual(c.feed([], at: 106), [])
        XCTAssertEqual(c.feed(["dog"], at: 107), [])                             // nothing, nothing, dog: one of three
        // pictures far apart are not the same visit
        var d = Confirmer()
        XCTAssertEqual(d.feed(["person"], at: 100), [])
        XCTAssertEqual(d.feed(["person"], at: 111), [])
        XCTAssertEqual(d.feed(["person"], at: 112), ["person"])
        // a clock set back does not make old pictures count
        var e = Confirmer()
        XCTAssertEqual(e.feed(["person"], at: 500), [])
        XCTAssertEqual(e.feed(["person"], at: 100), [])
        // other rules can be asked for: three of five
        var f = Confirmer(need: 3, of: 5)
        XCTAssertEqual(f.feed(["cat"], at: 1), []); XCTAssertEqual(f.feed([], at: 2), []); XCTAssertEqual(f.feed(["cat"], at: 3), [])
        XCTAssertEqual(f.feed([], at: 4), []); XCTAssertEqual(f.feed(["cat"], at: 5), ["cat"])
        f.reset()
        XCTAssertEqual(f.feed(["cat"], at: 6), [])
    }

    func testSeenAgainWithinTheCoolDownIsTheSameEvent() {
        var c = LabelCoolDown()
        XCTAssertEqual(c.seconds, 8)                                            // as a rule for detections from outside has it
        XCTAssertNil(c.recent(camera: "a", label: "person", at: 100))
        c.made(camera: "a", label: "person", event: "e1", at: 100)
        XCTAssertEqual(c.recent(camera: "a", label: "person", at: 107.9), "e1")
        XCTAssertNil(c.recent(camera: "a", label: "person", at: 108))           // the cool-down is over
        XCTAssertNil(c.recent(camera: "a", label: "vehicle", at: 101))          // another label
        XCTAssertNil(c.recent(camera: "b", label: "person", at: 101))           // another camera
        XCTAssertNil(c.recent(camera: "a", label: "person", at: 99))            // the clock set back
        // each sighting pushes the end of the cool-down out
        c.made(camera: "a", label: "person", event: "e1", at: 107)
        XCTAssertEqual(c.recent(camera: "a", label: "person", at: 114), "e1")
        c.made(camera: "ab", label: "person", event: "e2", at: 107)
        c.forget(camera: "a")
        XCTAssertNil(c.recent(camera: "a", label: "person", at: 108))
        XCTAssertEqual(c.recent(camera: "ab", label: "person", at: 108), "e2")  // a camera whose name begins the same is not forgotten
        var long = LabelCoolDown(seconds: 30)
        long.made(camera: "a", label: "cat", event: "e3", at: 0)
        XCTAssertEqual(long.recent(camera: "a", label: "cat", at: 29), "e3")
    }

    func testTheEdgeOfABoxIsDrawnAndNothingElse() {
        var rgb = [UInt8](repeating: 0, count: 20 * 10 * 3)
        Recognition.outline(&rgb, width: 20, height: 10, box: [0.25, 0.2, 0.5, 0.6], colour: (1, 2, 3))     // columns 5...15, rows 2...8
        func at(_ x: Int, _ y: Int) -> [UInt8] { Array(rgb[((y * 20 + x) * 3)..<((y * 20 + x) * 3 + 3)]) }
        XCTAssertEqual(at(5, 2), [1, 2, 3]); XCTAssertEqual(at(15, 8), [1, 2, 3]); XCTAssertEqual(at(10, 2), [1, 2, 3]); XCTAssertEqual(at(5, 5), [1, 2, 3])
        XCTAssertEqual(at(6, 3), [1, 2, 3])                                     // the edge is two dots thick
        XCTAssertEqual(at(10, 5), [0, 0, 0])                                    // the middle is left alone
        XCTAssertEqual(at(4, 2), [0, 0, 0]); XCTAssertEqual(at(16, 8), [0, 0, 0]); XCTAssertEqual(at(10, 9), [0, 0, 0])
        // a box that runs off the picture, or is not a box, harms nothing
        Recognition.outline(&rgb, width: 20, height: 10, box: [0.9, 0.9, 5, 5])
        Recognition.outline(&rgb, width: 20, height: 10, box: [0.1, .nan, 0.2, 0.2])
        Recognition.outline(&rgb, width: 20, height: 10, box: [0.1])
        XCTAssertEqual(rgb.count, 600)
    }

    func testAnEventSaysWhereItCameFrom() throws {
        // events stored before the source was kept: something recognised can only have come from outside
        let old = Data(#"[{"id":"a","camera":"c","start":1,"end":2,"peak":0.1,"labels":{"person":1},"hasPicture":true},{"id":"b","camera":"c","start":3,"end":4,"peak":0.2,"labels":{},"hasPicture":false}]"#.utf8)
        let e = try JSONDecoder().decode([CamEvent].self, from: old)
        XCTAssertEqual(e.map { $0.origin }, ["outside", "movement"])
        XCTAssertNil(e[0].source); XCTAssertNil(e[0].box)
        let mine = CamEvent(id: "c", camera: "c", start: 5, end: 5, peak: 0, labels: ["person": 0.8], source: CamEvent.builtIn, box: [0.1, 0.2, 0.3, 0.4])
        XCTAssertEqual(mine.origin, "built-in")
        let back = try JSONDecoder().decode(CamEvent.self, from: JSONEncoder().encode(mine))
        XCTAssertEqual(back, mine)
        // movement working on its own copy of an event does not wipe out who recognised what is in it
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("camdwell-test-" + randomHex(6))
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = EventLog(folder: dir)
        log.merge(mine)
        log.merge(CamEvent(id: "c", camera: "c", start: 5, end: 9, peak: 0.3))
        XCTAssertEqual(log.list(from: 0, to: 100).first?.origin, "built-in")
        XCTAssertEqual(log.list(from: 0, to: 100).first?.box, [0.1, 0.2, 0.3, 0.4])
        XCTAssertEqual(log.list(from: 0, to: 100).first?.end, 9)
        log.merge(CamEvent(id: "c", camera: "c", start: 5, end: 9, peak: 0.3, source: CamEvent.outside))
        XCTAssertEqual(log.list(from: 0, to: 100).first?.origin, "built-in")       // and nobody else can claim it later
    }

    func testTheDetectorsFiguresForPrometheus() {
        var f = HealthFacts(now: 1000, started: 0)
        XCTAssertFalse(HealthJudge.metrics(f, problems: [], version: "1").contains("camdwell_recognition"))      // switched off: no figures
        var g = RecognitionFigures()
        g.looked = 40; g.dropped = 3; g.ms = 2500; g.events = ["person": 2, "vehicle": 5]
        XCTAssertEqual(g.average, 62.5)
        XCTAssertEqual(RecognitionFigures().average, 0)
        f.recognition = g
        let m = HealthJudge.metrics(f, problems: [], version: "1")
        XCTAssertTrue(m.contains("# TYPE camdwell_recognition_pictures_total counter\ncamdwell_recognition_pictures_total 40\n"))
        XCTAssertTrue(m.contains("camdwell_recognition_dropped_total 3\n"))
        XCTAssertTrue(m.contains("camdwell_recognition_events_total{label=\"person\"} 2\ncamdwell_recognition_events_total{label=\"vehicle\"} 5\n"))
        XCTAssertTrue(m.contains("# TYPE camdwell_recognition_milliseconds_average gauge\ncamdwell_recognition_milliseconds_average 62.5\n"))
        // on, and nothing looked at yet: the counts are there and say nought
        f.recognition = RecognitionFigures()
        let none = HealthJudge.metrics(f, problems: [], version: "1")
        XCTAssertTrue(none.contains("camdwell_recognition_pictures_total 0\n") && !none.contains("camdwell_recognition_events_total"))
    }

    func testTheSumOfAFile() {
        XCTAssertEqual(sha256Hex(of: Data("abc".utf8)), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(sha256Hex(of: Data()), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }
}
#endif
