import Foundation

/// Counts what arrives and says, every two seconds, how many kilobits a second that was.
public struct RateMeter {
    private var bytes = 0
    private var since = 0.0

    public init() {}

    public mutating func reset() { bytes = 0; since = 0 }

    /// Adds what has just arrived. Answers with the rate when two seconds have gone by since the last answer.
    public mutating func add(_ n: Int, now: Double = ProcessInfo.processInfo.systemUptime) -> Int? {
        if since == 0 { since = now }
        bytes += n
        let dt = now - since
        guard dt >= 2 else { return nil }
        let k = Int((Double(bytes) * 8 / dt / 1000).rounded())
        bytes = 0; since = now
        return k
    }

    /// A rate as people read it: "850 kbit/s", "3.2 Mbit/s".
    public static func words(_ kbps: Int) -> String {
        kbps >= 1000 ? String(format: "%.1f Mbit/s", Double(kbps) / 1000) : "\(kbps) kbit/s"
    }
}
