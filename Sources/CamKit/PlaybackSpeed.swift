import Foundation

/// How fast a recording kept by a Camdwell server is played, and the arithmetic that goes with it.
/// A camera's own recorder plays at its own pace: these apply only to a server's recording.
public enum PlaybackSpeed {
    /// The speeds offered, slowest first.
    public static let choices: [Double] = [0.25, 0.5, 1, 2, 4]

    /// What the server accepts (`rate=` on a `/play/` address).
    public static let range: ClosedRange<Double> = 0.25...16

    /// The speed a step asks the server to send at: a single picture is wanted, as soon as it can be had.
    public static let fastest = 16.0

    /// The nearest speed that is offered. Anything that is not a number is plain speed.
    public static func nearest(_ rate: Double) -> Double {
        guard rate.isFinite, rate > 0 else { return 1 }
        return choices.min { abs($0 - rate) < abs($1 - rate) } ?? 1
    }

    /// "¼×", "½×", "1×", "2×", "4×".
    public static func label(_ rate: Double) -> String {
        switch rate {
        case 0.25: return "¼×"
        case 0.5: return "½×"
        default: return rate == rate.rounded() ? "\(Int(rate))×" : String(format: "%.2g×", rate)
        }
    }

    /// The same, said aloud.
    public static func spoken(_ rate: Double) -> String {
        switch rate {
        case 0.25: return "quarter speed"
        case 0.5: return "half speed"
        case 1: return "normal speed"
        default: return rate == rate.rounded() ? "\(Int(rate)) times speed" : "\(rate) times speed"
        }
    }

    /// The speed an address asks for; plain speed when it asks for none or for nonsense.
    public static func rate(of url: URL) -> Double {
        guard let v = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "rate" })?.value,
              let r = Double(v), r.isFinite, r > 0 else { return 1 }
        return min(max(r, range.lowerBound), range.upperBound)
    }

    /// The address with the speed asked for. Plain speed is not written, so an address played at plain speed stays as it was.
    public static func url(_ url: URL, rate: Double) -> URL {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        var items = (c.queryItems ?? []).filter { $0.name != "rate" }
        let r = min(max(rate.isFinite && rate > 0 ? rate : 1, range.lowerBound), range.upperBound)
        if r != 1 { items.append(URLQueryItem(name: "rate", value: r == r.rounded() ? String(Int(r)) : String(r))) }
        c.queryItems = items.isEmpty ? nil : items
        return c.url ?? url
    }

    /// How long to wait before showing a picture that lies `media` seconds into the stretch, `elapsed` seconds after
    /// its first picture was shown. Never negative.
    public static func wait(media: Double, elapsed: Double, rate: Double) -> Double {
        max(0, media / max(rate, range.lowerBound) - elapsed)
    }

    /// Where in the recording the picture is, `elapsed` seconds after playing began at `start`.
    public static func position(start: Double, elapsed: Double, rate: Double) -> Double {
        start + max(0, elapsed) * rate
    }
}

/// How long one picture of a server's recording is said to last.
///
/// A recording has breaks: a camera that dropped off its network for some seconds, pictures that never arrived. The
/// server plays across a break of up to `longest` seconds and ends the stretch at a longer one. A viewer that adds up
/// the lengths of the pictures to know which moment it is showing has to be told how long each break was, or its
/// clock falls behind the picture by all but a second of every break. A web page plays the lengths just as they are
/// written, so it is told at most `brief` unless the address asks for the true length (`gaps=1` on a `/play/` address).
public enum PictureLength {
    /// The longest break a stretch of recording is played across, in seconds.
    public static let longest = 15.0
    /// The most a picture is said to last when the true length was not asked for, in seconds.
    public static let brief = 1.0
    /// The name of the part of a `/play/` address that asks for true lengths.
    public static let asking = "gaps"

    /// Whether what an address says under `asking` asks for true lengths.
    public static func wantsWhole(_ value: String?) -> Bool { value == "1" }

    /// The length the server writes (1/90000 s) for a picture that the next one follows `gap` seconds later.
    /// `whole`: the viewer asked for the true length. Never nothing, never more than a stretch plays across.
    public static func ticks(gap: Double, whole: Bool) -> UInt32 {
        guard gap.isFinite else { return 1 }
        return UInt32(max(1, (min(max(gap, 0), whole ? longest : brief) * 90_000).rounded()))
    }

