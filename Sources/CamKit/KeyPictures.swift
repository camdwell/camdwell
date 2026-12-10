import Foundation

/// Keeps count of a stream's complete pictures: how far apart they are, how long this connection had to wait for its
/// first one, and when a recorder should be asked to send one straight away.
///
/// A recorder that saves space (Hikvision "H.265+") sends a complete picture only every twelve seconds or so. Whoever
/// opens such a stream first is sent one at once, but a second viewer of the same stream joins in the middle and has
/// nothing to show until the next one; so does a viewer whose picture broke.
public struct KeyWatch {
    /// Seconds between the last two complete pictures. 0 until there have been two.
    public private(set) var gap = 0.0
    /// How long this connection's first complete picture took to come after its first picture of any kind.
    public private(set) var waited = 0.0
    private var firstAt: Double?, lastKeyAt: Double?, waitSince: Double?, askedAt = 0.0, asks = 0

    public init() {}

    /// A new connection: nothing is known of it yet.
    public mutating func reset() { self = KeyWatch() }

    /// How long a stream may wait for a complete picture before its recorder is asked for one. Ordinary streams
    /// send one every second or two, and are not asked.
    public static let patience = 1.0
    /// An ask that brought nothing is repeated after this long, and only so many times for one wait.
    public static let askAgain = 4.0, mostAsks = 3
    /// A start that waited this long for its first picture was a slow one.
    public static let slowStart = 3.0

    /// Every picture as it arrives. `waiting`: nothing can be shown until a complete picture comes.
    /// True = ask the recorder for a complete picture now.
    public mutating func arrived(key: Bool, waiting: Bool, now: Double) -> Bool {
        let began = firstAt ?? now
        firstAt = began
        if key {
            if let last = lastKeyAt { gap = now - last } else { waited = now - began }
            lastKeyAt = now; waitSince = nil; asks = 0
            return false
        }
        guard waiting else { waitSince = nil; asks = 0; return false }
        let since = waitSince ?? now
        waitSince = since
        guard now - since >= KeyWatch.patience, asks < KeyWatch.mostAsks, asks == 0 || now - askedAt >= KeyWatch.askAgain else { return false }
        asks += 1; askedAt = now
        return true
    }

    /// What is said of a stream whose complete pictures are far apart; "" for one that needs no remark. Only a
    /// start that really did wait is called slow. `sentence`: a whole sentence (the phone) or a short label.
    public var note: String { KeyWatch.note(gap: gap, waited: waited) }
    public static func note(gap: Double, waited: Double, sentence: Bool = false) -> String {
        guard gap > 8 else { return "" }
        let n = String(format: "%.0f", gap)
        let slow = waited >= slowStart
        if sentence { return (slow ? "Slow to start: this" : "This") + " camera sends a full picture only every \(n) s." }
        return (slow ? "slow to start: " : "") + "full pictures \(n) s apart"
    }
}

/// Asks a Hikvision recorder to send a complete picture on one of its streams now, instead of at its next turn.
/// Everyone watching that stream gets it, so a viewer who joined in the middle has a picture at once.
public final class RecorderKey {
    private let recorder: RecorderPTZ
    let track: Int

    /// `track`: the stream as the recorder numbers it, e.g. 1101 = camera 11's full-quality stream, 1102 its lighter.
    public init?(host: String, track: String, _ creds: Credentials) {
        guard let n = Int(track), n >= 101, let r = RecorderPTZ(host: host, channel: n / 100, creds) else { return nil }
        recorder = r; self.track = n
    }

    static func path(_ track: Int) -> String { "/ISAPI/Streaming/channels/\(track)/requestKeyFrame" }

    /// Sends the request. True = the recorder took it. The recorder's status is given back for the log.
    @discardableResult public func ask() -> Bool { status() == 200 }
    public func status() -> Int { recorder.call("PUT", RecorderKey.path(track), timeout: 3).status }
}
