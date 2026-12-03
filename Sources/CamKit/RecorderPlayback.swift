import Foundation

/// Where a recorder (NVR/DVR) plays its stored footage from, for a moment in the past.
public enum RecorderPlayback {
    /// The path and query of the RTSP address. `vendor` is "uniview" or anything else for Hikvision; `track` is the camera's
    /// channel on a Uniview recorder ("3") and its track on a Hikvision one ("301").
    public static func path(vendor: String?, track: String, from: Date, span: TimeInterval, zone: TimeZone = .current) -> String {
        if vendor == "uniview" {
            // Uniview takes the moment as seconds since 1970
            return "/c\(track)/b\(Int(from.timeIntervalSince1970))/e\(Int(from.timeIntervalSince1970 + span))/replay/"
        }
        // Hikvision reads this as the recorder's own clock time, whatever the "Z" at the end says
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"; f.timeZone = zone; f.locale = Locale(identifier: "en_US_POSIX")
        return "/Streaming/tracks/\(track)?starttime=\(f.string(from: from))&endtime=\(f.string(from: from.addingTimeInterval(span)))"
    }

    /// The track of the same camera's lighter (second) stream, where the recorder numbers its tracks so: beside a
    /// Hikvision recorder's "301" there is "302". Whether the recorder keeps that stream is for it to say when asked.
    public static func lighterTrack(vendor: String?, track: String) -> String? {
        guard vendor != "uniview", let n = Int(track), n >= 101, n % 100 == 1 else { return nil }
        return String(n + 1)
    }

    public static func url(host: String, vendor: String?, track: String, from: Date, span: TimeInterval = 7200, zone: TimeZone = .current) -> URL? {
        URL(string: "rtsp://\(host):554" + path(vendor: vendor, track: track, from: from, span: span, zone: zone))
    }
}
