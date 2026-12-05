import Foundation

/// Telling what is in a picture (a person, a vehicle, a cat, a dog) with the server's own detector: everything that
/// is plain arithmetic and deciding, on plain values, so that each piece can be tested by itself. The detector is
/// YOLOX-Tiny (Apache-2.0), run by the server through ONNX Runtime; neither is part of CamKit.
///
/// The steps follow YOLOX's own ONNX example (demo/ONNXRuntime/onnx_inference.py): the picture is made to fit a
/// square of 416, top left, on grey; the colours go in as blue, green, red, 0...255, unchanged; the answer is a row
/// of numbers for each cell of three grids, which `decode` turns into boxes.
///
/// Around the detector, in the order things happen: a square part of the picture around what moved is cut out
/// (`region`), so that small things reach the detector at their own size or larger; what it finds is put back in
/// the whole picture's terms (`whole`) and sifted by kind, size and shape (`found`); and `ThingsSeen` remembers
/// what is where, so that a thing is announced once it has scored well in two of three looks, and a thing that
/// stands still is announced once and not each time something passes it.
public enum Recognition {
    /// The side of the square the detector looks at.
    public static let side = 416

    /// How a picture is fitted into the square: scaled by `scale` to `width` x `height`, placed top left.
    public struct Fit: Equatable {
        public let scale: Double
        public let width: Int
        public let height: Int
    }

    public static func fit(width: Int, height: Int, side: Int = side) -> Fit { fit(width: width, height: height, shape: Shape(side)) }

    /// The size of the picture a detection model takes, in dots. YOLOX-Tiny as the YOLOX project gives it out takes
    /// a square of 416; a model made for another size (640 wide and 384 high suits a camera's wide picture) says
    /// so itself, and everything here is worked out from what it says.
    public struct Shape: Equatable, Sendable {
        public let width: Int, height: Int
        public init(width: Int, height: Int) { self.width = width; self.height = height }
        public init(_ side: Int) { width = side; height = side }
        /// Whether a YOLOX model can have this size: each side a whole number of its largest cells, and not huge.
        public var usable: Bool { width >= 32 && height >= 32 && width <= 2048 && height <= 2048 && width % 32 == 0 && height % 32 == 0 }
    }

    /// How a picture is fitted into the detector's `shape`: as large as goes in whole, placed top left.
    public static func fit(width: Int, height: Int, shape: Shape) -> Fit {
        guard width > 0, height > 0, shape.width > 0, shape.height > 0 else { return Fit(scale: 1, width: 0, height: 0) }
        let r = min(Double(shape.height) / Double(height), Double(shape.width) / Double(width))
        return Fit(scale: r, width: min(Int(Double(width) * r), shape.width), height: min(Int(Double(height) * r), shape.height))
    }

    /// A square part of a picture, in the picture's own dots.
    public struct Region: Equatable {
        public var x: Int, y: Int, side: Int
        public init(x: Int, y: Int, side: Int) { self.x = x; self.y = y; self.side = side }
        /// The same as shares of a picture of this size: x, y, width, height.
        public func shares(width: Int, height: Int) -> [Double] {
            guard width > 0, height > 0 else { return [0, 0, 1, 1] }
            return [Double(x) / Double(width), Double(y) / Double(height), Double(side) / Double(width), Double(side) / Double(height)]
        }
    }

    /// The square part of the picture the detector should look at when `moved` (x, y, width, height as shares of
    /// the picture) is where the picture changed: around the middle of that part, a third again as large as its
    /// longer side (`grow`), never smaller than `least` dots, and wholly inside the picture. Made to the detector's
    /// 416 (or to the shorter side of a model that takes a wider picture) this shows things at their own size or larger, where the whole of a 640 x 360 picture fitted into 416
    /// shows them a third smaller. nil means the whole picture is to be looked at: the part that moved is too
    /// large for a square inside the picture, or nothing says where it was.
    public static func region(moved m: [Double], width: Int, height: Int, least: Int = 320, grow: Double = 1.0 / 3) -> Region? {
        guard m.count == 4, m.allSatisfy({ $0.isFinite && abs($0) <= 4 }), width > 0, width <= 1 << 20, height <= 1 << 20, height > 0, m[2] > 0, m[3] > 0 else { return nil }
        let room = min(width, height)
        let want = Int((max(m[2] * Double(width), m[3] * Double(height)) * (1 + grow)).rounded(.up))
        guard want <= room else { return nil }
        let side = min(max(want, least), room)
        guard side < width || side < height else { return nil }           // the square would be the whole picture
        let cx = (m[0] + m[2] / 2) * Double(width), cy = (m[1] + m[3] / 2) * Double(height)
        return Region(x: min(max(Int((cx - Double(side) / 2).rounded()), 0), width - side), y: min(max(Int((cy - Double(side) / 2).rounded()), 0), height - side), side: side)
    }

