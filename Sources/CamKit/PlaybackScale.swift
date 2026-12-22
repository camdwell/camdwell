import Foundation

/// Zoom changes the time shown, never the position requested from the recorder.
public enum PlaybackScale: CaseIterable {
    case overview, tenMinutes, fiveMinutes, minute

    public var step: Int {
        switch self { case .overview: return 60; case .tenMinutes, .fiveMinutes, .minute: return 10 }
    }

    /// How much time the strip shows, in seconds.
    public func span(hours: Int) -> TimeInterval {
        switch self {
        case .overview: return Double(hours) * 3600
        case .tenMinutes: return 600
        case .fiveMinutes: return 300
        case .minute: return 60
        }
    }

    /// Seconds between the marks on an enlarged strip, and between those that have their time written under them.
    /// nil for the overview, which marks whole hours.
    public var marks: (every: Double, written: Double)? {
        switch self {
        case .overview: return nil
        case .tenMinutes: return (60, 120)
        case .fiveMinutes: return (30, 60)
        case .minute: return (5, 15)
        }
    }

    public func window(hours: Int, position: Date, now: Date) -> (begin: Date, end: Date) {
        let span = span(hours: hours)
        let end = min(position.addingTimeInterval(span / 2), now)
        return (end.addingTimeInterval(-span), end)
    }

    public func target(fraction: Double, begin: Date, end: Date) -> Date {
        let offset = end.timeIntervalSince(begin) * min(1, max(0, fraction))
        return begin.addingTimeInterval(self == .overview ? offset : offset.rounded())
    }

    /// Keep the recorder's existing live shortcut in overview. In detail, allow
    /// seeking into the last 30 seconds without unexpectedly jumping to live.
    public func returnsToLive(_ target: Date, now: Date, skipping: Bool) -> Bool {
        if self != .overview { return now.timeIntervalSince(target) < 0.5 }
        return now.timeIntervalSince(target) < (skipping ? 15 : 30)
    }
}
