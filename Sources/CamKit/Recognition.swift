import Foundation

/// Telling what is in a picture (a person, a vehicle, a cat, a dog) with the server's own detector: everything that
/// is plain arithmetic and deciding, on plain values, so that each piece can be tested by itself. The detector is
/// YOLOX-Tiny (Apache-2.0), run by the server through ONNX Runtime; neither is part of CamKit.
///
/// The steps follow YOLOX's own ONNX example (demo/ONNXRuntime/onnx_inference.py): the picture is made to fit a
/// square of 416, top left, on grey; the colours go in as blue, green, red, 0...255, unchanged; the answer is a row
/// of numbers for each cell of three grids, which `decode` turns into boxes.
public enum Recognition {
    /// The side of the square the detector looks at.
    public static let side = 416

    /// How a picture is fitted into the square: scaled by `scale` to `width` x `height`, placed top left.
    public struct Fit: Equatable {
        public let scale: Double
        public let width: Int
        public let height: Int
    }

    public static func fit(width: Int, height: Int, side: Int = side) -> Fit {
        guard width > 0, height > 0, side > 0 else { return Fit(scale: 1, width: 0, height: 0) }
        let r = min(Double(side) / Double(height), Double(side) / Double(width))
        return Fit(scale: r, width: Int(Double(width) * r), height: Int(Double(height) * r))
    }