    /// A box found in `region` (its place given as shares of that region), in the whole picture's terms.
    public static func whole(_ t: Thing, from r: Region, width: Int, height: Int) -> Thing {
        guard width > 0, height > 0 else { return t }
        let sx = Double(r.side) / Double(width), sy = Double(r.side) / Double(height)
        return Thing(kind: t.kind, score: t.score, x: Double(r.x) / Double(width) + t.x * sx, y: Double(r.y) / Double(height) + t.y * sy, w: t.w * sx, h: t.h * sy)
    }

    /// The detector's input from a picture stored as red, green, blue bytes: `3 * side * side` numbers, all the blue
    /// first, then the green, then the red, each row by row. What the picture does not cover is grey (114).
    /// With a `region`, only that square of the picture is used; it fills the input of a square model, and
    /// the square at the left of a wider one.
    public static func input(rgb: UnsafeRawBufferPointer, width: Int, height: Int, region: Region? = nil, side: Int = side) -> [Float] {
        input(rgb: rgb, width: width, height: height, region: region, shape: Shape(side))
    }

    /// The same for a detector whose picture is not square: `3 * shape.width * shape.height` numbers.
    public static func input(rgb: UnsafeRawBufferPointer, width: Int, height: Int, region: Region? = nil, shape: Shape) -> [Float] {
        guard shape.width > 0, shape.height > 0 else { return [] }
        let plane = shape.width * shape.height
        var out = [Float](repeating: 114, count: 3 * plane)
        // the part of the picture that is used: all of it, or the region where that lies inside it
        var ox = 0, oy = 0, cw = width, ch = height
        if let r = region {
            guard r.side > 0, r.x >= 0, r.y >= 0, r.x + r.side <= width, r.y + r.side <= height else { return out }
            ox = r.x; oy = r.y; cw = r.side; ch = r.side
        }
        let f = fit(width: cw, height: ch, shape: shape)
        guard f.width > 0, f.height > 0, width > 0, height > 0, rgb.count >= width * height * 3 else { return out }
        let sx = Double(cw) / Double(f.width), sy = Double(ch) / Double(f.height)
        // where each column falls in the picture, worked out once: the two columns it lies between and how far along
        var x0 = [Int](repeating: 0, count: f.width), x1 = x0, wx = [Float](repeating: 0, count: f.width)
        for x in 0..<f.width {
            let p = min(max((Double(x) + 0.5) * sx - 0.5, 0), Double(cw - 1))
            x0[x] = ox + Int(p); x1[x] = ox + min(Int(p) + 1, cw - 1); wx[x] = Float(p - Double(Int(p)))
        }
        out.withUnsafeMutableBufferPointer { o in
            for y in 0..<f.height {
                let p = min(max((Double(y) + 0.5) * sy - 0.5, 0), Double(ch - 1))
                let r0 = (oy + Int(p)) * width * 3, r1 = (oy + min(Int(p) + 1, ch - 1)) * width * 3, wy = Float(p - Double(Int(p)))
                let row = y * shape.width
                for x in 0..<f.width {
                    let a = r0 + x0[x] * 3, b = r0 + x1[x] * 3, c = r1 + x0[x] * 3, d = r1 + x1[x] * 3, u = wx[x]
                    for ch in 0..<3 {
                        let top = Float(rgb[a + ch]) * (1 - u) + Float(rgb[b + ch]) * u
                        let bottom = Float(rgb[c + ch]) * (1 - u) + Float(rgb[d + ch]) * u
                        // whole numbers, as a picture of bytes would hold; red is the third plane, blue the first
                        o[(2 - ch) * plane + row + x] = (top * (1 - wy) + bottom * wy).rounded()
                    }
                }
            }
        }
        return out
    }

