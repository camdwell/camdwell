import Foundation

/// Logging in to one found device and learning where its video is.
public enum CameraLogin {
    /// Stream addresses the common makers use, main then light. Tried only when the device will not say over ONVIF.
    static let usual: [(maker: String, main: String, sub: String)] = [
        // Stream paths documented for Aqara G5 Pro and Eufy's RTSP-enabled models.
        // These brands do not provide ONVIF addresses on all supported models.
        ("aqara", "/1520p", "/360p"), ("eufy", "/live0", "/live0"),
        ("hikvision", "/Streaming/Channels/101", "/Streaming/Channels/102"),
        ("dahua", "/cam/realmonitor?channel=1&subtype=0", "/cam/realmonitor?channel=1&subtype=1"),
        ("amcrest", "/cam/realmonitor?channel=1&subtype=0", "/cam/realmonitor?channel=1&subtype=1"),
        ("uniview", "/media/video1", "/media/video2"),
        ("tp-link", "/stream1", "/stream2"),
        ("reolink", "/h264Preview_01_main", "/h264Preview_01_sub"),
        ("axis", "/axis-media/media.amp", "/axis-media/media.amp?resolution=640x360"),
        ("xiongmai", "/user=admin_password=_channel=1_stream=0.sdp", "/user=admin_password=_channel=1_stream=1.sdp"),
        ("aqara", "/1520p", "/360p"),
        ("eufy", "/live0", "/live0"),
        ("", "/stream1", "/stream2"), ("", "/11", "/12"), ("", "/live/ch00_0", "/live/ch00_1"), ("", "/live", "/live"), ("", "/", "/"),
    ]

    /// Asks an RTSP address to describe itself, logging in if asked. Returns the status (0 = no answer) and the video codec found.
    public static func describe(_ url: String, _ c: Credentials?) -> (status: Int, codec: String?) {
        // the address is written into the request as it is, so one with a line break or a space in it is not an address
        guard !url.unicodeScalars.contains(where: { $0.value < 0x21 || $0.value == 0x7f }) else { return (0, nil) }
        guard let u = URL(string: url), let host = u.host, let ip = ipValue(host), let port = UInt16(exactly: u.port ?? 554), var conn = TCPConn(ip, port) else { return (0, nil) }
        var auth: AuthChallenge?
        var text = ""
        var fresh = false               // the answer was sent over a second connection, whose first reply may be a new challenge
        for seq in 1...3 {
            var req = "DESCRIBE \(url) RTSP/1.0\r\nCSeq: \(seq)\r\nAccept: application/sdp\r\nUser-Agent: Camdwell/0.1\r\n"
            if let c, auth != nil { req += "Authorization: " + auth!.header(method: "DESCRIBE", uri: url, c) + "\r\n" }
            text = conn.ask(Data((req + "\r\n").utf8))
            // some recorders hang up after asking for a login: the answer then goes over a fresh connection
            if seq == 2, !text.hasPrefix("RTSP/"), let again = TCPConn(ip, port) { conn = again; fresh = true; text = conn.ask(Data((req + "\r\n").utf8)) }
            // a reply is trusted only once its headers have ended (the blank line): noise that merely starts with "RTSP/" is not one
            guard text.hasPrefix("RTSP/"), text.contains("\r\n\r\n") else { return (0, nil) }
            let status = Int(text.split(separator: " ").dropFirst().first ?? "") ?? 0
            // a login is sent once; once more only where the fresh connection handed out a new challenge to answer
            if status == 401, seq == 1 || (seq == 2 && fresh), let c {
                let asked = headerValues("WWW-Authenticate", text.components(separatedBy: "\r\n\r\n")[0])
                if let ch = AuthChallenge(asked, allowPlain: c.allowPlain) { auth = ch; continue }
                if asked.contains(where: { $0.lowercased().hasPrefix("basic") }) { return (-401, nil) }      // only an unscrambled login is offered
            }
            var codec: String?
            let up = text.uppercased()
            if let r = up.range(of: "M=VIDEO") {
                let v = up[r.lowerBound...]
                codec = v.contains("H265") || v.contains("HEVC") ? "H265" : v.contains("H264") ? "H264" : v.contains("JPEG") ? "JPEG" : nil
            }
            return (status, codec)
        }
        return (401, nil)
    }

