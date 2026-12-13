import Foundation

/// Where a camera's floating window is (picture in picture: the small window that stays over other apps), and what
/// follows from that for the stream behind it. Plain values only, so the rules can be tested anywhere.
public struct FloatState: Equatable {
    public enum Phase: Equatable { case off, starting, on, stopping }
    public private(set) var phase = Phase.off
    /// Held still with the floating window's own pause button.
    public private(set) var paused = false

    public init() {}

    // What the system says as the window comes and goes.
    public mutating func willStart() { phase = .starting }
    public mutating func didStart() { phase = .on }
    /// It could not start: nothing floats.
    public mutating func failed() { phase = .off; paused = false }
    public mutating func willStop() { if phase != .off { phase = .stopping } }
    /// The window is gone. Returns true when it was paused: back in the app the picture should be running again.
    @discardableResult public mutating func didStop() -> Bool {
        let was = paused
        phase = .off; paused = false
        return was
    }

    /// The window's play and pause button. Returns false when that is how it stood already (nothing to do).
    @discardableResult public mutating func setPlaying(_ on: Bool) -> Bool {
        guard paused == on else { return false }
        paused = !on
        return true
    }

    /// Whether a camera shown large floats by itself as the app is left. `setting`: the person switched that on.
    /// `locks`: the app locks when it is left; then nothing floats by itself, or the lock would leave a camera in view.
    public static func byItself(setting: Bool, locks: Bool) -> Bool { setting && !locks }

    /// The window is up, or coming up.
    public var floating: Bool { phase == .starting || phase == .on }

    /// What to do with a stream as the app leaves the front.
    public enum Leaving: Equatable {
        /// It is being watched in the floating window: it stays connected.
        case keep
        /// The system may be about to float it by itself: look again in a moment (see `settled`).
        case wait
        /// Nobody can see it: it lets go of its camera, as it always has when the app is not in front.
        case sleep
    }

    /// For the large view's stream. `auto`: the window is set to start by itself as the app is left. `live`: there is a
    /// picture to float.
    public func leaving(auto: Bool, live: Bool) -> Leaving {
        if floating { return .keep }
        return auto && live && phase == .off ? .wait : .sleep
    }

    /// After that moment: the stream stays only if the window did come up.
    public var settled: Leaving { floating ? .keep : .sleep }
}