    /// One box the detector gave: which of its eighty kinds, how sure (0...1), and where, as shares of the picture.
    public struct Thing: Equatable {
        public var kind: Int
        public var score: Double
        public var x: Double, y: Double, w: Double, h: Double
        public init(kind: Int, score: Double, x: Double, y: Double, w: Double, h: Double) {
            self.kind = kind; self.score = score; self.x = x; self.y = y; self.w = w; self.h = h
        }
    }

    /// The kinds that are kept, and what each is called on the timeline. Everything else the detector knows
    /// (benches, birds, umbrellas) is passed over.
    public static func label(_ kind: Int) -> String? {
        switch kind {
        case 0: return "person"
        case 1, 2, 3, 5, 7: return "vehicle"          // bicycle, car, motorcycle, bus, truck
        case 15: return "cat"
        case 16: return "dog"
        default: return nil
        }
    }

    /// How many rows the detector's answer has for a square of this side: one for each cell of the three grids.
    public static func rows(side: Int = side) -> Int { rows(shape: Shape(side)) }

    /// The same for a picture that is not square: each grid has as many cells across as the width holds and as
    /// many down as the height holds.
    public static func rows(shape: Shape) -> Int { [8, 16, 32].reduce(0) { $0 + (max(shape.width, 0) / $1) * (max(shape.height, 0) / $1) } }

    /// Turns the detector's raw answer into boxes. Each row is: centre x and y within its cell, width and height as
    /// logarithms (all four in cells of 8, 16 or 32 pixels), how sure it is that anything is there, then how sure of
    /// each kind. A box's score is the one times the other. Only the kinds with a label are looked at.
    public static func decode(_ out: [Float], fit f: Fit, minScore: Double, side: Int = side, kinds: Int = 80) -> [Thing] {
        decode(out, fit: f, minScore: minScore, shape: Shape(side), kinds: kinds)
    }

    /// The same for a detector whose picture is not square. The rows come grid by grid (cells of 8, then 16, then
    /// 32), each grid row by row from the top, as the YOLOX project's own export lays them out.
    public static func decode(_ out: [Float], fit f: Fit, minScore: Double, shape: Shape, kinds: Int = 80) -> [Thing] {
        let width = 5 + kinds
        guard f.width > 0, f.height > 0, kinds > 0, shape.width > 0, shape.height > 0, out.count >= rows(shape: shape) * width else { return [] }
        let wanted = (0..<kinds).filter { label($0) != nil }
        var found = [Thing]()
        var row = 0
        for stride in [8, 16, 32] {
            let across = shape.width / stride, down = shape.height / stride
            for gy in 0..<down {
                for gx in 0..<across {
                    defer { row += 1 }
                    let i = row * width
                    let there = Double(out[i + 4])
                    guard there >= minScore else { continue }          // times at most 1, it cannot pass
                    for k in wanted {
                        let score = there * Double(out[i + 5 + k])
                        guard score >= minScore else { continue }
                        let cx = (Double(out[i]) + Double(gx)) * Double(stride), cy = (Double(out[i + 1]) + Double(gy)) * Double(stride)
                        let w = exp(Double(out[i + 2])) * Double(stride), h = exp(Double(out[i + 3])) * Double(stride)
                        guard w.isFinite, h.isFinite, cx.isFinite, cy.isFinite else { continue }
                        // from the square back to the picture, and cut to its edges
                        let x0 = min(max((cx - w / 2) / Double(f.width), 0), 1), x1 = min(max((cx + w / 2) / Double(f.width), 0), 1)
                        let y0 = min(max((cy - h / 2) / Double(f.height), 0), 1), y1 = min(max((cy + h / 2) / Double(f.height), 0), 1)
                        guard x1 > x0, y1 > y0 else { continue }
                        found.append(Thing(kind: k, score: min(score, 1), x: x0, y: y0, w: x1 - x0, h: y1 - y0))
                    }
                }
            }
        }
        return found
    }