    /// The seconds a viewer counts for a picture whose length the server wrote as `ticks` (1/90000 s).
    public static func seconds(ticks: Double) -> Double {
        guard ticks.isFinite else { return 0 }
        return min(max(ticks, 0), longest * 90_000) / 90_000
    }

    /// The address asking for true lengths. A server that does not know the question answers as it always did.
    public static func url(_ url: URL) -> URL {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        c.queryItems = (c.queryItems ?? []).filter { $0.name != asking } + [URLQueryItem(name: asking, value: "1")]
        return c.url ?? url
    }
}

/// One picture of a recording, with the moment it was recorded.
public struct StepPicture<Payload> {
    public let time: Double
    public let key: Bool
    public let payload: Payload
    public init(time: Double, key: Bool, payload: Payload) { self.time = time; self.key = key; self.payload = payload }
}

/// Two pictures closer together than this are the same picture. Times are rebuilt on the phone from the length of
/// each picture, counted in 1/90000 s from the nearest complete picture, so the same picture reached from two
/// different complete pictures can differ by a few thousandths of a second.
public enum StepTime { public static let slack = 0.006 }

/// The pictures around the one on screen while a recording is stepped through one picture at a time.
///
/// A picture can only be decoded after every picture since the last complete one, so the window always begins at a
/// complete picture and says which pictures to decode without showing them before the one wanted.
public struct StepWindow<Payload> {
    public typealias Picture = StepPicture<Payload>

    public enum Move: Equatable {
        /// Decode `hidden` without showing them, then show `show`. Tell the window with `shown`.
        case decode(hidden: Range<Int>, show: Int)
        /// The picture wanted lies before the window: more is needed, ending just before this moment.
        case earlier(before: Double)
        /// The picture wanted lies after the window: more is needed, from just after this moment.
        case later(after: Double)
    }

    public private(set) var pictures: [Picture]
    /// The picture on screen.
    public private(set) var index: Int
    /// The last picture the decoder was given, when the pictures before it were given too; nil when that is not known.
    public private(set) var decoded: Int?

    /// `pictures` are in order and begin with a complete picture; `index` is the one on screen. Nil when that is not so.
    public init?(pictures: [Picture], index: Int) {
        guard pictures.first?.key == true, pictures.indices.contains(index) else { return nil }
        self.pictures = pictures; self.index = index; decoded = nil
    }

    public var time: Double { pictures[index].time }
    public var first: Double { pictures[0].time }
    public var last: Double { pictures[pictures.count - 1].time }

    /// What it takes to show the picture `by` places from the one on screen (1 the next, -1 the one before).
    public func step(_ by: Int) -> Move {
        let target = index + by
        if target < 0 { return .earlier(before: first) }
        if target >= pictures.count { return .later(after: last) }
        // the very next picture after the one the decoder had last needs nothing before it
        if let d = decoded, target == d + 1 { return .decode(hidden: target..<target, show: target) }
        let from = pictures[...target].lastIndex { $0.key } ?? 0
        return .decode(hidden: from..<target, show: target)
    }

    /// The picture at `index` is on screen now, decoded after those before it.
    public mutating func shown(_ index: Int) {
        guard pictures.indices.contains(index) else { return }
        self.index = index; decoded = index
    }

    /// Pictures that follow the last one, in order (see `StepCollector.fresh`). Returns how many were added.
    @discardableResult public mutating func append(_ more: [Picture], limit: Int = 360) -> Int {
        pictures.append(contentsOf: more)
        // too many: the earliest go, up to a complete picture, never the one on screen or its own run
        if pictures.count > limit, let cut = pictures[...index].lastIndex(where: { $0.key }), cut > 0 {
            pictures.removeFirst(cut); index -= cut
            decoded = decoded.flatMap { $0 >= cut ? $0 - cut : nil }
        }
        return more.count
    }

    /// Pictures that come just before the first one, in order and beginning at a complete picture. Returns how many
    /// were added (none when they do not begin at one: nothing could be decoded from them).
    @discardableResult public mutating func prepend(_ more: [Picture], limit: Int = 360) -> Int {
        guard more.first?.key == true else { return 0 }
        pictures.insert(contentsOf: more, at: 0); index += more.count
        decoded = decoded.map { $0 + more.count }
        // too many: the latest go, never the one on screen
        if pictures.count > limit { pictures.removeLast(min(pictures.count - limit, pictures.count - 1 - index)) }
        if let d = decoded, d >= pictures.count { decoded = nil }
        return more.count
    }
}

