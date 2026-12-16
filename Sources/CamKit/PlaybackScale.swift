import Foundation

/// Zoom changes the time shown, never the position requested from the recorder.
public enum PlaybackScale: CaseIterable {
    case overview, fiveMinutes, minute

    public var step: Int {
        switch self { case .overview: return 60; case .fiveMinutes, .minute: return 10 }
    }

    public func window(hours: Int, position: Date, now: Date) -> (begin: Date, end: Date) {
        let span: TimeInterval
        switch self {
        case .overview: span = Double(hours) * 3600
        case .fiveMinutes: span = 300
        case .minute: span = 60
        }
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