    /// How much two boxes share: the part in both over the part in either, 0...1.
    public static func overlap(_ a: Thing, _ b: Thing) -> Double {
        let w = min(a.x + a.w, b.x + b.w) - max(a.x, b.x), h = min(a.y + a.h, b.y + b.h) - max(a.y, b.y)
        guard w > 0, h > 0 else { return 0 }
        let both = w * h, either = a.w * a.h + b.w * b.h - both
        return either > 0 ? both / either : 0
    }

    /// The detector gives many boxes for one thing. Of boxes of the same kind that share more than `most`, only the
    /// surest is kept. Boxes of different kinds never remove one another. Surest first.
    public static func surest(_ things: [Thing], most: Double = 0.45) -> [Thing] {
        var kept = [Thing]()
        for t in things.sorted(by: { $0.score > $1.score }) where !kept.contains(where: { $0.kind == t.kind && overlap($0, t) > most }) { kept.append(t) }
        return kept
    }

    /// Something recognised in a picture, ready for the timeline.
    public struct Seen: Equatable {
        public var label: String
        public var score: Double
        /// x, y, width, height as shares of the picture.
        public var box: [Double]
        public init(label: String, score: Double, box: [Double]) { self.label = label; self.score = score; self.box = box }
    }

    /// Whether a box (x, y, width, height as shares of a picture `width` x `height` dots) can be a thing of this
    /// label at all, by its size and shape. The limits are wide, so as to lose nothing real: nothing fills almost
    /// the whole picture; a person is not much wider than tall (lying down is allowed for: up to 1.6 times) and
    /// not a thin pole; a vehicle is not a tall thin thing nor a long flat line; a cat or a dog is neither.
    /// A box cut off by the edge of what was looked at (`view`, as shares of the picture) shows only a part of
    /// the thing, so its shape is not judged.
    public static func plausible(_ label: String, box b: [Double], width: Int, height: Int, view: [Double] = [0, 0, 1, 1]) -> Bool {
        guard b.count == 4, view.count == 4, b[2] > 0, b[3] > 0 else { return false }
        if b[2] * b[3] > 0.8 { return false }
        let edge = 0.012
        if b[0] <= view[0] + edge || b[1] <= view[1] + edge || b[0] + b[2] >= view[0] + view[2] - edge || b[1] + b[3] >= view[1] + view[3] - edge { return true }
        let w = b[2] * Double(width), h = b[3] * Double(height)
        switch label {
        case "person": return w <= h * 1.6 && h <= w * 6
        case "vehicle": return h <= w * 3 && w <= h * 6
        default: return h <= w * 4 && w <= h * 5
        }
    }

    /// What counts in one look: of a kind with a label, sure enough for a single look (`minScore`), tall enough (as
    /// a share of the picture's height: a person far down the road is a few dots, and a few dots are often wrong),
    /// and of a size and shape the label can have. Of boxes with the same label on the same thing (a car that is
    /// also called a truck) the surest is kept. Surest first. Whether any of it is news is for `ThingsSeen`.
    public static func found(_ things: [Thing], minScore: Double = 0.35, minHeight: Double = 0.05, width: Int, height: Int, view: [Double] = [0, 0, 1, 1], most: Double = 0.45) -> [Seen] {
        var kept = [Seen]()
        for t in things.sorted(by: { $0.score > $1.score }) where t.score >= minScore && t.h >= minHeight {
            guard let l = label(t.kind) else { continue }
            let s = Seen(label: l, score: t.score, box: [t.x, t.y, t.w, t.h])
            guard plausible(l, box: s.box, width: width, height: height, view: view), !kept.contains(where: { $0.label == l && overlap($0.box, s.box) > most }) else { continue }
            kept.append(s)
        }
        return kept
    }

    /// How much two boxes (x, y, width, height) share: the part in both over the part in either, 0...1.
    public static func overlap(_ a: [Double], _ b: [Double]) -> Double {
        guard a.count == 4, b.count == 4 else { return 0 }
        let w = min(a[0] + a[2], b[0] + b[2]) - max(a[0], b[0]), h = min(a[1] + a[3], b[1] + b[3]) - max(a[1], b[1])
        guard w > 0, h > 0 else { return 0 }
        let both = w * h, either = a[2] * a[3] + b[2] * b[3] - both
        return either > 0 ? both / either : 0
    }

