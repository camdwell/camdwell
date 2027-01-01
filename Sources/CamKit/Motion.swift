import Foundation

/// Notices movement by comparing each small grey picture of a camera's view with a slowly updated memory of how
/// the scene normally looks. It is fed about one picture a second (each complete picture the camera sends), which
/// is enough to catch a person or a car and costs almost nothing.
///
/// What it deliberately ignores: the whole picture changing at once (a light switched on, the camera changing
/// between day and night, a pan or zoom), and specks too small to be anything.
public final class MotionDetector {
    public enum Sensitivity: String, CaseIterable { case low, medium, high }

    /// What one picture showed.
    public struct Reading {
        /// Share of the picture that changed, 0...1.
        public var changed: Double
        /// True when enough of the picture changed, in one place, to call it movement.
        public var moving: Bool
        /// Where the change was, as fractions of the picture (x, y, width, height); nil when nothing moved.
        public var box: (Double, Double, Double, Double)?
    }

    public var sensitivity: Sensitivity
    public let width: Int
    public let height: Int
    private var background = [Float]()
    private var seen = 0
    private var settle = 0
    /// How often each cell has been changing lately, 0...1. A cell that changes most of the time is a clock printed
    /// on the picture, water, a flag, a busy tree: it is left out, so it neither sets off events nor hides real ones.
    private var busy = [Float]()
    /// How much each pixel usually differs from the remembered scene: high where leaves, water or glare never settle.
    private var restless = [Float]()

    public init(width: Int, height: Int, sensitivity: Sensitivity = .medium) {
        self.width = width; self.height = height; self.sensitivity = sensitivity
    }

    /// Starts afresh, for when the camera has been moved or reconnected.
    public func reset() { background = []; busy = []; restless = []; seen = 0; settle = 0 }

    /// `grey` holds `width * height` brightness values, row by row.
    public func feed(_ grey: UnsafeBufferPointer<UInt8>, mask: [Bool]? = nil) -> Reading {
        let n = width * height
        guard grey.count >= n, n > 0 else { return Reading(changed: 0, moving: false, box: nil) }
        if background.count != n {
            background = (0..<n).map { Float(grey[$0]) }
            restless = [Float](repeating: 0, count: n)
            seen = 1
            return Reading(changed: 0, moving: false, box: nil)
        }
        seen += 1
        // how different a pixel must be, and how much of the picture must differ, before it counts
        let (threshold, minShare): (Float, Double) = {
            switch sensitivity {
            case .low: return (38, 0.012)
            case .medium: return (28, 0.005)
            case .high: return (20, 0.002)
            }
        }()
        // cells of 8 x 8 pixels: a cell counts when a good part of it changed, which drops single-pixel noise
        let cell = 8
        let cw = (width + cell - 1) / cell, ch = (height + cell - 1) / cell
        var cells = [UInt16](repeating: 0, count: cw * ch)
        var changed = 0
        for y in 0..<height {
            let row = y * width, cy = (y / cell) * cw
            for x in 0..<width {
                let i = row + x
                let diff = abs(Float(grey[i]) - background[i])
                // A pixel that is never still (leaves in the wind, water, glare) must change by more than it usually
                // does before it counts; a pixel that is normally steady counts as soon as it passes the plain threshold.
                if diff > max(threshold, min(restless[i] * 3.5 + 4, 110)) { changed += 1; if mask == nil || (mask?.count == n && mask![i]) { cells[cy + x / cell] += 1 } }
                restless[i] += (min(diff, 80) - restless[i]) * 0.04
            }
        }
        let rawShare = Double(changed) / Double(n)
        if busy.count != cw * ch { busy = [Float](repeating: 0, count: cw * ch) }
        // which cells changed, and how far across the picture they reach
        var hot = [Bool](repeating: false, count: cw * ch)
        var minX = cw, minY = ch, maxX = -1, maxY = -1, hotCount = 0
        for c in 0..<(cw * ch) where cells[c] >= UInt16(cell * cell / 4) {
            hot[c] = true; hotCount += 1
            minX = min(minX, c % cw); maxX = max(maxX, c % cw); minY = min(minY, c / cw); maxY = max(maxY, c / cw)
        }
        let reach = hotCount > 0 ? Double((maxX - minX + 1) * (maxY - minY + 1)) / Double(cw * ch) : 0
        // The whole view changing at once is the light, the lens or the camera itself moving (a camera that turns
        // changes edges everywhere), not something in the scene: learn the new look quickly and say nothing for a
        // few pictures.
        let global = rawShare > 0.30 || (reach > 0.6 && hotCount >= 8)
        if global { settle = 3 }
        let rate: Float = global || settle > 0 || seen < 4 ? 0.5 : 0.06
        for i in 0..<n { background[i] += (Float(grey[i]) - background[i]) * rate }
        if global || settle > 0 || seen < 4 {
            if settle > 0 && !global { settle -= 1 }
            return Reading(changed: rawShare, moving: false, box: nil)
        }
        // cells that change most of the time are left out
        var live = [Bool](repeating: false, count: cw * ch)
        for c in 0..<(cw * ch) {
            let wasBusy = busy[c] > 0.4
            busy[c] += ((hot[c] ? 1 : 0) - busy[c]) * 0.08
            live[c] = hot[c] && !wasBusy
        }
        // Something real is one thing in one place: the largest patch of touching cells is what is judged. Scattered
        // specks (noise, a few leaves) never add up to a patch.
        var best = [Int](), seenCell = [Bool](repeating: false, count: cw * ch)
        for start in 0..<(cw * ch) where live[start] && !seenCell[start] {
            var patch = [Int](), stack = [start]
            seenCell[start] = true
            while let c = stack.popLast() {
                patch.append(c)
                let x = c % cw, y = c / cw
                for (dx, dy) in [(-1, 0), (1, 0), (0, -1), (0, 1), (-1, -1), (1, -1), (-1, 1), (1, 1)] {
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, ny >= 0, nx < cw, ny < ch else { continue }
                    let k = ny * cw + nx
                    if live[k], !seenCell[k] { seenCell[k] = true; stack.append(k) }
                }
            }
            if patch.count > best.count { best = patch }
        }
        var counted = 0
        for c in best { counted += Int(cells[c]) }
        let share = Double(counted) / Double(n)
        // the first quarter of a minute is spent learning the scene, including which parts of it never keep still
        let moving = seen >= 15 && share >= minShare && best.count >= 2
        guard moving else { return Reading(changed: share, moving: false, box: nil) }
        var bx0 = cw, by0 = ch, bx1 = -1, by1 = -1
        for c in best { bx0 = min(bx0, c % cw); bx1 = max(bx1, c % cw); by0 = min(by0, c / cw); by1 = max(by1, c / cw) }
        let box = (Double(bx0) / Double(cw), Double(by0) / Double(ch), Double(bx1 - bx0 + 1) / Double(cw), Double(by1 - by0 + 1) / Double(ch))
        return Reading(changed: share, moving: true, box: box)
    }

