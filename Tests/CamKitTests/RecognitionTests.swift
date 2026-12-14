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

    func testAPictureThatIsNotSquareHasGridsThatAreNotSquare() {
        let wide = Recognition.Shape(width: 640, height: 384)
        // cells of 8: 80 x 48; of 16: 40 x 24; of 32: 20 x 12
        XCTAssertEqual(Recognition.rows(shape: wide), 3840 + 960 + 240)
        XCTAssertEqual(Recognition.rows(shape: .init(416)), Recognition.rows())
        XCTAssertEqual(Recognition.rows(shape: .init(width: 0, height: 384)), 0)
        // a camera's wide picture goes in at its own size, with a strip of grey below; a tall one is made smaller
        XCTAssertEqual(Recognition.fit(width: 640, height: 360, shape: wide), Recognition.Fit(scale: 1, width: 640, height: 360))
        XCTAssertEqual(Recognition.fit(width: 1280, height: 720, shape: wide), Recognition.Fit(scale: 0.5, width: 640, height: 360))
        XCTAssertEqual(Recognition.fit(width: 360, height: 640, shape: wide), Recognition.Fit(scale: 0.6, width: 216, height: 384))
        XCTAssertEqual(Recognition.fit(width: 320, height: 320, shape: wide), Recognition.Fit(scale: 1.2, width: 384, height: 384))      // a square part fills the height
        XCTAssertEqual(Recognition.fit(width: 640, height: 360, shape: .init(416)), Recognition.fit(width: 640, height: 360))
        XCTAssertTrue(wide.usable); XCTAssertTrue(Recognition.Shape(416).usable)
        XCTAssertFalse(Recognition.Shape(width: 640, height: 360).usable)          // 360 is not a whole number of cells of 32
        XCTAssertFalse(Recognition.Shape(width: 0, height: 384).usable); XCTAssertFalse(Recognition.Shape(width: 4096, height: 384).usable)
    }

    func testTheRawAnswerOfAWideModelBecomesBoxes() {
        let wide = Recognition.Shape(width: 640, height: 384)
        let fit = Recognition.fit(width: 640, height: 360, shape: wide)            // the picture at its own size, 24 rows of grey below
        var out = [Float](repeating: 0, count: Recognition.rows(shape: wide) * 85)
        func set(_ row: Int, _ x: Float, _ y: Float, _ w: Float, _ h: Float, _ kind: Int) {
            let i = row * 85
            out[i] = x; out[i + 1] = y; out[i + 2] = w; out[i + 3] = h; out[i + 4] = 1; out[i + 5 + kind] = 0.9
        }
        // cells of 8, 80 across: column 70, row 40 (a column a square grid of 48 does not have); 64 x 64; a person
        set(40 * 80 + 70, 0.5, 0.5, Float(log(8.0)), Float(log(8.0)), 0)
        // cells of 16 (after 3840), 40 across: column 30, row 20; 32 wide, 64 tall; a car
        set(3840 + 20 * 40 + 30, 0, 0, Float(log(2.0)), Float(log(4.0)), 2)
        // cells of 32 (after 3840 + 960), 20 across: column 19, row 5; 64 x 32; a dog that runs off the right edge
        set(4800 + 5 * 20 + 19, 0.75, 0.5, Float(log(2.0)), Float(log(1.0)), 16)
        // the last row of all, in the grey below the picture: column 19, row 11, centre y 368 of 360, 16 tall
        set(4800 + 11 * 20 + 19, 0.5, 0.5, 0, Float(log(0.5)), 0)
        let t = Recognition.decode(out, fit: fit, minScore: 0.5, shape: wide).sorted { $0.kind < $1.kind }
        XCTAssertEqual(t.map { $0.kind }, [0, 2, 16])
        // the person: centre (564, 324), so 532...596 across and 292...356 down, of 640 x 360
        XCTAssertEqual(t[0].x, 532.0 / 640, accuracy: 1e-6); XCTAssertEqual(t[0].w, 64.0 / 640, accuracy: 1e-6)
        XCTAssertEqual(t[0].y, 292.0 / 360, accuracy: 1e-6); XCTAssertEqual(t[0].h, 64.0 / 360, accuracy: 1e-6)
        // the car: centre (480, 320), 32 x 64: 464...496 across, 288...352 down
        XCTAssertEqual(t[1].x, 464.0 / 640, accuracy: 1e-6); XCTAssertEqual(t[1].w, 32.0 / 640, accuracy: 1e-6)
        XCTAssertEqual(t[1].y, 288.0 / 360, accuracy: 1e-6); XCTAssertEqual(t[1].h, 64.0 / 360, accuracy: 1e-6)
        // the dog: centre (632, 176), 64 x 32, cut at the right edge
        XCTAssertEqual(t[2].x, 600.0 / 640, accuracy: 1e-6); XCTAssertEqual(t[2].x + t[2].w, 1, accuracy: 1e-6)
        XCTAssertEqual(t[2].y, 160.0 / 360, accuracy: 1e-6); XCTAssertEqual(t[2].h, 32.0 / 360, accuracy: 1e-6)
        // an answer of the size a square of 416 gives is too short for the wide shape, and gives nothing
        XCTAssertTrue(Recognition.decode(answer([]), fit: fit, minScore: 0.5, shape: wide).isEmpty)
        // the square way of asking gives what it always gave
        let old = answer([(row: 5 * 52 + 10, x: 0.5, y: 0.5, w: Float(log(8.0)), h: Float(log(8.0)), there: 0.9, kind: 0, sure: 0.8)])
        let f416 = Recognition.fit(width: 640, height: 360)
        XCTAssertEqual(Recognition.decode(old, fit: f416, minScore: 0.5), Recognition.decode(old, fit: f416, minScore: 0.5, shape: .init(416)))
    }

    func testTheInputOfAWideModelIsLaidOutRowByRowAtItsOwnWidth() {
        // a picture 8 x 4 into a shape 8 wide and 6 high: at its own size, two rows of grey below
        var rgb = [UInt8]()
        for y in 0..<4 { for x in 0..<8 { rgb += [UInt8(x * 10 + y), 100, 200] } }
        let shape = Recognition.Shape(width: 8, height: 6)
        let i = rgb.withUnsafeBytes { Recognition.input(rgb: $0, width: 8, height: 4, shape: shape) }
        XCTAssertEqual(i.count, 3 * 48)
        for y in 0..<4 { for x in 0..<8 {
            XCTAssertEqual(i[y * 8 + x], 200); XCTAssertEqual(i[48 + y * 8 + x], 100)          // blue first, then green
            XCTAssertEqual(i[96 + y * 8 + x], Float(x * 10 + y))                                // red last, each dot where it was
        } }
        XCTAssertEqual(Array(i[32..<48]), [Float](repeating: 114, count: 16))
        XCTAssertEqual(Array(i[128..<144]), [Float](repeating: 114, count: 16))
        // a square part of it (4 x 4 at the right) fills the height and the left of the view, grey beside it
        let part = rgb.withUnsafeBytes { Recognition.input(rgb: $0, width: 8, height: 4, region: .init(x: 4, y: 0, side: 4), shape: shape) }
        XCTAssertEqual(part[96 + 0], 40); XCTAssertEqual(part[96 + 5 * 8 + 5], 73); XCTAssertEqual(part[96 + 6], 114); XCTAssertEqual(part[96 + 5 * 8 + 7], 114)
        // the square way of asking is the same as a square shape
        let a = rgb.withUnsafeBytes { Recognition.input(rgb: $0, width: 8, height: 4, side: 4) }
        let b = rgb.withUnsafeBytes { Recognition.input(rgb: $0, width: 8, height: 4, shape: .init(4)) }
        XCTAssertEqual(a, b)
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
            Recognition.Thing(kind: 15, score: 0.45, x: 0.3, y: 0.3, w: 0.2, h: 0.2),         // a cat
            Recognition.Thing(kind: 16, score: 0.3, x: 0.6, y: 0.3, w: 0.2, h: 0.2),          // a dog, not sure enough even for one look
            Recognition.Thing(kind: 14, score: 0.99, x: 0.3, y: 0.3, w: 0.2, h: 0.2),         // a bird
            Recognition.Thing(kind: 0, score: 0.5, x: 0.7, y: 0.1, w: 0.1, h: 0.30),          // a second person, elsewhere
        ]
        let s = Recognition.found(things, width: 640, height: 360)
        XCTAssertEqual(s.map { $0.label }, ["person", "vehicle", "person", "cat"])          // surest first; both people
        XCTAssertEqual(s[0].score, 0.9); XCTAssertEqual(s[0].box, [0.1, 0.1, 0.1, 0.30])
        XCTAssertEqual(s[1].score, 0.8); XCTAssertEqual(s[1].box, [0.3, 0.3, 0.2, 0.12])      // one vehicle, the surer of the two
        // a smaller least size lets the speck in; a larger one shuts the car and the cat out
        XCTAssertEqual(Recognition.found(things, minHeight: 0.03, width: 640, height: 360).first?.score, 0.95)
        XCTAssertEqual(Recognition.found(things, minHeight: 0.25, width: 640, height: 360).map { $0.label }, ["person", "person"])
        XCTAssertEqual(Recognition.found(things, minScore: 0.3, width: 640, height: 360).map { $0.label }, ["person", "vehicle", "person", "cat", "dog"])
        XCTAssertEqual(Recognition.found(things, minScore: 0.92, width: 640, height: 360), [])
        // exactly at the bar counts
        XCTAssertEqual(Recognition.found([Recognition.Thing(kind: 16, score: 0.35, x: 0.2, y: 0.2, w: 0.1, h: 0.05)], width: 640, height: 360).map { $0.label }, ["dog"])
    }

    func testAThingMustHaveAShapeItsLabelCanHave() {
        func ok(_ l: String, _ b: [Double], view: [Double] = [0, 0, 1, 1]) -> Bool { Recognition.plausible(l, box: b, width: 640, height: 360, view: view) }
        // a person: upright, sitting (as wide as tall), lying (wider, within limits); not a flat strip, not a pole
        XCTAssertTrue(ok("person", [0.4, 0.3, 0.08, 0.4]))                    // 51 x 144
        XCTAssertTrue(ok("person", [0.4, 0.3, 0.15, 0.25]))                   // 96 x 90
        XCTAssertTrue(ok("person", [0.4, 0.3, 0.2, 0.25]))                    // 128 x 90: 1.42 times as wide
        XCTAssertFalse(ok("person", [0.3, 0.3, 0.4, 0.2]))                    // 256 x 72: no person
        XCTAssertFalse(ok("person", [0.5, 0.2, 0.02, 0.5]))                   // 13 x 180: a pole
        // cut off by the picture's edge only a part shows (head and shoulders at the bottom), so the shape is not judged
        XCTAssertTrue(ok("person", [0.3, 0.8, 0.4, 0.2]))
        // the same for the edge of the part that was looked at
        XCTAssertTrue(ok("person", [0.3, 0.3, 0.4, 0.2], view: [0.3, 0.1, 0.5, 0.8]))
        XCTAssertFalse(ok("person", [0.3, 0.3, 0.4, 0.2], view: [0.2, 0.1, 0.6, 0.8]))
        // a vehicle: side on, head on, a bicycle head on (twice as tall as wide); not a tall thin thing, not a line
        XCTAssertTrue(ok("vehicle", [0.3, 0.4, 0.3, 0.2])); XCTAssertTrue(ok("vehicle", [0.3, 0.4, 0.1, 0.2])); XCTAssertTrue(ok("vehicle", [0.3, 0.4, 0.05, 0.18]))
        XCTAssertFalse(ok("vehicle", [0.5, 0.2, 0.05, 0.5]))                  // 32 x 180
        XCTAssertFalse(ok("vehicle", [0.1, 0.5, 0.7, 0.1]))                   // 448 x 36
        XCTAssertTrue(ok("dog", [0.3, 0.4, 0.1, 0.1])); XCTAssertTrue(ok("cat", [0.3, 0.4, 0.05, 0.15])); XCTAssertFalse(ok("cat", [0.3, 0.2, 0.02, 0.6]))
        // nothing fills almost the whole picture, whatever it is called
        for l in ["person", "vehicle", "dog"] { XCTAssertFalse(ok(l, [0.02, 0.02, 0.96, 0.96])); XCTAssertFalse(ok(l, [0, 0, 1, 1])) }
        XCTAssertTrue(ok("vehicle", [0, 0.2, 1, 0.7]))                        // a lorry close by, across the picture
        XCTAssertFalse(ok("person", [0.1, 0.1, 0, 0.3])); XCTAssertFalse(ok("person", [0.1, 0.1]))
        // and `found` uses it
        XCTAssertEqual(Recognition.found([Recognition.Thing(kind: 0, score: 0.9, x: 0.3, y: 0.3, w: 0.4, h: 0.2)], width: 640, height: 360), [])
    }

    func testTheSquareAroundWhatMoved() {
        typealias R = Recognition.Region
        // something small in the middle of 640 x 360: the least square, 320, around its middle
        XCTAssertEqual(Recognition.region(moved: [0.45, 0.4, 0.1, 0.2], width: 640, height: 360), R(x: 160, y: 20, side: 320))
        // at the picture's edges and corners the square is pushed inside
        XCTAssertEqual(Recognition.region(moved: [0, 0, 0.05, 0.1], width: 640, height: 360), R(x: 0, y: 0, side: 320))
        XCTAssertEqual(Recognition.region(moved: [0.95, 0.9, 0.05, 0.1], width: 640, height: 360), R(x: 320, y: 40, side: 320))
        XCTAssertEqual(Recognition.region(moved: [0.95, 0, 0.05, 0.1], width: 640, height: 360), R(x: 320, y: 0, side: 320))
        XCTAssertEqual(Recognition.region(moved: [0, 0.45, 0.05, 0.1], width: 640, height: 360), R(x: 0, y: 20, side: 320))
        // a larger part: a third again as large as its longer side (256 dots -> 342), which holds all of it
        XCTAssertEqual(Recognition.region(moved: [0.3, 0.1, 0.4, 0.6], width: 640, height: 360), R(x: 149, y: 0, side: 342))
        // the largest that fits: 270 dots grows to the picture's whole height; one dot more and the whole picture is looked at
        XCTAssertEqual(Recognition.region(moved: [0.2, 0.2, 270.0 / 640, 0.3], width: 640, height: 360), R(x: 83, y: 0, side: 360))
        XCTAssertNil(Recognition.region(moved: [0.2, 0.2, 271.0 / 640, 0.3], width: 640, height: 360))
        XCTAssertNil(Recognition.region(moved: [0.4, 0.1, 0.1, 0.8], width: 640, height: 360))          // tall: 288 dots
        XCTAssertNil(Recognition.region(moved: [0, 0, 1, 1], width: 640, height: 360))
        // nothing to go by, or nothing gained: the whole picture
        XCTAssertNil(Recognition.region(moved: [], width: 640, height: 360))
        XCTAssertNil(Recognition.region(moved: [0.1, 0.1, .nan, 0.1], width: 640, height: 360))
        XCTAssertNil(Recognition.region(moved: [0.1, 0.1, 0, 0.1], width: 640, height: 360))
        XCTAssertNil(Recognition.region(moved: [0.1, 0.1, 0.1, 0.1], width: 0, height: 360))
        XCTAssertNil(Recognition.region(moved: [0.4, 0.4, 0.1, 0.1], width: 320, height: 320))          // the square would be the picture
        // a picture lower than the least square: the square is as high as the picture
        XCTAssertEqual(Recognition.region(moved: [0.8, 0.4, 0.1, 0.1], width: 352, height: 288), R(x: 64, y: 0, side: 288))
        // a larger picture: still 320 of its dots, so things come out larger still
        XCTAssertEqual(Recognition.region(moved: [0.5, 0.5, 0.05, 0.05], width: 1280, height: 720), R(x: 512, y: 218, side: 320))
        // wherever the movement is, the square is inside the picture and holds all that moved
        var x: UInt32 = 7
        func next() -> Double { x = x &* 1_664_525 &+ 1_013_904_223; return Double(x >> 8) / Double(1 << 24) }
        for _ in 0..<2000 {
            let w = next() * 0.5, h = next() * 0.8, m = [next() * (1 - w), next() * (1 - h), w, h]
            guard let r = Recognition.region(moved: m, width: 640, height: 360) else { XCTAssertGreaterThan(max(w * 640, h * 360) * 4 / 3, 359); continue }
            XCTAssertTrue(r.x >= 0 && r.y >= 0 && r.x + r.side <= 640 && r.y + r.side <= 360 && r.side >= 320, "\(m) \(r)")
            XCTAssertTrue(Double(r.x) <= m[0] * 640 + 1 && Double(r.x + r.side) >= (m[0] + m[2]) * 640 - 1 && Double(r.y) <= m[1] * 360 + 1 && Double(r.y + r.side) >= (m[1] + m[3]) * 360 - 1, "\(m) \(r)")
        }
        XCTAssertEqual(R(x: 160, y: 18, side: 320).shares(width: 640, height: 360), [0.25, 0.05, 0.5, 320.0 / 360])
    }

    func testABoxFoundInASquareIsPutBackInThePicture() {
        let r = Recognition.Region(x: 160, y: 20, side: 320)
        // the middle quarter of the square: 80 dots from (320, 180)
        let t = Recognition.whole(Recognition.Thing(kind: 2, score: 0.7, x: 0.5, y: 0.5, w: 0.25, h: 0.25), from: r, width: 640, height: 360)
        XCTAssertEqual(t.kind, 2); XCTAssertEqual(t.score, 0.7)
        XCTAssertEqual(t.x, 0.5, accuracy: 1e-12); XCTAssertEqual(t.y, 0.5, accuracy: 1e-12); XCTAssertEqual(t.w, 0.125, accuracy: 1e-12); XCTAssertEqual(t.h, 80.0 / 360, accuracy: 1e-12)
        // the square's own corners are the picture's dots (160, 20) and (480, 340)
        let all = Recognition.whole(Recognition.Thing(kind: 0, score: 1, x: 0, y: 0, w: 1, h: 1), from: r, width: 640, height: 360)
        XCTAssertEqual([all.x, all.y, all.w, all.h], r.shares(width: 640, height: 360))
        // the whole way: the detector's answer for a square of 320 dots made to 416 (1.3 times). A box 130 wide
        // and 260 high around (208, 208) of the 416 is 100 x 200 dots around (160, 160) of the square, which is
        // (320, 180) of the picture.
        let raw = answer([(row: 52 * 26 + 26, x: 0, y: 0, w: Float(log(130.0 / 8)), h: Float(log(260.0 / 8)), there: 1, kind: 0, sure: 0.9)])
        let inSquare = Recognition.decode(raw, fit: Recognition.fit(width: 320, height: 320), minScore: 0.3)
        XCTAssertEqual(inSquare.count, 1)
        let p = Recognition.whole(inSquare[0], from: r, width: 640, height: 360)
        XCTAssertEqual(p.x * 640, 270, accuracy: 0.01); XCTAssertEqual(p.w * 640, 100, accuracy: 0.01)
        XCTAssertEqual(p.y * 360, 80, accuracy: 0.01); XCTAssertEqual(p.h * 360, 200, accuracy: 0.01)
        // the same answer taken for the whole picture would put it elsewhere: the square matters
        let asWhole = Recognition.decode(raw, fit: Recognition.fit(width: 640, height: 360), minScore: 0.3)[0]
        XCTAssertNotEqual(asWhole.x * 640, p.x * 640, accuracy: 20)
    }

    func testTheInputFromASquareIsOnlyThatSquare() {
        // 8 x 4: the left half red, the right half (10, 20, 30). The right half as a square of 4 into 4: unchanged, no grey, no red.
        var rgb = [UInt8]()
        for _ in 0..<4 { for x in 0..<8 { rgb += x < 4 ? [255, 0, 0] : [10, 20, 30] } }
        let right = rgb.withUnsafeBytes { Recognition.input(rgb: $0, width: 8, height: 4, region: .init(x: 4, y: 0, side: 4), side: 4) }
        XCTAssertEqual(Array(right[0..<16]), [Float](repeating: 30, count: 16)); XCTAssertEqual(Array(right[16..<32]), [Float](repeating: 20, count: 16)); XCTAssertEqual(Array(right[32..<48]), [Float](repeating: 10, count: 16))
        // made larger (2 dots to 4) it is still only the square: the red beside it does not seep in
        let large = rgb.withUnsafeBytes { Recognition.input(rgb: $0, width: 8, height: 4, region: .init(x: 4, y: 1, side: 2), side: 4) }
        XCTAssertEqual(Array(large[32..<48]), [Float](repeating: 10, count: 16))
        // a square across the join shows both, each in its place
        let across = rgb.withUnsafeBytes { Recognition.input(rgb: $0, width: 8, height: 4, region: .init(x: 2, y: 0, side: 4), side: 4) }
        XCTAssertEqual(Array(across[32..<36]), [255, 255, 10, 10])
        // with no square it is the whole picture as before, grey below
        let whole = rgb.withUnsafeBytes { Recognition.input(rgb: $0, width: 8, height: 4, side: 4) }
        XCTAssertEqual(Array(whole[8..<16]), [Float](repeating: 114, count: 8))
        // a square that is not inside the picture gives plain grey, not a crash
        for bad in [Recognition.Region(x: 6, y: 0, side: 4), .init(x: 0, y: 1, side: 4), .init(x: -1, y: 0, side: 2), .init(x: 0, y: 0, side: 0)] {
            XCTAssertEqual(rgb.withUnsafeBytes { Recognition.input(rgb: $0, width: 8, height: 4, region: bad, side: 4) }, [Float](repeating: 114, count: 48))
        }
    }

    private func seen(_ label: String, _ score: Double, _ box: [Double]) -> Recognition.Seen { Recognition.Seen(label: label, score: score, box: box) }
    private let spot = [0.4, 0.3, 0.06, 0.3]

    func testAThingIsSaidOnTheMiddleOfItsLastThreeScores() {
        XCTAssertEqual(ThingsSeen.middle([]), 0); XCTAssertEqual(ThingsSeen.middle([0.9]), 0); XCTAssertEqual(ThingsSeen.middle([0.9, 0.7]), 0.7)
        XCTAssertEqual(ThingsSeen.middle([0.9, 0, 0.7]), 0.7); XCTAssertEqual(ThingsSeen.middle([0.2, 0.9, 0.5, 0.8]), 0.8)       // the last three only
        // one look, however sure, says nothing; the second good look does, with the middle score
        var a = ThingsSeen()
        XCTAssertEqual(a.look([seen("person", 0.95, spot)], at: 0).new, [])
        XCTAssertEqual(a.look([seen("person", 0.7, spot)], at: 1).new, [seen("person", 0.7, spot)])
        // two looks, or three, that only just count are not enough (they were, when a label in two of three pictures was)
        var b = ThingsSeen()
        for t in 0..<6 { XCTAssertEqual(b.look([seen("person", 0.55, spot)], at: Double(t)).new, [], "look \(t)") }
        // exactly at the bar is enough
        XCTAssertEqual(b.look([seen("person", 0.6, spot)], at: 6).new, [])                     // 0.55, 0.55, 0.6
        XCTAssertEqual(b.look([seen("person", 0.6, spot)], at: 7).new.count, 1)                // 0.55, 0.6, 0.6
        // a look in between that did not find it counts as nought, and two good ones out of three still do
        var c = ThingsSeen()
        XCTAssertEqual(c.look([seen("person", 0.9, spot)], at: 0).new, [])
        XCTAssertEqual(c.look([], at: 1).new, [])
        XCTAssertEqual(c.look([seen("person", 0.8, spot)], at: 2).new.map { $0.score }, [0.8])
        // one good look among poor ones does not: 0.9, 0.4, then 0.45
        var d = ThingsSeen()
        _ = d.look([seen("person", 0.9, spot)], at: 0)
        XCTAssertEqual(d.look([seen("person", 0.4, spot)], at: 1).new, [])
        XCTAssertEqual(d.look([seen("person", 0.45, spot)], at: 2).new, [])
        XCTAssertEqual(d.look([seen("person", 0.7, spot)], at: 3).new, [])                                // 0.4, 0.45, 0.7
        XCTAssertEqual(d.look([seen("person", 0.7, spot)], at: 4).new.map { $0.score }, [0.7])            // 0.45, 0.7, 0.7
        // below the least score for one look it is as if it was not found
        var e = ThingsSeen()
        _ = e.look([seen("person", 0.9, spot)], at: 0)
        XCTAssertEqual(e.look([seen("person", 0.34, spot)], at: 1).new, [])
        XCTAssertEqual(e.look([seen("person", 0.34, spot)], at: 2).new, [])
        XCTAssertEqual(e.look([seen("person", 0.34, spot)], at: 3).new, [])
        XCTAssertEqual(e.count, 0)                                                              // three misses: no longer remembered
        // looks far apart in time are not counted together
        var f = ThingsSeen()
        _ = f.look([seen("person", 0.9, spot)], at: 0)
        XCTAssertEqual(f.look([seen("person", 0.9, spot)], at: 20).new, [])
        XCTAssertEqual(f.look([seen("person", 0.9, spot)], at: 21).new.count, 1)
        // a look at another part of the picture is not a miss: the thing was simply not looked at
        var g = ThingsSeen()
        _ = g.look([seen("person", 0.9, spot)], at: 0)
        for t in 1...4 { _ = g.look([], view: [0.6, 0, 0.4, 1], at: Double(t)) }
        XCTAssertEqual(g.look([seen("person", 0.9, spot)], at: 5).new.count, 1)
        // labels are apart: a dog where the person was is not the person
        var h = ThingsSeen()
        _ = h.look([seen("person", 0.9, spot)], at: 0)
        XCTAssertEqual(h.look([seen("dog", 0.9, spot)], at: 1).new, [])
    }

    func testAThingOnTheMoveIsFollowedAndSaidAsItGoes() {
        // a person walking across: a tenth of the picture each look, so no two boxes share anything
        var a = ThingsSeen(), said = 0
        for t in 0..<8 {
            let o = a.look([seen("person", 0.8, [0.05 + 0.1 * Double(t), 0.3, 0.06, 0.3])], at: Double(t))
            said += o.new.count
            XCTAssertEqual(o.new.count, t == 0 ? 0 : 1, "look \(t)")           // from the second look on, each look says where it is now
            XCTAssertEqual(o.still, 0)
            if let x = o.new.first?.box.first { XCTAssertEqual(x, 0.05 + 0.1 * Double(t), accuracy: 1e-9) }
        }
        XCTAssertEqual(said, 7)
        XCTAssertEqual(a.count, 1)                                              // one thing, not eight
        // two single sightings far apart are not one thing, and do not make each other sure
        var b = ThingsSeen()
        _ = b.look([seen("person", 0.9, [0.02, 0.3, 0.05, 0.3])], at: 0)
        XCTAssertEqual(b.look([seen("person", 0.9, [0.9, 0.3, 0.05, 0.3])], at: 1).new, [])
        XCTAssertEqual(b.count, 2)
        // when it stops, it is still there and is said no more; when it walks on, it is said again
        var c = ThingsSeen(), news = [Int]()
        let path: [Double] = [0.1, 0.2, 0.3, 0.3, 0.3, 0.3, 0.3, 0.4, 0.5, 0.6]
        for (t, x) in path.enumerated() { news.append(c.look([seen("person", 0.8, [x, 0.3, 0.06, 0.3])], at: Double(t)).new.count) }
        XCTAssertEqual(news, [0, 1, 1, 0, 0, 0, 0, 0, 1, 1])                    // a new thing on the move needs its two looks again
    }

    func testAParkedCarBesideWhichSomeoneWalksIsOneVehicleEvent() {
        var r = ThingsSeen(), vehicles = 0, people = 0, still = 0
        var x: UInt32 = 3
        func jitter() -> Double { x = x &* 1_664_525 &+ 1_013_904_223; return (Double(x >> 8) / Double(1 << 24) - 0.5) * 0.012 }
        func car(_ score: Double = 0.8) -> Recognition.Seen { seen("vehicle", score, [0.5 + jitter(), 0.4 + jitter(), 0.2 + jitter(), 0.2 + jitter()]) }
        // ten looks: the car where it is (its box never quite the same twice), a person walking past in front of it
        for t in 0..<10 {
            let o = r.look([car(), seen("person", 0.75, [0.1 + 0.08 * Double(t), 0.35, 0.05, 0.3])], at: Double(t))
            vehicles += o.new.filter { $0.label == "vehicle" }.count; people += o.new.filter { $0.label == "person" }.count; still += o.still
        }
        XCTAssertEqual(vehicles, 1)
        XCTAssertEqual(people, 9)
        XCTAssertEqual(still, 8)                                                // looks 2 to 9: found, and held back
        // an hour of people and dogs passing, the car seen surer and less sure, missed now and then: nothing more
        for n in 0..<300 {
            let t = 100 + Double(n) * 12
            var f = [seen(n % 2 == 0 ? "person" : "dog", 0.8, [0.05 + Double(n % 9) * 0.1, 0.5, 0.05, 0.2])]
            if n % 7 != 3 { f.append(car(n % 5 == 0 ? 0.4 : 0.9)) }
            vehicles += r.look(f, at: t).new.filter { $0.label == "vehicle" }.count
        }
        XCTAssertEqual(vehicles, 1)
        // looks at one part of the picture only: the half of the car a look shows is the car, not a new thing;
        // and a look that does not reach the car at all neither finds nor misses it
        for n in 0..<20 {
            let t = 4000 + Double(n)
            vehicles += r.look([seen("vehicle", 0.8, [0.5, 0.4, 0.1, 0.2])], view: [0.1, 0.1, 0.5, 0.8], at: t).new.count      // its left half, at the look's right edge
            vehicles += r.look([], view: [0, 0, 0.45, 0.8], at: t + 0.5).new.count
        }
        XCTAssertEqual(vehicles, 1)
        XCTAssertEqual(r.look([car()], at: 4100).still, 1)                      // the whole car again: still the same one, and its whole box was kept
        // someone standing in front hides part of it: the smaller box inside the car's is still the car
        XCTAssertEqual(r.look([seen("vehicle", 0.8, [0.5, 0.42, 0.11, 0.18])], at: 4101).new, [])
        XCTAssertEqual(r.look([seen("vehicle", 0.8, [0.5, 0.42, 0.11, 0.18])], at: 4102).new, [])
        // a car driving past the parked one is another thing: it is said, and the parked one is not said again
        var passing = 0
        for n in 0..<5 {
            let o = r.look([seen("vehicle", 0.95, [0.1 + 0.12 * Double(n), 0.55, 0.22, 0.22]), car()], at: 4200 + Double(n))
            passing += o.new.count
            XCTAssertEqual(o.still, 1, "look \(n)")
            XCTAssertTrue(o.new.allSatisfy { $0.box[1] > 0.5 })
        }
        XCTAssertEqual(passing, 4)
    }

    func testAThingWronglySeenThatNeverMovesIsSaidAtMostOnce() {
        // a bush taken for a person: found in most looks, surely in some, through a night of looks
        var r = ThingsSeen(), said = 0
        let bush = [0.7, 0.2, 0.08, 0.35]
        var x: UInt32 = 11
        for n in 0..<2000 {
            x = x &* 1_664_525 &+ 1_013_904_223
            let roll = Int(x >> 16) % 10, t = Double(n) * 9
            let f: [Recognition.Seen] = roll < 3 ? [] : [seen("person", roll < 6 ? 0.5 : 0.75, [bush[0] + Double(roll) * 0.001, bush[1], bush[2], bush[3] - Double(roll) * 0.002])]
            said += r.look(f, at: t).new.count
        }
        XCTAssertEqual(said, 1)
        // five looks in a row without it, and long gaps with no look at all, do not make it new
        for t in 0..<5 { _ = r.look([], at: 20000 + Double(t)) }
        XCTAssertEqual(r.look([seen("person", 0.9, bush)], at: 30000).new, [])
        XCTAssertEqual(r.look([seen("person", 0.9, bush)], at: 30001).new, [])
        // a thing never sure enough is never said at all
        var q = ThingsSeen()
        for n in 0..<500 { XCTAssertEqual(q.look([seen("person", n % 3 == 0 ? 0.7 : 0.45, bush)], at: Double(n)).new, []) }
    }

    func testACarPassingInFrontOfAParkedLorryDoesNotMakeTheLorryNews() {
        var r = ThingsSeen(), said = [Double]()
        let lorry = [0.3, 0.3, 0.4, 0.4]
        for t in 0..<6 { said += r.look([seen("vehicle", 0.7, lorry)], at: Double(t)).new.map { _ in Double(t) } }
        XCTAssertEqual(said, [1])
        // a car, surer than the lorry, goes by in front of it: a smaller box inside the lorry's own
        var news = 0
        for (n, x) in [0.30, 0.36, 0.42, 0.48].enumerated() {
            news += r.look([seen("vehicle", 0.9, [x, 0.42, 0.22, 0.26]), seen("vehicle", 0.7, lorry)], at: 10 + Double(n)).new.count
        }
        // and when it has gone the lorry is still only the lorry
        for t in 0..<6 { XCTAssertEqual(r.look([seen("vehicle", 0.7, lorry)], at: 20 + Double(t)).new, []) }
        XCTAssertLessThanOrEqual(r.count, 2)
        _ = news
    }

    func testAStillThingWhoseBoxShakesIsSaidOnce() {
        // the same bush, drawn now tall and now short, so that two looks share less than half
        var r = ThingsSeen(), said = 0
        let tall = [0.70, 0.20, 0.08, 0.36], short = [0.71, 0.29, 0.07, 0.17]
        for n in 0..<400 { said += r.look([seen("person", 0.8, n % 3 == 1 ? short : tall)], at: Double(n) * 2).new.count }
        XCTAssertEqual(said, 1)
        XCTAssertEqual(r.count, 1)
    }

    func testACarThatDrivesAwayAndAnotherThatComesLaterAreNews() {
        let place = [0.5, 0.4, 0.2, 0.2]
        var r = ThingsSeen(), events = [Double]()
        func look(_ f: [Recognition.Seen], _ t: Double) { if !r.look(f, at: t).new.isEmpty { events.append(t) } }
        for t in 0..<5 { look([seen("vehicle", 0.8, place)], Double(t)) }
        XCTAssertEqual(events, [1])                                             // parked: said once
        // it drives off: its box leaves the place, further each look. It has clearly moved, so it is news.
        for n in 1...3 { look([seen("vehicle", 0.8, [0.5 - 0.12 * Double(n), 0.4, 0.2, 0.2])], 100 + Double(n)) }
        XCTAssertEqual(events, [1, 102, 103])                                   // said from its second look on the move, as one event that goes on
        // the place stands empty. A few looks later another car there is not yet believed to be another...
        var soon = r
        XCTAssertEqual(soon.look([seen("vehicle", 0.8, place)], at: 110).new, [])
        XCTAssertEqual(soon.look([seen("vehicle", 0.8, place)], at: 111).new, [])
        // ...but once the place has been looked at and found empty ten times in a row, and two minutes have gone
        // by since the car was last seen there, it is forgotten, and a car standing there later is a new one
        for n in 0..<6 { look([], 120 + Double(n)) }
        XCTAssertEqual(r.count, 2)                                              // nine misses: the parked car, and the one that drove off
        look([], 126)
        XCTAssertEqual(r.count, 1)                                              // the parked one is forgotten; the other was seen at 103, too short a while ago
        for n in 0..<3 { look([], 127 + Double(n)) }
        XCTAssertEqual(r.count, 1)
        look([], 230)
        XCTAssertEqual(r.count, 0)
        look([seen("vehicle", 0.8, place)], 5000); look([seen("vehicle", 0.8, place)], 5001); look([seen("vehicle", 0.8, place)], 5002)
        XCTAssertEqual(events, [1, 102, 103, 5001])
        // misses alone are not enough while it was seen a moment ago; time alone is not enough without looks
        var m = ThingsSeen()
        _ = m.look([seen("vehicle", 0.8, place)], at: 0); _ = m.look([seen("vehicle", 0.8, place)], at: 1)
        for n in 0..<20 { _ = m.look([], at: 2 + Double(n)) }
        XCTAssertEqual(m.count, 1)
        var w = ThingsSeen()
        _ = w.look([seen("vehicle", 0.8, place)], at: 0); _ = w.look([seen("vehicle", 0.8, place)], at: 1)
        XCTAssertEqual(w.look([seen("vehicle", 0.8, place)], at: 90000).new, [])
        for n in 0..<5 { _ = w.look([], at: 90010 + Double(n)) }
        XCTAssertEqual(w.count, 1)                                              // five misses: too few
        XCTAssertEqual(w.look([seen("vehicle", 0.8, place)], at: 90020).still, 1)
        // a vehicle must share more with the remembered box than a person need: half a box aside is another car, or it has moved
        var v = ThingsSeen(), p = ThingsSeen()
        for t in 0..<4 { _ = v.look([seen("vehicle", 0.8, place)], at: Double(t)); _ = p.look([seen("person", 0.8, spot)], at: Double(t)) }
        XCTAssertEqual(v.look([seen("vehicle", 0.8, [0.5 + 0.2 * 0.3, 0.4, 0.2, 0.2])], at: 4).still, 0)        // shares 0.54
        XCTAssertEqual(p.look([seen("person", 0.8, [0.4 + 0.06 * 0.3, 0.3, 0.06, 0.3])], at: 4).still, 1)
        XCTAssertEqual(p.look([seen("person", 0.8, [0.4 + 0.06 * 0.7, 0.3, 0.06, 0.3])], at: 5).still, 0)       // shares 0.43 with where it was last
    }

    func testWhatIsRememberedIsBounded() {
        var r = ThingsSeen()
        // a hundred different things at once, twice over: all are counted, no more than there is room for are kept
        let many = (0..<100).map { seen("person", 0.9 - Double($0) * 0.001, [Double($0 % 10) * 0.1, Double($0 / 10) * 0.1, 0.03, 0.08]) }
        _ = r.look(many, at: 0)
        XCTAssertEqual(r.count, r.rules.room)
        XCTAssertLessThanOrEqual(r.look(many, at: 1).new.count, r.rules.room)
        XCTAssertEqual(r.count, r.rules.room)
        for t in 2..<200 { _ = r.look([seen("dog", 0.9, [Double(t % 17) * 0.05, Double(t % 13) * 0.07, 0.04, 0.04])], at: Double(t) * 30); XCTAssertLessThanOrEqual(r.count, r.rules.room) }
        // a clock put back, a box that is not one, a view that is not one: no crash, and nothing believed from before
        _ = r.look([seen("person", 0.9, [0.1, 0.1]), seen("person", 0.9, [0.1, 0.1, 0, 0.2])], view: [1], at: 1e6, aspect: 0)
        _ = r.look([], at: 5)
        XCTAssertEqual(r.count, 0)
        r.reset()
        XCTAssertEqual(r.look([seen("person", 0.9, spot)], at: 0), ThingsSeen.Outcome(new: [], still: 0))
    }

    func testTheSharedPartOfTwoBoxes() {
        XCTAssertEqual(Recognition.overlap([0, 0, 0.2, 0.2], [0.1, 0, 0.2, 0.2]), 1.0 / 3, accuracy: 1e-12)
        XCTAssertEqual(Recognition.overlap([0, 0, 0.2, 0.2], [0.2, 0, 0.2, 0.2]), 0)
        XCTAssertEqual(Recognition.overlap([0, 0, 0.2, 0.2], [0, 0, 0.2]), 0)
        let half = Recognition.part(of: [0.5, 0.4, 0.2, 0.2], in: [0.1, 0.1, 0.5, 0.8])                   // the left half
        XCTAssertEqual(half[0], 0.5); XCTAssertEqual(half[1], 0.4); XCTAssertEqual(half[2], 0.1, accuracy: 1e-12); XCTAssertEqual(half[3], 0.2, accuracy: 1e-12)
        XCTAssertEqual(Recognition.part(of: [0.5, 0.4, 0.2, 0.2], in: [0, 0, 0.3, 1])[2], 0)
        XCTAssertEqual(Recognition.overlap(Recognition.part(of: [0.5, 0.4, 0.2, 0.2], in: [0, 0, 1, 1]), [0.5, 0.4, 0.2, 0.2]), 1, accuracy: 1e-9)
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
        g.looked = 40; g.dropped = 3; g.ms = 2500; g.events = ["person": 2, "vehicle": 5]; g.still = 17
        XCTAssertEqual(g.average, 62.5)
        XCTAssertEqual(RecognitionFigures().average, 0)
        f.recognition = g
        let m = HealthJudge.metrics(f, problems: [], version: "1")
        XCTAssertTrue(m.contains("# TYPE camdwell_recognition_pictures_total counter\ncamdwell_recognition_pictures_total 40\n"))
        XCTAssertTrue(m.contains("camdwell_recognition_dropped_total 3\n"))
        XCTAssertTrue(m.contains("camdwell_recognition_events_total{label=\"person\"} 2\ncamdwell_recognition_events_total{label=\"vehicle\"} 5\n"))
        XCTAssertTrue(m.contains("# TYPE camdwell_recognition_still_total counter\ncamdwell_recognition_still_total 17\n"))
        XCTAssertTrue(m.contains("# TYPE camdwell_recognition_milliseconds_average gauge\ncamdwell_recognition_milliseconds_average 62.5\n"))
        // on, and nothing looked at yet: the counts are there and say nought
        f.recognition = RecognitionFigures()
        let none = HealthJudge.metrics(f, problems: [], version: "1")
        XCTAssertTrue(none.contains("camdwell_recognition_pictures_total 0\n") && !none.contains("camdwell_recognition_events_total"))
    }

    func testTheSumOfAFile() {
        XCTAssertEqual(sha256Hex(of: Data("abc".utf8)), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(sha256Hex(of: Data()), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        let legacy = passwordHash("correct horse", salt: "salt")
        XCTAssertTrue(passwordHashMatches("correct horse", salt: "salt", stored: legacy))
        XCTAssertFalse(passwordHashMatches("wrong horse", salt: "salt", stored: legacy))
        if let encoded = argon2idPasswordHash("correct horse", salt: "0123456789abcdef"), encoded.hasPrefix("$argon2id$") {
            XCTAssertTrue(passwordHashMatches("correct horse", salt: "0123456789abcdef", stored: encoded))
            XCTAssertFalse(passwordHashMatches("wrong horse", salt: "0123456789abcdef", stored: encoded))
        }
    }
}
#endif
