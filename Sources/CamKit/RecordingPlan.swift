import Foundation

public struct RecordingPlan: Codable, Equatable {
    public var week = String(repeating: "c", count: 336)
    public var before = 5, after = 20
    public var zones: [[[Double]]] = []
    public init() {}

    public var valid: Bool {
        guard week.utf8.count == 336, week.allSatisfy({ "ce-".contains($0) }),
              (0...15).contains(before), (1...120).contains(after), zones.count <= 8 else { return false }
        for polygon in zones {
            guard (3...20).contains(polygon.count),
                  polygon.allSatisfy({ $0.count == 2 && $0.allSatisfy { (0...1).contains($0) } }) else { return false }
            var area = 0.0, previous = polygon.last!
            for p in polygon {
                area += previous[0]*p[1] - p[0]*previous[1]
                previous = p
            }
            if abs(area) < 0.00001 { return false }
        }
        return true
    }

    public func mode(_ time: Double, calendar: Calendar = Calendar.current) -> Character {
        let d = calendar.dateComponents([.weekday,.hour,.minute], from: Date(timeIntervalSince1970: time))
        let slot = ((d.weekday! + 5) % 7) * 48 + d.hour! * 2 + d.minute! / 30
        return week.dropFirst(slot).first ?? "-"
    }

    public func mask(width: Int, height: Int) -> [Bool]? {
        guard !zones.isEmpty, valid else { return nil }
        return (0..<(width*height)).map { i in
            let x = (Double(i % width)+0.5)/Double(width), y = (Double(i / width)+0.5)/Double(height)
            return zones.contains { polygon in
                var inside = false, a = polygon.last!
                for b in polygon {
                    if (a[1] > y) != (b[1] > y), x < (b[0]-a[0])*(y-a[1])/(b[1]-a[1])+a[0] { inside.toggle() }
                    a = b
                }
                return inside
            }
        }
    }
}

/// One signal shared by both qualities. Each stream owns its own serial gate.
public final class RecordingSignals {
    private let lock = NSLock()
    private var plans: [String:RecordingPlan]
    private var triggers = [String:Double]()
    public init(_ plans: [String:RecordingPlan] = [:]) { self.plans = plans }
    public func set(_ id: String, _ plan: RecordingPlan) {
        lock.lock(); defer { lock.unlock() }
        plans[id] = plan
        // an event under way carries on when the plan changes, unless events no longer count at this time
        if let t = triggers[id], plan.mode(t) != "e" { triggers[id] = nil }
    }
    public func trigger(_ id: String, _ time: Double) {
        lock.lock(); defer { lock.unlock() }
        if plans[id]?.mode(time) == "e" { triggers[id] = time }
    }
    fileprivate func read(_ id: String) -> (RecordingPlan?, Double?) {
        lock.lock(); defer { lock.unlock() }
        return (plans[id], triggers[id])
    }
}

public final class RecordingGate {
    private struct Frame {
        let time: Double, bytes: Int, key: Bool, write: (Double) -> Void
        var settings = false               // not a picture: the camera's settings changed here
    }
    private let id: String, signals: RecordingSignals, limit: Int
    private var pending = [Frame](), size = 0
    private var plan: RecordingPlan?, minute = -1, mode: Character = "c"
    private var over: Double?                       // when the event being recorded was first found to be over
    private static let longestTail = 120.0          // how long to wait then for the camera's next complete picture
    private static let mostHeld = 8192
    public private(set) var writing = false
    public var status: String { writing ? "Recording" : mode == "-" ? "Scheduled off" : mode == "e" ? "Waiting for event" : "Waiting for keyframe" }