/// Gathers the pictures of one answer from the server until it holds what a step asked for.
///
/// The server answers from the complete picture at or before the moment asked for, so an answer begins with pictures
/// that are already held. Which picture is which is told by its bytes, not its time: a camera on a poor link
/// delivers pictures in bursts, and those of one burst are stamped almost alike. The time decides only when the
/// bytes are never seen again.
public struct StepCollector<Payload> {
    public typealias Picture = StepPicture<Payload>
    public typealias Same = (Payload) -> Bool

    public enum Want {
        /// The first window: the pictures around the one on screen, which was recorded at about `time`.
        case around(time: Double)
        /// The pictures after the last one held, which was recorded at `after`.
        case later(after: Double)
        /// The pictures before the first one held, which was recorded at `before`, back to the complete picture
        /// they hang on.
        case earlier(before: Double)
    }

    public let want: Want
    /// Tells the picture the answer is measured from when it arrives again: the one on screen (`.around`), the last
    /// held (`.later`), the first held (`.earlier`). Nil when its bytes were not kept.
    private let same: Same?
    /// Every picture of the answer, from its first complete one.
    public private(set) var pictures = [Picture]()
    /// Which of `pictures` is the one the answer is measured from, once it is known.
    public private(set) var anchor: Int?
    public private(set) var done = false
    /// The answer stopped before the picture it is measured from was reached: the anchor is then a guess by time, and
    /// pictures may be missing between this answer and those held. Only an answer that ended because the recording
    /// itself ends there may still be used.
    public private(set) var cutShort = false
    /// How many pictures past the anchor are gathered, so that the next steps forward need no new answer.
    public let ahead: Int
    /// How far past the time asked for the anchor is still looked for by its bytes. (The time kept while a recording
    /// plays for a long while can fall behind the truth, never run ahead of it.)
    public static var patience: Double { 2.0 }
    /// A picture this much earlier than the time asked for cannot be the anchor, whatever its bytes: in a scene where
    /// nothing moves, two pictures some way apart can be alike to the last byte.
    public static var early: Double { 0.25 }

    public init(_ want: Want, same: Same? = nil, ahead: Int = 40) { self.want = want; self.same = same; self.ahead = ahead }

    private var mark: Double {
        switch want { case .around(let t), .later(let t), .earlier(let t): return t }
    }

    /// The moment to ask the server for. It answers from the complete picture at or before that moment.
    public var ask: Double {
        if case .earlier(let t) = want { return t - StepTime.slack }
        return mark
    }

    /// The pictures the window does not hold yet: after the anchor (`.later`), or before it (`.earlier`).
    /// For `.around` every picture is new.
    public var fresh: [Picture] {
        switch want {
        case .around: return pictures
        case .later: return anchor.map { Array(pictures[($0 + 1)...]) } ?? []
        case .earlier: return anchor.map { Array(pictures[..<$0]) } ?? []
        }
    }

    /// A picture has arrived. Returns true when nothing more is needed (the answer can be closed).
    @discardableResult public mutating func arrived(_ p: Picture) -> Bool {
        guard !done else { return true }
        if pictures.isEmpty, !p.key { return false }            // nothing can be decoded before a complete picture
        pictures.append(p)
        let i = pictures.count - 1
        if anchor == nil {
            if let same, p.time >= mark - StepCollector.early, same(p.payload) { anchor = i }
            // never seen again by its bytes (or they were not kept): the time decides
            else if p.time > mark + (same == nil ? StepTime.slack : StepCollector.patience) || pictures.count > 900 { anchor = byTime() }
        }
        guard let a = anchor else { return false }
        switch want {
        case .around, .later: if i - a >= ahead { done = true }
        case .earlier: done = true                              // everything before the anchor is in
        }
        return done
    }

    /// The answer ended (the recording stops here, or the connection did).
    public mutating func ended() {
        guard !done else { return }
        done = true
        if anchor == nil { cutShort = true; if !pictures.isEmpty { anchor = byTime() } }
    }

    /// The anchor by time alone. `.around` and `.later`: the last picture at or before the mark (the first when all
    /// are later). `.earlier`: the first picture at or after the mark (past the end when all are earlier).
    private func byTime() -> Int {
        switch want {
        case .around: return pictures.lastIndex { $0.time <= mark + StepTime.slack } ?? 0
        case .later: return pictures.lastIndex { $0.time <= mark + StepTime.slack } ?? -1
        case .earlier: return pictures.firstIndex { $0.time >= mark - StepTime.slack } ?? pictures.count
        }
    }
}
