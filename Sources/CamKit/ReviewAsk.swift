import Foundation

/// When the app may ask for an App Store rating. The ask comes after a good moment (someone has just watched one of
/// their own cameras large), only once they have come back to Camdwell on a few different days (fewer when they have
/// just saved a snapshot or a video of it, which is the app having been useful), at most once for each
/// version of the app and not more often than every few months. The system shows the request at most three times a
/// year whatever we ask, and never in TestFlight builds; this keeps us well inside that.
public struct ReviewAsk: Codable, Equatable {
    /// Days (counted from 1 Jan 1970 in the person's own time zone) on which a camera of theirs was watched large.
    public private(set) var days: [Int] = []
    /// The day and app version of the last ask.
    public private(set) var lastDay: Int?
    public private(set) var lastVersion: String?

    /// Different days of use before the first ask.
    public static let daysBefore = 4
    /// Different days of use before the first ask when a snapshot or a video was saved in the viewing just ended.
    public static let daysAfterSaving = 2
    /// Days between asks.
    public static let gap = 120

    public init() {}

    /// Notes that one of the person's own cameras was watched large on `day`, and says whether this is the moment to
    /// ask. When it says yes, the ask is noted for `version` straight away.
    public mutating func watched(day: Int, version: String, saved: Bool = false) -> Bool {
        if !days.contains(day) { days.append(day); if days.count > 30 { days.removeFirst(days.count - 30) } }
        guard days.count >= (saved ? Self.daysAfterSaving : Self.daysBefore), lastVersion != version else { return false }
        if let l = lastDay, day - l < Self.gap { return false }
        lastDay = day; lastVersion = version
        return true
    }

    /// The day number of `date` in `zone`.
    public static func day(_ date: Date, in zone: TimeZone = .current) -> Int {
        Int(floor((date.timeIntervalSince1970 + Double(zone.secondsFromGMT(for: date))) / 86_400))
    }
}