    /// Brightness from a picture stored as red, green, blue bytes.
    public static func grey(rgb: UnsafeBufferPointer<UInt8>, pixels: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: pixels)
        guard rgb.count >= pixels * 3 else { return out }
        for i in 0..<pixels {
            let p = i * 3
            // split in three so that the Swift 6.3 command-line compiler can type-check it; the arithmetic is unchanged
            let r = Int(rgb[p]) * 77, g = Int(rgb[p + 1]) * 150, b = Int(rgb[p + 2]) * 29
            out[i] = UInt8((r + g + b) >> 8)
        }
        return out
    }
}

/// Something a camera saw: a stretch of movement, with what was recognised in it if a detector is set up.
public struct CamEvent: Codable, Equatable {
    public var id: String
    public var camera: String
    public var start: Double
    public var end: Double
    /// Largest share of the picture that changed, 0...1.
    public var peak: Double
    /// What was recognised and how sure the detector was (0...1), e.g. ["person": 0.83]. Empty for plain movement.
    public var labels: [String: Double]
    /// True when a still picture of the moment was kept.
    public var hasPicture: Bool
    /// Who said what was in it: `builtIn` (the server's own detector) or `outside` (another program, through a rule
    /// or a detection service). nil for plain movement, and in events stored before this was kept: see `origin`.
    public var source: String?
    /// Where the recognised thing was, as shares of the picture (x, y, width, height), when the server's own detector found it.
    public var box: [Double]?

    public static let builtIn = "built-in", outside = "outside", movement = "movement"

    public init(id: String, camera: String, start: Double, end: Double, peak: Double, labels: [String: Double] = [:], hasPicture: Bool = false,
                source: String? = nil, box: [Double]? = nil) {
        self.id = id; self.camera = camera; self.start = start; self.end = end; self.peak = peak; self.labels = labels; self.hasPicture = hasPicture
        self.source = source; self.box = box
    }

    /// Where the event came from, in one word. An event stored before the source was kept, with something
    /// recognised in it, can only have come from outside: there was no detector in the server then.
    public var origin: String { source ?? (labels.isEmpty ? CamEvent.movement : CamEvent.outside) }
}

/// Turns a stream of readings into events: movement begins an event, a quiet spell ends it.
public final class EventTracker {
    public let camera: String
    /// Seconds without movement that end an event.
    public var quiet = 8.0
    /// An event that never stops (a tree in the wind) is cut into pieces of this length.
    public var longest = 120.0
    public private(set) var current: CamEvent?
    private var lastMove = 0.0
    private var streak = 0

    public init(camera: String) { self.camera = camera }

    public enum Change { case none, began(CamEvent), grew(CamEvent), ended(CamEvent) }