    public init(_ id: String, _ signals: RecordingSignals, limit: Int = 32_000_000) {
        self.id = id; self.signals = signals; self.limit = limit
    }
    public func reset(_ finish: () -> Void) {
        if writing { finish() }
        let gone = pending
        writing = false; pending.removeAll(); size = 0
        settle(gone[...])
    }
    /// The camera's video settings changed. `apply` tells the recorder, in its turn among the pictures: those still
    /// held back were sent with the settings before it. Only a change of the picture's size or kind (`ends`) ends the
    /// recording in hand. Some cameras alter their settings every few seconds, in poor light above all, and each
    /// alteration would otherwise start a new file and throw away what is held back for an event.
    public func settings(ends: Bool, finish: () -> Void, apply: @escaping () -> Void) {
        if ends { reset(finish) }
        guard let last = pending.last else { apply(); return }
        pending.append(Frame(time: last.time, bytes: 0, key: false, write: { _ in apply() }, settings: true))
    }
    /// Pictures were lost on the way here. `apply` tells the recorder, in its turn among the pictures held back: what
    /// follows a loss cannot be shown until the next complete picture, also when it is recorded only later.
    public func loss(_ apply: @escaping () -> Void) {
        guard let last = pending.last else { apply(); return }
        pending.append(Frame(time: last.time, bytes: 0, key: false, write: { _ in apply() }))
    }
    /// Pictures held back are let go: the last change of settings among them still counts for those that follow.
    private func settle(_ gone: ArraySlice<Frame>) {
        if let f = gone.last(where: { $0.settings }) { f.write(f.time) }
    }
    /// Hands the recorder everything held back, oldest first; what follows goes straight to it.
    private func release() {
        writing = !pending.isEmpty
        let held = pending
        pending.removeAll(); size = 0
        for f in held { f.write(f.time) }
    }
    /// Lets go of the first `n` things held back.
    private func drop(_ n: Int) {
        let gone = pending.prefix(n)
        for f in gone { size -= f.bytes }
        pending.removeFirst(n)
        settle(gone)
    }
    /// Called on the camera's own queue, for every picture and every packet of sound.
    ///
    /// What is held back always begins with a complete picture, because nothing can be shown from any other. Some
    /// cameras send one only every minute, so what is kept may reach further back than the plan asks, never less far.
    /// For the same reason a recording runs on to the camera's next complete picture after its event is over: a second
    /// event in between is then recorded whole.
    public func push(key: Bool, bytes: Int, at now: Double = Date().timeIntervalSince1970,
                     finish: () -> Void, write: @escaping (Double) -> Void) {
        let (next, event) = signals.read(id)
        let tick = Int(now / 60)
        if next != plan || tick != minute {
            let m = next?.mode(now) ?? "c"
            if m == "-" && mode != "-" { reset(finish) }
            if m == "c" && mode == "e" && !writing { release() }
            minute = tick; plan = next; mode = m
        }
        if mode == "-" { return }
        if mode == "e", let plan {
            // a signal is stamped on another queue, and may be a moment ahead of this picture
            let active = event.map { now > $0 - 5 && now < $0 + Double(plan.after) } ?? false
            if active || !writing { over = nil }
            else {
                let since = over ?? now
                over = since
                if key || now < since || now - since > RecordingGate.longestTail { reset(finish); over = nil }
            }
            if !writing {
                let cutoff = (active ? min(event!, now) : now) - Double(plan.before)
                if let n = pending.lastIndex(where: { $0.key && $0.time <= cutoff }), n > 0 { drop(n) }
                if active { release() }
                else {
                    guard key || !pending.isEmpty else { return }
                    // too much to hold: the oldest complete stretch goes first
                    while size + bytes > limit || pending.count >= RecordingGate.mostHeld,
                          let n = pending.dropFirst().firstIndex(where: { $0.key }) { drop(n) }
                    if size + bytes > limit || pending.count >= RecordingGate.mostHeld {
                        // One stretch alone is more than can be held. It is recorded, so that an event in it is not lost.
                        if key { drop(pending.count) } else { release() }
                    }
                    if !writing {
                        if bytes <= limit { pending.append(Frame(time: now, bytes: bytes, key: key, write: write)); size += bytes }
                        return
                    }
                }
            }
        }
        if key { writing = true }
        if writing { write(now) }
    }
}