    /// The part of box `a` that lies inside box `b`, as a box; of no width or height when there is none.
    public static func part(of a: [Double], in b: [Double]) -> [Double] {
        guard a.count == 4, b.count == 4 else { return [0, 0, 0, 0] }
        let x0 = max(a[0], b[0]), y0 = max(a[1], b[1]), x1 = min(a[0] + a[2], b[0] + b[2]), y1 = min(a[1] + a[3], b[1] + b[3])
        return x1 > x0 && y1 > y0 ? [x0, y0, x1 - x0, y1 - y0] : [x0, y0, 0, 0]
    }

    /// Draws the edge of a box on a picture of red, green, blue bytes, so that whoever looks at an event's picture
    /// sees what was meant. `box` is x, y, width, height as shares of the picture.
    public static func outline(_ rgb: inout [UInt8], width: Int, height: Int, box: [Double], colour: (UInt8, UInt8, UInt8) = (255, 220, 0)) {
        guard box.count == 4, width > 0, height > 0, rgb.count >= width * height * 3, box.allSatisfy({ $0.isFinite }) else { return }
        let x0 = min(max(Int(box[0] * Double(width)), 0), width - 1), y0 = min(max(Int(box[1] * Double(height)), 0), height - 1)
        let x1 = min(max(Int((box[0] + box[2]) * Double(width)), x0), width - 1), y1 = min(max(Int((box[1] + box[3]) * Double(height)), y0), height - 1)
        func dot(_ x: Int, _ y: Int) {
            guard x >= 0, y >= 0, x < width, y < height else { return }
            let i = (y * width + x) * 3
            rgb[i] = colour.0; rgb[i + 1] = colour.1; rgb[i + 2] = colour.2
        }
        for t in 0..<2 {
            for x in x0...x1 { dot(x, y0 + t); dot(x, y1 - t) }
            for y in y0...y1 { dot(x0 + t, y); dot(x1 - t, y) }
        }
    }
}

/// What one camera's detector has seen and where, kept in memory only, so that three questions can be answered for
/// each thing found in a look: is it sure enough over several looks to be said; is it the same thing that was said
/// before, still standing where it stood; or is it news.
///
/// Sure enough: a thing counts in one look from a low score (`floor`), but is announced only when the middle one of
/// its last three scores reaches `bar`, a look that covered its place and did not find it counting as 0. So two
/// good looks out of three are needed, and two that just scrape by are not enough.
///
/// The same thing: a box with the same label that shares enough with a remembered one (`sameVehicle`, `sameOther`)
/// is that thing still there, and makes no event after its first. A parked car beside which people walk all day
/// is announced once; so is a bush that the detector takes for a person. Looks are often of one part of the
/// picture only, so the two boxes are compared by the parts of them that both looks could see.
///
/// News: a thing nothing remembered matches. A remembered thing that moves is followed from look to look while it
/// is on the move (the nearest of its label within reach), and is said again as it goes, which keeps its event
/// going; once it has stood in one place for two looks it is settled, and is only ever matched in that place, so
/// that a car driving off from where it was parked is a new thing on the move.
///
/// Forgetting: a thing that was announced is forgotten only after `misses` looks in a row that covered its place
/// and did not find it, and not sooner than `gone` seconds after it was last seen. Looks come about once a
/// second and only while something moves, and a detector often misses a thing for a look or two, so a count of
/// looks alone would forget too soon, and time alone would forget a car nobody has looked at. A thing never
/// announced is dropped as soon as its last three looks are all misses, or it has not been seen for `within`.
public struct ThingsSeen {
    public struct Rules: Equatable {
        public var floor = 0.35                 // the least score that counts in one look
        public var bar = 0.6                    // what the middle of the last three scores must reach
        public var sameVehicle = 0.6            // how much two boxes must share to be one vehicle standing still
        public var sameOther = 0.5              // the same for people and animals, whose outline changes as they stand
        public var within = 10.0                // seconds: looks further apart than this are not counted together
        public var reach = 4.0                  // how far a thing may go in a second and be followed, in its own lengths
        public var misses = 10                  // looks in a row that must miss an announced thing before it is forgotten
        public var gone = 120.0                 // and the least seconds since it was last seen
        public var room = 32                    // how many things are remembered for one camera
        public init() {}
    }