    /// Two pictures in a row must show movement before an event begins: one alone is too often a flicker.
    public func feed(_ r: MotionDetector.Reading, at now: Double) -> Change {
        if r.moving { streak += 1; lastMove = now } else { streak = 0 }
        if var e = current {
            if now - e.start >= longest || now - lastMove >= quiet {
                e.end = max(lastMove, e.start + 1)
                current = nil
                return .ended(e)
            }
            if r.moving {
                e.end = now
                let grew = r.changed > e.peak
                if grew { e.peak = r.changed }
                current = e
                return grew ? .grew(e) : .none
            }
            return .none
        }
        guard r.moving, streak >= 2 else { return .none }
        let e = CamEvent(id: randomHex(8), camera: camera, start: now, end: now, peak: r.changed)
        current = e
        return .began(e)
    }

    /// Ends whatever is in progress, for when the camera goes away.
    public func finish(at now: Double) -> CamEvent? {
        guard var e = current else { return nil }
        e.end = max(lastMove, e.start + 1); current = nil; streak = 0
        return e
    }
}

/// The list of events, kept in one small file and in memory. Still pictures sit beside it, one per event.
public final class EventLog {
    private let folder: URL
    private let file: URL
    private var events = [CamEvent]()
    private let lock = NSLock()
    private var dirty = false
    private var timer: DispatchSourceTimer?

    public init(folder: URL) {
        self.folder = folder
        file = folder.appendingPathComponent("events.json")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let d = try? Data(contentsOf: file), let e = try? JSONDecoder().decode([CamEvent].self, from: d) { events = e }
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        t.schedule(deadline: .now() + 5, repeating: 5)
        t.setEventHandler { [weak self] in self?.save() }
        t.resume()
        timer = t
    }

    public func pictureURL(_ id: String) -> URL { folder.appendingPathComponent(id + ".jpg") }

    /// Adds an event, or replaces the one with the same id (events are saved when they begin and again as they grow).
    public func put(_ e: CamEvent) {
        lock.lock(); defer { lock.unlock() }
        if let i = events.lastIndex(where: { $0.id == e.id }) { events[i] = e } else { events.append(e) }
        dirty = true
    }

    /// Saves what one source knows about an event without losing what another has added meanwhile: the later end,
    /// the larger peak, every label (the surer of two), and a picture once there is one. Movement and detections from
    /// outside can both be working on the same event, each with its own copy; this is the one place they meet.
    public func merge(_ e: CamEvent) {
        lock.lock(); defer { lock.unlock() }
        guard let i = events.lastIndex(where: { $0.id == e.id }) else { events.append(e); dirty = true; return }
        var m = events[i]
        m.start = min(m.start, e.start); m.end = max(m.end, e.end); m.peak = max(m.peak, e.peak)
        for (k, v) in e.labels { m.labels[k] = max(m.labels[k] ?? 0, v) }
        m.hasPicture = m.hasPicture || e.hasPicture
        m.source = m.source ?? e.source; m.box = m.box ?? e.box          // who first said what it was stays said
        events[i] = m
        dirty = true
    }

    /// Changes one event in place, all at once. nil when there is no such event (any more).
    @discardableResult
    public func update(_ id: String, _ change: (inout CamEvent) -> Void) -> CamEvent? {
        lock.lock(); defer { lock.unlock() }
        guard let i = events.lastIndex(where: { $0.id == id }) else { return nil }
        change(&events[i])
        dirty = true
        return events[i]
    }

    public func picture(_ id: String, _ jpeg: Data) -> Bool {
        (try? jpeg.write(to: pictureURL(id), options: .atomic)) != nil
    }

    /// Events that overlap a stretch of time, oldest first; `camera` nil means every camera.
    public func list(from: Double, to: Double, camera: String? = nil, limit: Int = 500) -> [CamEvent] {
        lock.lock(); defer { lock.unlock() }
        let hits = events.filter { $0.end >= from && $0.start <= to && (camera == nil || $0.camera == camera) }
        return Array(hits.suffix(limit))
    }

    /// Forgets events older than a moment (they go when the recording they point into goes), or all of one camera's.
    public func drop(before t: Double) {
        lock.lock()
        let old = events.filter { $0.end < t }
        if !old.isEmpty { events.removeAll { $0.end < t }; dirty = true }
        lock.unlock()
        for e in old where e.hasPicture { try? FileManager.default.removeItem(at: pictureURL(e.id)) }
    }

    public func drop(camera: String) {
        lock.lock()
        let old = events.filter { $0.camera == camera }
        if !old.isEmpty { events.removeAll { $0.camera == camera }; dirty = true }
        lock.unlock()
        for e in old where e.hasPicture { try? FileManager.default.removeItem(at: pictureURL(e.id)) }
    }

    public func wipe() { drop(before: .greatestFiniteMagnitude) }

    public func save() {
        lock.lock()
        guard dirty else { lock.unlock(); return }
        let copy = events
        dirty = false
        lock.unlock()
        if let d = try? JSONEncoder().encode(copy) { try? d.write(to: file, options: .atomic) }
    }
}
