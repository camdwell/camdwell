import Foundation

/// Turn and zoom for a camera that hangs off a Hikvision recorder (a camera on a coax cable has no address of its
/// own): the commands go to the recorder, which passes them down the cable to the camera on that channel.
public final class RecorderPTZ {
    let ip: UInt32, port: UInt16, channel: Int
    let creds: Credentials
    private var auth: AuthChallenge?
    private let lock = NSLock()

    public init?(host: String, channel: Int, _ creds: Credentials) {
        let parts = host.split(separator: ":")
        guard let first = parts.first, let v = ipValue(String(first)), channel > 0 else { return nil }
        ip = v; port = parts.count > 1 ? UInt16(parts[1]) ?? 80 : 80; self.channel = channel; self.creds = creds
    }

    /// One request to the recorder, answering its login challenge. Status 0 = no answer.
    func call(_ method: String, _ path: String, _ body: String = "") -> (status: Int, xml: String) {
        lock.lock(); defer { lock.unlock() }
        for attempt in 0..<2 {
            var head = "\(method) \(path) HTTP/1.1\r\nHost: \(ipString(ip)):\(port)\r\nConnection: close\r\n"
            if !body.isEmpty { head += "Content-Type: application/xml\r\nContent-Length: \(body.utf8.count)\r\n" }
            if auth != nil { head += "Authorization: " + auth!.header(method: method, uri: path, creds) + "\r\n" }
            let raw = exchange(ip, port, [Data((head + "\r\n" + body).utf8)], timeout: 4, whole: true).first ?? Data()
            let text = String(decoding: raw, as: UTF8.self)
            guard text.hasPrefix("HTTP/") else { return (0, "") }
            let status = Int(text.split(separator: " ").dropFirst().first ?? "") ?? 0
            let parts = text.components(separatedBy: "\r\n\r\n")
            var xml = parts.dropFirst().joined(separator: "\r\n\r\n")
            if headerValues("Transfer-Encoding", parts[0]).contains(where: { $0.lowercased().contains("chunked") }), let sep = raw.range(of: Data("\r\n\r\n".utf8)) {
                xml = String(decoding: unchunk(raw[sep.upperBound...]).data, as: UTF8.self)
            }
            if status == 401, attempt == 0, let ch = AuthChallenge(headerValues("WWW-Authenticate", parts[0]), allowPlain: creds.allowPlain) { auth = ch; continue }
            return (status, xml)
        }
        return (401, "")
    }

    private var base: String { "/ISAPI/PTZCtrl/channels/\(channel)" }

    /// Whether the recorder knows this channel as one it can pass turn-and-zoom commands to. nil = it did not answer.
    public func known() -> Bool? {
        let r = call("GET", base)
        return r.status == 0 ? nil : r.status == 200 && r.xml.contains("PTZChannel")
    }

    /// Starts the camera moving and keeps it moving until `stop`. Each value is a speed from -1 to 1.
    @discardableResult public func move(pan: Double, tilt: Double, zoom: Double) -> Bool {
        call("PUT", base + "/continuous", RecorderPTZ.moveBody(pan: pan, tilt: tilt, zoom: zoom)).status == 200
    }

    @discardableResult public func stop() -> Bool { move(pan: 0, tilt: 0, zoom: 0) }

    /// The views saved for this channel.
    public func presets() -> [OnvifClient.Preset] { RecorderPTZ.presets(in: call("GET", base + "/presets").xml) }

    @discardableResult public func goto(preset: String) -> Bool {
        guard let n = Int(preset), n > 0 else { return false }
        return call("PUT", base + "/presets/\(n)/goto").status == 200
    }

    static func moveBody(pan: Double, tilt: Double, zoom: Double) -> String {
        func v(_ x: Double) -> Int { Int((min(max(x.isFinite ? x : 0, -1), 1) * 100).rounded()) }
        return "<PTZData><pan>\(v(pan))</pan><tilt>\(v(tilt))</tilt><zoom>\(v(zoom))</zoom></PTZData>"
    }

    /// The saved views in a recorder's answer: only those switched on, by number.
    static func presets(in xml: String) -> [OnvifClient.Preset] {
        blocks("PTZPreset", xml).compactMap { b in
            func t(_ k: String) -> String? {
                guard let a = b.body.range(of: "<\(k)>"), let e = b.body.range(of: "</\(k)>", range: a.upperBound..<b.body.endIndex) else { return nil }
                return String(b.body[a.upperBound..<e.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard t("enabled") != "false", let id = t("id"), Int(id) != nil else { return nil }
            let name = t("presetName") ?? ""
            return OnvifClient.Preset(id: id, name: name.isEmpty ? "View \(id)" : name)
        }
    }
}
