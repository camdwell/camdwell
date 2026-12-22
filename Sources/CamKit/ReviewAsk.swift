import Foundation

/// When the app may ask for an App Store rating. The ask comes after a good moment (someone has just watched one of
/// their own cameras large), only once they have come back to Camdwell on a few different days, at most once for each
/// version of the app and not more often than every few months. It never comes soon after a snapshot or a video was
/// saved: what is saved from a camera may be the record of a break-in, and that is no moment to ask for stars. The
/// system shows the request at most three times a year whatever we ask, and never in TestFlight builds; this keeps us
/// well inside that.
public struct ReviewAsk: Codable, Equatable {
    /// Days (counted from 1 Jan 1970 in the person's own time zone) on which a camera of theirs was watched large.
    public private(set) var days: [Int] = []
    /// The day and app version of the last ask.
    public private(set) var lastDay: Int?
    public private(set) var lastVersion: String?

    /// Different days of use before the first ask.
    public static let daysBefore = 4
    /// Seconds after a snapshot or a video was saved in which nothing is asked.
    public static let quietAfterSaving = 3600.0
    /// Days between asks.
    public static let gap = 120

    public init() {}

    /// Notes that one of the person's own cameras was watched large on `day`, and says whether this is the moment to
    /// ask. When it says yes, the ask is noted for `version` straight away. `hold`: this is no moment to ask (something
    /// was just saved, or something else is on screen by now); the day counts all the same, and a later time asks.
    public mutating func watched(day: Int, version: String, hold: Bool = false) -> Bool {
        if !days.contains(day) { days.append(day); if days.count > 30 { days.removeFirst(days.count - 30) } }
        guard !hold, days.count >= Self.daysBefore, lastVersion != version else { return false }
        if let l = lastDay, day - l < Self.gap { return false }
        lastDay = day; lastVersion = version
        return true
    }

    /// The day number of `date` in `zone`.
    public static func day(_ date: Date, in zone: TimeZone = .current) -> Int {
        Int(floor((date.timeIntervalSince1970 + Double(zone.secondsFromGMT(for: date))) / 86_400))
    }
}
