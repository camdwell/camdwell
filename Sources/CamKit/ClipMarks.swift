import Foundation

/// The two marks put on a look-back timeline to save the stretch between them: a start and an end, as moments
/// (seconds since 1970). Plain numbers and words only, so the rules can be tested anywhere.
public struct ClipMarks: Equatable {
    public private(set) var from: Double?
    public private(set) var to: Double?

    /// How a stretch reaches the device. Fetched: a Camdwell server hands its full-quality recording over as a file,
    /// which takes moments. Played: the stretch is played and kept as it arrives, which takes as long as it is.
    public enum Way: Equatable { case fetched, played }

    /// Less than this is not worth a file.
    public static let shortest = 2.0
    /// The most a server hands over in one file.
    public static let longestFetched = 3600.0
    /// The most that is kept as it plays.
    public static let longestPlayed = 600.0

    public init() {}

    /// Marks where the stretch starts. A start put after the end makes the old end the start and this the end, so
    /// the two marks are always in order whichever was put down first.
    public mutating func markStart(_ t: Double) {
        if let e = to, t > e { from = e; to = t } else { from = t }
    }

    /// Marks where the stretch ends. An end put before the start makes this the start and the old start the end.
    public mutating func markEnd(_ t: Double) {
        if let s = from, t < s { to = s; from = t } else { to = t }
    }

    public mutating func clear() { from = nil; to = nil }

    /// Moves the start mark by hand. It stops just short of the end mark and never passes it, so the mark being
    /// moved stays the one that was taken hold of.
    public mutating func moveStart(_ t: Double) { from = min(t, to.map { $0 - Self.shortest } ?? t) }

    /// Moves the end mark by hand: never before the start mark, nor past `latest` (the present).
    public mutating func moveEnd(_ t: Double, latest: Double) {
        let t = min(t, latest)
        to = max(t, from.map { $0 + Self.shortest } ?? t)
    }

    /// Makes the stretch `n` seconds long. The start mark stays where it is; with only an end mark the stretch runs
    /// up to that; with neither it starts at `playing`. It is cut short at `latest` (the present).
    public mutating func setLength(_ n: Double, playing: Double, latest: Double) {
        if from == nil, let t = to { from = t - n; return }
        let f = from ?? playing
        from = f; to = max(min(f + n, latest), f)
    }

    /// The stretch of time an enlarged strip of `span` seconds should show while a clip is being marked: the whole
    /// clip with room on both sides when it fits, or a lone mark with the room on the side the other mark will go.
    /// The moment `playing` is always on the strip, and the strip never runs past `now`.
    public func window(span: Double, playing: Double, now: Double) -> (begin: Double, end: Double) {
        var begin = playing - span / 2
        if let f = from, let t = to { if t - f <= span + 0.5 { begin = (f + t) / 2 - span / 2 } }
        else if let f = from { begin = f - span * 0.1 }
        else if let t = to { begin = t + span * 0.1 - span }
        if playing < begin - 0.5 || playing > begin + span + 0.5 { begin = playing - span / 2 }
        let end = min(begin + span, now)
        return (end - span, end)
    }

    /// Nothing is marked.
    public var isEmpty: Bool { from == nil && to == nil }

    /// How long the stretch is, once both marks are there.
    public var length: Double? {
        guard let from, let to else { return nil }
        return to - from
    }

    /// Why the stretch cannot be saved that way, in words for the person; nil when it can.
    public func problem(_ way: Way) -> String? {
        guard let n = length else { return from == nil ? "Mark where the clip starts." : "Mark where the clip ends." }
        // (a hair's breadth is let through: two moments that far from 1970 cannot be told apart more finely)
        if n < Self.shortest - 0.01 { return "The two marks are too close together. Move one of them." }
        switch way {
        case .fetched:
            return n > Self.longestFetched + 0.01 ? "A clip can be an hour long at most. Move a mark closer to the other." : nil
        case .played:
            return n > Self.longestPlayed + 0.01
                ? "This recording is saved as it plays, so a clip can be ten minutes long at most. Move a mark closer to the other." : nil
        }
    }

    /// The marks as a part of a timeline that runs from `begin` to `end`: where the stretch starts and how long it
    /// is, both as a share of the whole (0 to 1), cut off at the timeline's ends. nil when none of it is on the
    /// timeline or a mark is missing.
    public func band(from begin: Double, to end: Double) -> (start: Double, length: Double)? {
        let whole = end - begin
        guard let from, let to, whole > 0, whole.isFinite, to > begin, from < end else { return nil }
        let a = max(from, begin), b = min(to, end)
        return ((a - begin) / whole, (b - a) / whole)
    }

    /// Where a lone mark sits on that timeline, as a share of the whole; nil when both marks are there, none is, or
    /// it lies outside the timeline.
    public func lone(from begin: Double, to end: Double) -> Double? {
        let whole = end - begin
        guard (from == nil) != (to == nil), let t = from ?? to, whole > 0, whole.isFinite, t >= begin, t <= end else { return nil }
        return (t - begin) / whole
    }

    /// Whether one of `spans` (where a recording exists) holds the whole stretch from `from` to `to`, give or take
    /// `slack` seconds at each end.
    public static func covered(_ spans: [ClosedRange<Double>], from: Double, to: Double, slack: Double = 2) -> Bool {
        spans.contains { $0.lowerBound <= from + slack && $0.upperBound >= to - slack }
    }

    /// A length of time in words: "45 seconds", "2 minutes 10 seconds", "1 hour 5 minutes".
    public static func words(_ seconds: Double) -> String {
        let s = max(Int(seconds.rounded()), 0)
        func some(_ n: Int, _ one: String) -> String { n == 1 ? "1 \(one)" : "\(n) \(one)s" }
        if s < 60 { return some(s, "second") }
        if s >= 3600 { return s % 3600 / 60 == 0 ? some(s / 3600, "hour") : some(s / 3600, "hour") + " " + some(s % 3600 / 60, "minute") }
        return s % 60 == 0 ? some(s / 60, "minute") : some(s / 60, "minute") + " " + some(s % 60, "second")
    }
}
