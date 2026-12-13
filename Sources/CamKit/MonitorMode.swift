import Foundation

/// Monitor mode: a device left showing a wall of cameras, such as a spare tablet on a charger. The wall fills the
/// screen, its buttons go away until the screen is touched, the walls can take turns, and the screen can be dimmed at
/// night. These are the rules; the app's screens only ask them what to do.
public enum MonitorMode {
    /// The choices for how long a wall stays before the next takes its turn, in seconds. 0 = the wall stays.
    public static let turns = [0, 15, 30, 60, 300]
    /// How long after the last touch the buttons go away.
    public static let hideAfter = 10.0
    /// After a touch a wall is not taken away for at least this long: someone is using it.
    public static let touchHold = 30.0
    /// After a touch at night the screen stays at the person's own brightness for this long, so they can see what they do.
    public static let touchLight = 60.0

    /// The wall that follows `current` in `walls`, going round to the first after the last. nil when there is no other
    /// wall to go to. A wall that is no longer among them (its last camera was moved away) gives way to the first.
    public static func next(after current: String, in walls: [String]) -> String? {
        guard let i = walls.firstIndex(of: current) else { return walls.first }
        guard walls.count > 1 else { return nil }
        return walls[(i + 1) % walls.count]
    }

    /// Whether it is time for the next wall: this one has had its turn of `every` seconds, and nobody has touched the
    /// screen for the turn's length or `touchHold`, whichever is longer. `every` of 0 or less never changes the wall.
    public static func due(now: Double, shown: Double, touched: Double, every: Int) -> Bool {
        guard every > 0 else { return false }
        return now - shown >= Double(every) && now - touched >= max(Double(every), touchHold)
    }

    /// Whether the buttons should be out of sight: `hideAfter` has gone by since the last touch.
    public static func hidden(now: Double, touched: Double) -> Bool { now - touched >= hideAfter }

    /// Whether `minute` (minutes after midnight) is inside the night that runs from `from` to `to`. A night may cross
    /// midnight (22:00 to 06:00). From and to the same means no night at all. Its first minute is night; its last is not.
    public static func isNight(minute: Int, from: Int, to: Int) -> Bool {
        let m = wrap(minute), a = wrap(from), b = wrap(to)
        if a == b { return false }
        return a < b ? (m >= a && m < b) : (m >= a || m < b)
    }

    /// Whether the screen should be dimmed now: it is night, and the screen was not touched in the last `touchLight` seconds.
    public static func dimNow(minute: Int, from: Int, to: Int, now: Double, touched: Double) -> Bool {
        isNight(minute: minute, from: from, to: to) && now - touched >= touchLight
    }

    /// Minutes after midnight at `date` on the person's own clock.
    public static func minute(_ date: Date, in zone: TimeZone = .current) -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let c = cal.dateComponents([.hour, .minute], from: date)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }

    /// The time of day as a clock would show it to a 24-hour reader, for tests and logs: "22:05".
    public static func clock(_ minute: Int) -> String {
        let m = wrap(minute)
        return String(format: "%02d:%02d", m / 60, m % 60)
    }

    private static func wrap(_ m: Int) -> Int { ((m % 1440) + 1440) % 1440 }
}

/// Keeps the screen's brightness honest while monitor mode dims it. The screen is only ever made darker, the
/// brightness the person had is remembered when dimming starts and put back when it ends, and while dimmed the
/// person's own changes are left alone.
public struct Dimmer: Equatable {
    /// The brightness the screen had when dimming began; nil while the screen is not dimmed by us.
    public private(set) var own: Double?

    public init() {}

    /// Tell it whether the screen should be dimmed now, how dim (0...1), and the brightness the screen has. It answers
    /// with a brightness to set, or nil when the screen should be left as it is.
    public mutating func step(dim: Bool, level: Double, screen: Double) -> Double? {
        if dim {
            guard own == nil else { return nil }        // already dimmed: what the person does with it now is theirs
            own = screen
            let to = min(max(level, 0), 1)
            return screen > to ? to : nil               // never brighter than they had it
        }
        guard let was = own else { return nil }
        own = nil
        return was == screen ? nil : was
    }
}