    struct Entry {
        var label: String
        var box: [Double]                       // where it was last seen, as shares of the picture
        var view: [Double]                      // the part of the picture that look was of
        var scores: [Double]                    // of the last three looks at its place, oldest first
        var at: Double                          // when it was last seen
        var looked: Double                      // when its place was last looked at
        var told = false                        // it has been announced
        var stills = 0                          // looks since it last moved that found it where it was
        var misses = 0                          // looks in a row that covered its place and did not find it
    }

    public struct Outcome: Equatable {
        /// What is to be announced: new things, and things said before that are on the move.
        public var new: [Recognition.Seen]
        /// How many things were found and held back because they are the same things, still there.
        public var still: Int
    }

    public var rules: Rules
    var entries = [Entry]()
    private var last = -Double.infinity

    public init(rules: Rules = Rules()) { self.rules = rules }

    public var count: Int { entries.count }
    public mutating func reset() { entries = []; last = -.infinity }

    static func area(_ b: [Double]) -> Double { b[2] * b[3] }

    /// The middle one of the last three scores, a look not yet had counting as 0.
    static func middle(_ scores: [Double]) -> Double {
        let s = (scores.suffix(3) + [0, 0, 0]).prefix(3).sorted()
        return s[1]
    }

    /// How much a found box and a remembered one share, by the parts of each that both looks could see. 0 when
    /// either look saw too little of the other's box to say.
    static func same(_ box: [Double], view: [Double], _ e: Entry) -> Double {
        let a = Recognition.part(of: box, in: e.view), b = Recognition.part(of: e.box, in: view)
        guard area(a) >= 0.3 * area(box), area(b) >= 0.3 * area(e.box) else { return 0 }
        return Recognition.overlap(a, b)
    }

