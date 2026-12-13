import Foundation

/// Where a Camdwell server holds recordings of a camera, worked out from the server's own answer (`/api/footage`)
/// for a timeline to show. Plain numbers only, so it can be tested anywhere.
public enum FootageBand {
    /// The stretches the server has of one camera, oldest first: its full-quality recording and its ordinary one
    /// together, with stretches that touch or overlap made one. Anything in the answer that is not a pair of real
    /// moments in order is left out. A camera the answer does not name has none.
    /// `kinds` narrows it to one recording: "full" alone is what a server can hand over as a file.
    public static func spans(_ answer: [String: Any], camera: String, kinds: [String] = ["full", "small"]) -> [ClosedRange<Double>] {
        let cams = (answer["cameras"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        guard let one = cams.first(where: { $0["id"] as? String == camera }) else { return [] }
        var all = [ClosedRange<Double>]()
        for kind in kinds {
            for case let pair as [Any] in one[kind] as? [Any] ?? [] {
                guard pair.count == 2, let a = (pair[0] as? NSNumber)?.doubleValue, let b = (pair[1] as? NSNumber)?.doubleValue,
                      a.isFinite, b.isFinite, a > 0, b >= a else { continue }
                all.append(a...b)
            }
        }
        return joined(all, within: 0)
    }

    /// Stretches in order, with any two no further apart than `gap` seconds made one.
    public static func joined(_ spans: [ClosedRange<Double>], within gap: Double) -> [ClosedRange<Double>] {
        var out = [ClosedRange<Double>]()
        for s in spans.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = out.last, s.lowerBound - last.upperBound <= gap { out[out.count - 1] = last.lowerBound...max(last.upperBound, s.upperBound) }
            else { out.append(s) }
        }
        return out
    }

    /// The same stretches as parts of a timeline that runs from `from` to `to`: where each begins and how long it is,
    /// both as a share of the whole (0 to 1). What lies outside the timeline is cut off, and breaks shorter than
    /// `least` of the whole (too small to see) are closed, so a day of recording is a handful of parts.
    public static func parts(_ spans: [ClosedRange<Double>], from: Double, to: Double, least: Double = 1.0 / 400) -> [(start: Double, length: Double)] {
        let whole = to - from
        guard whole > 0, whole.isFinite, from.isFinite else { return [] }
        var out = [(start: Double, length: Double)]()
        for s in joined(spans, within: max(0, least) * whole) where s.upperBound > from && s.lowerBound < to {
            let a = max(s.lowerBound, from), b = min(s.upperBound, to)
            out.append(((a - from) / whole, (b - a) / whole))
        }
        return out
    }

    /// Of those parts, what lies before `upTo` (a share of the whole): the recorded stretches already behind the
    /// place being watched. A part that `upTo` falls inside is cut there; nothing is left of a part after it.
    public static func before(_ parts: [(start: Double, length: Double)], upTo: Double) -> [(start: Double, length: Double)] {
        guard upTo.isFinite else { return [] }
        return parts.compactMap { p in
            let end = min(p.start + p.length, upTo)
            return end > p.start ? (p.start, end - p.start) : nil
        }
    }
}
