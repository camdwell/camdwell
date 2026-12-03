import Foundation

/// Works out when each live frame should be shown, so a stream whose frames arrive in clumps still plays evenly.
///
/// Over a slow or busy link a camera's frames do not arrive as steadily as they were made: a large frame (a full
/// picture, or a moment with a lot of movement) takes a while to cross, and the frames behind it then land together.
/// Shown as they arrive, that is a freeze followed by a rush. The pacer instead holds every frame back by a short,
/// self-adjusting wait and spaces them by the camera's own clock.
///
/// Not thread-safe: use from one queue.
public struct Pacer {
    /// The shortest and longest wait, in seconds.
    public static let floor = 0.08, ceiling = 1.0
    /// How long a wait that was once needed is kept after it was last needed, in seconds. A link that slowed once
    /// tends to slow again; giving the wait back after a quiet spell only shows the next dip.
    public static let hold = 300.0

    /// The wait in force now.
    public private(set) var wait = Pacer.floor
    private var ts0: UInt32 = 0
    private var host0 = 0.0
    private var started = false
    private var lastDue = 0.0
    /// The quickest arrival (arrival time less the camera's clock) in each of the last few seconds.
    private var mins = [(second: Double, offset: Double)]()
    /// When the wait was last close to being too short.
    private var needed = 0.0

    public init() {}

    /// Forget the stream so far (a new connection, or after footage was shown in between).
    public mutating func reset() { started = false; wait = Pacer.floor; lastDue = 0; mins = [] }

    /// When to show the frame that has just arrived.
    /// - Parameters:
    ///   - ts: the camera's clock reading for the frame, in 1/90000 s, wrapping.
    ///   - now: the moment it arrived, in seconds on any steady clock.
    /// - Returns: the moment to show it, on the same clock; never before `now`, never before an earlier frame.
    public mutating func due(ts: UInt32, now: Double) -> Double {
        if !started { started = true; ts0 = ts; host0 = now; lastDue = 0; needed = now; mins = [] }
        var rel = Double(Int32(bitPattern: ts &- ts0)) / 90000
        if now - (host0 + rel) < -2 || now - (host0 + rel) > Pacer.ceiling + 0.5 {
            // the camera's clock jumped, or the stream stalled for longer than is worth smoothing: start again from here
            ts0 = ts; host0 = now; rel = 0; mins = []; wait = max(Pacer.floor, min(wait, 0.3))
        }
        // The quickest path of the last few seconds, not of all time. A camera's clock rarely keeps the same time as
        // this machine's (one that makes 24 frames a second and stamps them as 25 falls 40 ms further behind every
        // second), so the measure of "on time" has to follow it; otherwise the wait grows without end.
        let offset = now - rel
        let second = now.rounded(.down)
        if let last = mins.last, last.second == second { if offset < last.offset { mins[mins.count - 1].offset = offset } }
        else { mins.append((second, offset)); if mins.count > 4 { mins.removeFirst() } }
        let quickest = mins.reduce(offset) { min($0, $1.offset) }
        if quickest < host0 { host0 = quickest }                         // quicker than thought: take it at once
        else { host0 += min(quickest - host0, 0.003) }                   // slower: follow gently, too little to see
        // how far behind the quickest recent frame this one arrived
        let late = max(0, now - (host0 + rel))
        if late > wait - 0.03 { wait = min(late + 0.06, Pacer.ceiling); needed = now }   // a clump: wait longer from now on
        else if late > wait * 0.5, late > 0.03 { needed = now }                           // the wait is still earning its keep
        else if now - needed > Pacer.hold, wait > Pacer.floor { wait = max(Pacer.floor, wait - 0.0004) }  // steady for minutes: ease back, too slowly to see
        // keep the anchor from growing stale against a clock that wraps
        if rel > 3600 { host0 += rel; ts0 = ts; mins = mins.map { ($0.second, $0.offset + rel) }; rel = 0 }
        var t = host0 + rel + wait
        if t < now { t = now }
        if t <= lastDue { t = lastDue + 0.001 }
        lastDue = t
        return t
    }
}
