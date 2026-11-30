import Foundation

/// A go2rtc relay's small web interface: enough to ask it to fetch one more stream for a while. Used when a recorder
/// sits on a network this machine cannot reach but a relay that already carries its cameras can.
public enum StreamRelay {
    private static func call(_ host: String, _ port: UInt16, _ method: String, _ path: String, wait: Double = 6) -> (status: Int, body: String) {
        guard let ip = resolveIPv4(host) else { return (0, "") }
        let head = "\(method) \(path) HTTP/1.1\r\nHost: \(host):\(port)\r\nUser-Agent: Camdwell\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        guard let a = exchange(ip, port, [Data(head.utf8)], timeout: wait, whole: true).first, !a.isEmpty else { return (0, "") }
        let text = String(decoding: a, as: UTF8.self)
        let status = Int(text.split(separator: " ").dropFirst().first ?? "") ?? 0
        return (status, text.components(separatedBy: "\r\n\r\n").dropFirst().joined(separator: "\r\n\r\n"))
    }

    private static func escaped(_ s: String) -> String {
        var ok = CharacterSet.alphanumerics; ok.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: ok) ?? s
    }

    /// True when something that speaks RTSP answers at that address within the wait.
    public static func answers(host: String, port: UInt16 = 554, wait: Double = 2.5) -> Bool {
        guard let ip = resolveIPv4(host) else { return false }
        let ask = "OPTIONS rtsp://\(host):\(port)/ RTSP/1.0\r\nCSeq: 1\r\nUser-Agent: Camdwell\r\n\r\n"
        return !(exchange(ip, port, [Data(ask.utf8)], timeout: wait).first ?? Data()).isEmpty
    }

    /// True when a web server answers at that address within the wait (cameras answer ONVIF over the web).
    public static func webAnswers(host: String, port: UInt16 = 80, wait: Double = 2) -> Bool {
        guard let ip = resolveIPv4(host) else { return false }
        return !(exchange(ip, port, [Data("GET / HTTP/1.0\r\nHost: \(host)\r\n\r\n".utf8)], timeout: wait).first ?? Data()).isEmpty
    }

    /// True when a go2rtc relay's interface answers at that host.
    public static func isRelay(_ host: String, port: UInt16 = 1984) -> Bool {
        let r = call(host, port, "GET", "/api", wait: 3)
        return r.status == 200 && r.body.contains("\"rtsp\"")
    }

    /// Asks the relay to offer `source` under `name` until it is removed. Nothing is written to the relay's own settings.
    public static func add(host: String, port: UInt16 = 1984, name: String, source: String) -> Bool {
        call(host, port, "PUT", "/api/streams?name=\(escaped(name))&src=\(escaped(source))").status == 200
    }

    public static func remove(host: String, port: UInt16 = 1984, name: String) {
        _ = call(host, port, "DELETE", "/api/streams?src=\(escaped(name))")
    }
}