    /// Takes what one look found (`found`, from `Recognition.found`) in `view` (the part of the picture looked at,
    /// as shares of it) at `now`. `aspect` is the picture's width over its height.
    public mutating func look(_ found: [Recognition.Seen], view: [Double] = [0, 0, 1, 1], at now: Double, aspect: Double = 16.0 / 9) -> Outcome {
        if now < last { entries = [] }          // the clock was put back: nothing remembered can be trusted
        last = now
        let view = view.count == 4 ? view : [0, 0, 1, 1], aspect = aspect > 0 && aspect.isFinite ? aspect : 1
        entries.removeAll { !$0.told && now - $0.at > rules.within }
        var out = Outcome(new: [], still: 0)
        var taken = Set<Int>()
        // a found thing joins a remembered one: its score is counted, and it is said if it is sure and is news
        func join(_ i: Int, _ f: Recognition.Seen, moved: Bool) {
            taken.insert(i)
            var e = entries[i]
            if now - e.looked > rules.within { e.scores = [] }
            e.scores = Array((e.scores + [f.score]).suffix(3))
            e.at = now; e.looked = now; e.misses = 0
            if moved {
                e.box = f.box; e.view = view; e.stills = 0
            } else {
                e.stills += 1
                // the newer box is the better one unless it shows less of the thing (a look that cut it off)
                if ThingsSeen.area(f.box) >= 0.9 * ThingsSeen.area(e.box) { e.box = f.box; e.view = view }
                if e.told { out.still += 1 }
            }
            if ThingsSeen.middle(e.scores) >= rules.bar, moved || !e.told {
                if !e.told { e.stills = 0 }
                e.told = true
                out.new.append(Recognition.Seen(label: f.label, score: ThingsSeen.middle(e.scores), box: f.box))
            }
            entries[i] = e
        }
        let things = found.filter { $0.score >= rules.floor && $0.box.count == 4 && $0.box[2] > 0 && $0.box[3] > 0 }.sorted { $0.score > $1.score }
        // first, the same things in the same places: each found thing takes the remembered one it shares most with.
        // A thing already announced is also known by a smaller box that lies inside its own: something standing
        // in front of it hides a part. Things that stand still are settled before anything on the move is followed,
        // so that a car driving past cannot be taken for the parked one.
        // Whole matches are made first and the smaller-box rule only after them: something passing in front of a
        // parked thing must not take the parked thing's place in the memory before the parked thing itself has.
        var loose = [Recognition.Seen]()
        for inside in [false, true] {
            let rest = inside ? loose : things
            loose = []
            for f in rest {
                let need = f.label == "vehicle" ? rules.sameVehicle : rules.sameOther
                var best: (i: Int, share: Double)?
                for (i, e) in entries.enumerated() where e.label == f.label && !taken.contains(i) {
                    var share = ThingsSeen.same(f.box, view: view, e)
                    if inside, share < need, e.told, share >= need / 2, ThingsSeen.area(Recognition.part(of: f.box, in: e.box)) >= 0.8 * ThingsSeen.area(f.box) { share = need }
                    if share >= need, share > (best?.share ?? 0) { best = (i, share) }
                }
                if let b = best { join(b.i, f, moved: false) } else { loose.append(f) }
            }
        }
        // then things on the move: the nearest of the label that is not settled, within reach for the time gone by
        for f in loose {
            let cx = f.box[0] + f.box[2] / 2, cy = (f.box[1] + f.box[3] / 2) / aspect
            // A box whose middle is hardly anywhere else (within a quarter of its width and of its height) has not moved: the detector
            // draws the same still thing a little differently from look to look. That holds for settled things
            // too, whenever they were last seen; a settled thing is never followed further than that.
            var near: (i: Int, far: Double, moved: Bool)?
            for (i, e) in entries.enumerated() where e.label == f.label && !taken.contains(i) {
                let dx = e.box[0] + e.box[2] / 2 - cx, dy = (e.box[1] + e.box[3] / 2) / aspect - cy
                let far = (dx * dx + dy * dy).squareRoot(), size = max(f.box[2], f.box[3] / aspect, e.box[2], e.box[3] / aspect)
                let shook = abs(dx) <= 0.25 * max(f.box[2], e.box[2]) && abs(dy) <= 0.25 * max(f.box[3], e.box[3]) / aspect
                if e.told && e.stills >= 2 || now - e.at > rules.within { guard shook else { continue } }
                if shook || far <= rules.reach * size * min(max(now - e.at, 1), 3), far < (near?.far ?? .infinity) { near = (i, far, !shook) }
            }
            if let n = near { join(n.i, f, moved: n.moved); continue }
            // nothing remembered: a new thing, not yet said. When there is no room the one longest unseen goes,
            // of those never announced if there is one.
            if entries.count >= max(rules.room, 1), let old = entries.indices.filter({ !taken.contains($0) }).min(by: { (entries[$0].told ? 1 : 0, entries[$0].at) < (entries[$1].told ? 1 : 0, entries[$1].at) }) {
                entries.remove(at: old)
                taken = Set(taken.map { $0 > old ? $0 - 1 : $0 })
            }
            guard entries.count < max(rules.room, 1) else { continue }
            entries.append(Entry(label: f.label, box: f.box, view: view, scores: [f.score], at: now, looked: now))
            taken.insert(entries.count - 1)
        }
        // what was not found although its place was looked at: a miss, which counts as a score of 0
        for i in entries.indices where !taken.contains(i) {
            guard ThingsSeen.area(Recognition.part(of: entries[i].box, in: view)) >= 0.8 * ThingsSeen.area(entries[i].box) else { continue }
            if now - entries[i].looked > rules.within { entries[i].scores = [] }
            entries[i].scores = Array((entries[i].scores + [0]).suffix(3))
            entries[i].looked = now; entries[i].misses += 1
        }
        entries.removeAll { $0.told ? $0.misses >= rules.misses && now - $0.at >= rules.gone : !$0.scores.contains { $0 > 0 } }
        return out
    }
}

/// Figures about the server's own detector since the server started.
public struct RecognitionFigures: Equatable {
    public var looked = 0                      // pictures the detector was run on
    public var dropped = 0                     // pictures passed over because it was busy
    public var events = [String: Int]()        // label -> events made
    public var still = 0                       // things found and held back because they were still where they were
    public var ms = 0.0                        // time spent looking, in all
    public init() {}
    public var average: Double { looked > 0 ? ms / Double(looked) : 0 }
}

/// SHA-256 of a file's bytes, as small letters and digits: how a fetched file is known to be the one that was meant.
public func sha256Hex(of data: Data) -> String { hex(sha256([UInt8](data))) }