    /// A maker's name that says nothing.
    static func isPlaceholder(_ name: String) -> Bool {
        ["", "none", "n/a", "unknown"].contains(name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    /// Logs in to a found device and returns its picture sources with a stream address for each.
    public static func login(_ d: FoundDevice, _ c: Credentials) -> LoginOutcome {
        var why = "The device did not answer."
        var sawRefusal = false
        if let client = OnvifClient(ip: d.ip, onvif: d.onvif, c) {
            switch client.details() {
            case .ok(var det):
                // confirm the login really opens the video, and fill in what ONVIF left out
                let probe = describe(det.channels[0].sub.url, c)
                if probe.status == 401 { return .wrongPassword }
                if probe.status == -401 { return .noVideo("This device only accepts a password sent unscrambled. Add it by its address to allow that for this one device.") }
                if probe.status == 200 {
                    // some cameras fill the field with a placeholder ("NONE" on a Uniview): the scan's brand is better than that
                    if let m = det.manufacturer, isPlaceholder(m) { det.manufacturer = nil }
                    if det.manufacturer == nil { det.manufacturer = d.brand }
                    // ONVIF's older stream list cannot say "H.265" and reports H264 instead: ask each stream what it really is
                    var seen = [String: String]()
                    func real(_ s: StreamInfo) -> StreamInfo {
                        var s = s
                        if seen[s.url] == nil { seen[s.url] = describe(s.url, c).codec ?? s.codec }
                        s.codec = seen[s.url]!
                        return s
                    }
                    seen[det.channels[0].sub.url] = probe.codec ?? det.channels[0].sub.codec
                    for i in det.channels.indices {
                        det.channels[i].main = real(det.channels[i].main)
                        det.channels[i].sub = real(det.channels[i].sub)
                        det.channels[i].all = det.channels[i].all.map { seen[$0.url] != nil ? real($0) : $0 }
                    }
                    return .ok(det)
                }
                why = "ONVIF listed streams, but the first one would not open (RTSP \(probe.status))."
            case .wrongPassword: sawRefusal = true
            case .noVideo(let w): why = w
            case .unreachable: break
            }
        }
        // no ONVIF, or ONVIF without video: try the addresses this maker's cameras usually use
        let port = d.rtspPorts.first ?? 554
        let brand = (d.brand ?? "").lowercased()
        let order = usual.filter { !$0.maker.isEmpty && brand.contains($0.maker) } + usual.filter { $0.maker.isEmpty || !brand.contains($0.maker) }
        var refused = 0, answered = 0
        for u in order {
            let main = "rtsp://\(d.ip):\(port)\(u.main)"
            let r = describe(main, c)
            if r.status == 0 { continue }
            answered += 1
            if r.status == -401 { return .noVideo("This device only accepts a password sent unscrambled. Add it by its address to allow that for this one device.") }
            // A refused login is tried no further: cameras lock an account after a handful of wrong passwords, so a device
            // gets at most two attempts here (ONVIF, which on some makes has its own user list, and one stream address).
            if r.status == 401 { refused += 1; break }
            guard r.status == 200 else { continue }
            let subURL = "rtsp://\(d.ip):\(port)\(u.sub)"
            let sr = u.sub == u.main ? r : describe(subURL, c)
            let m = StreamInfo(name: "Main", codec: r.codec ?? "?", width: 0, height: 0, fps: nil, url: main, source: "0")
            let s = sr.status == 200 ? StreamInfo(name: "Sub", codec: sr.codec ?? "?", width: 0, height: 0, fps: nil, url: subURL, source: "0") : m
            return .ok(CameraDetails(manufacturer: d.brand, model: d.model, firmware: nil, serial: nil,
                                     channels: [Channel(source: "0", main: m, sub: s, all: s == m ? [m] : [m, s], ptzProfile: nil)], ptzService: nil, via: "the maker's usual stream address"))
        }
        if sawRefusal || refused > 0 { return .wrongPassword }
        if answered == 0 && d.rtspPorts.isEmpty { return why == "The device did not answer." ? .unreachable : .noVideo(why) }
        return .noVideo(why == "The device did not answer." ? "It answers video requests but none of the usual stream addresses exist on it." : why)
    }
}