    /// The detector's input from a picture stored as red, green, blue bytes: `3 * side * side` numbers, all the blue
    /// first, then the green, then the red, each row by row. What the picture does not cover is grey (114).
    public static func input(rgb: UnsafeRawBufferPointer, width: Int, height: Int, side: Int = side) -> [Float] {
        let plane = side * side
        var out = [Float](repeating: 114, count: 3 * plane)
        let f = fit(width: width, height: height, side: side)
        guard f.width > 0, f.height > 0, rgb.count >= width * height * 3 else { return out }
        let sx = Double(width) / Double(f.width), sy = Double(height) / Double(f.height)
        // where each column falls in the picture, worked out once: the two columns it lies between and how far along
        var x0 = [Int](repeating: 0, count: f.width), x1 = x0, wx = [Float](repeating: 0, count: f.width)
        for x in 0..<f.width {
            let p = min(max((Double(x) + 0.5) * sx - 0.5, 0), Double(width - 1))
            x0[x] = Int(p); x1[x] = min(Int(p) + 1, width - 1); wx[x] = Float(p - Double(Int(p)))
        }
        out.withUnsafeMutableBufferPointer { o in
            for y in 0..<f.height {
                let p = min(max((Double(y) + 0.5) * sy - 0.5, 0), Double(height - 1))
                let r0 = Int(p) * width * 3, r1 = min(Int(p) + 1, height - 1) * width * 3, wy = Float(p - Double(Int(p)))
                let row = y * side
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
    public static func rows(side: Int = side) -> Int { [8, 16, 32].reduce(0) { $0 + (side / $1) * (side / $1) } }

    /// Turns the detector's raw answer into boxes. Each row is: centre x and y within its cell, width and height as
    /// logarithms (all four in cells of 8, 16 or 32 pixels), how sure it is that anything is there, then how sure of
    /// each kind. A box's score is the one times the other. Only the kinds with a label are looked at.
    public static func decode(_ out: [Float], fit f: Fit, minScore: Double, side: Int = side, kinds: Int = 80) -> [Thing] {
        let width = 5 + kinds
        guard f.width > 0, f.height > 0, kinds > 0, out.count >= rows(side: side) * width else { return [] }
        let wanted = (0..<kinds).filter { label($0) != nil }
        var found = [Thing]()
        var row = 0
        for stride in [8, 16, 32] {
            let n = side / stride
            for gy in 0..<n {
                for gx in 0..<n {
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

    /// Whether a box reaches into the part of the picture that moved (`moved` is x, y, width, height as shares of
    /// the picture), give or take `slack` of the picture on every side: the movement detector works in coarse cells.
    public static func touches(_ t: Thing, moved m: [Double], slack: Double = 0.05) -> Bool {
        guard m.count == 4 else { return true }
        return t.x <= m[0] + m[2] + slack && t.x + t.w >= m[0] - slack && t.y <= m[1] + m[3] + slack && t.y + t.h >= m[1] - slack
    }

    /// What counts: sure enough, tall enough (as a share of the picture's height: a person far down the road is a
    /// few dots, and a few dots are often wrong), of a kind with a label, and, when `moved` says where the picture
    /// changed, reaching into that part. The last is what keeps a thing that never moves (a hose reel taken for a
    /// person, a parked car) from being announced each time something else passes. The surest of each label,
    /// surest first.
    public static func seen(_ things: [Thing], minScore: Double = 0.5, minHeight: Double = 0.05, moved: [Double]? = nil) -> [Seen] {
        var best = [String: Seen]()
        for t in things where t.score >= minScore && t.h >= minHeight && (moved == nil || touches(t, moved: moved!)) {
            guard let l = label(t.kind), t.score > (best[l]?.score ?? 0) else { continue }
            best[l] = Seen(label: l, score: t.score, box: [t.x, t.y, t.w, t.h])
        }
        return best.values.sorted { $0.score != $1.score ? $0.score > $1.score : $0.label < $1.label }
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

/// One picture alone is too often wrong (a shadow taken for a person). A label counts once it has been seen in
/// `need` of the last `of` pictures of one camera that were looked at, and those not long apart.
public struct Confirmer {
    public var need: Int
    public var of: Int
    /// Pictures older than this many seconds no longer count.
    public var within: Double
    private var last = [(at: Double, labels: Set<String>)]()

    public init(need: Int = 2, of: Int = 3, within: Double = 10) { self.need = need; self.of = of; self.within = within }

    /// Takes what one picture showed. Returns the labels in this picture that are now confirmed.
    public mutating func feed(_ labels: Set<String>, at now: Double) -> Set<String> {
        last.append((now, labels))
        if last.count > max(of, 1) { last.removeFirst(last.count - max(of, 1)) }
        last.removeAll { now - $0.at > within || $0.at > now }
        return labels.filter { l in last.filter { $0.labels.contains(l) }.count >= need }
    }

    public mutating func reset() { last = [] }
}

/// The same thing seen again a moment later is the same event, not a new one. This remembers, for each camera and
/// label, the event last made and when, the way a rule for detections from outside does (and with the same eight
/// seconds unless told otherwise), so that the two can be compared like for like.
public struct LabelCoolDown {
    public static let usual = 8.0
    public var seconds: Double
    private var last = [String: (at: Double, event: String)]()

    public init(seconds: Double = LabelCoolDown.usual) { self.seconds = seconds }

    /// The event this camera and label made a moment ago, if it is still within the cool-down.
    public func recent(camera: String, label: String, at now: Double) -> String? {
        guard let l = last[camera + "\n" + label], now - l.at < seconds, now >= l.at else { return nil }
        return l.event
    }

    public mutating func made(camera: String, label: String, event: String, at now: Double) { last[camera + "\n" + label] = (now, event) }

    public mutating func forget(camera: String) { last = last.filter { !$0.key.hasPrefix(camera + "\n") } }
}

/// Figures about the server's own detector since the server started.
public struct RecognitionFigures: Equatable {
    public var looked = 0                      // pictures the detector was run on
    public var dropped = 0                     // pictures passed over because it was busy
    public var events = [String: Int]()        // label -> events made
    public var ms = 0.0                        // time spent looking, in all
    public init() {}
    public var average: Double { looked > 0 ? ms / Double(looked) : 0 }
}

/// SHA-256 of a file's bytes, as small letters and digits: how a fetched file is known to be the one that was meant.
public func sha256Hex(of data: Data) -> String { hex(sha256([UInt8](data))) }
