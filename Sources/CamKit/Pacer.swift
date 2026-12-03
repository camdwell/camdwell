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

    /// The wait in force now.
    public private(set) var wait = Pacer.floor
    private var ts0: UInt32 = 0
    private var host0 = 0.0
    private var started = false
    private var lastDue = 0.0
    /// When the wait was last close to being too short.
    private var needed = 0.0

    public init() {}

    /// Forget the stream so far (a new connection, or after footage was shown in between).
    public mutating func reset() { started = false; wait = Pacer.floor; lastDue = 0 }

    /// When to show the frame that has just arrived.
    /// - Parameters:
    ///   - ts: the camera's clock reading for the frame, in 1/90000 s, wrapping.
    ///   - now: the moment it arrived, in seconds on any steady clock.
    /// - Returns: the moment to show it, on the same clock; never before `now`, never before an earlier frame.
    public mutating func due(ts: UInt32, now: Double) -> Double {
        if !started { started = true; ts0 = ts; host0 = now; lastDue = 0; needed = now }
        var rel = Double(Int32(bitPattern: ts &- ts0)) / 90000
        // how far behind the quickest frame so far this one arrived
        var late = now - (host0 + rel)
        if late < -2 || late > Pacer.ceiling + 0.5 {
            // the camera's clock jumped, or the stream stalled for longer than is worth smoothing: start again from here
            ts0 = ts; host0 = now; rel = 0; late = 0; wait = max(Pacer.floor, min(wait, 0.3))
        } else if late < 0 {
            // quicker than any before it: this is the new measure of the quickest path
            host0 += late; late = 0
        }
        if late > wait - 0.03 { wait = min(late + 0.06, Pacer.ceiling); needed = now }   // a clump: wait longer from now on
        else if late > wait * 0.5, late > 0.03 { needed = now }                                   // the wait is still earning its keep
        else if now - needed > 20, wait > Pacer.floor { wait = max(Pacer.floor, wait - 0.0004) }  // steady for a while: ease back, too slowly to see
        // keep the anchor from growing stale against a clock that wraps
        if rel > 3600 { host0 += rel; ts0 = ts; rel = 0 }
        var t = host0 + rel + wait
        if t < now { t = now }
        if t <= lastDue { t = lastDue + 0.001 }
        lastDue = t
        return t
    }
}
