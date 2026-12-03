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
    func call(_ method: String, _ path: String, _ body: String = "", timeout: Double = 4) -> (status: Int, xml: String) {
        lock.lock(); defer { lock.unlock() }
        for attempt in 0..<2 {
            var head = "\(method) \(path) HTTP/1.1\r\nHost: \(ipString(ip)):\(port)\r\nConnection: close\r\n"
            if !body.isEmpty { head += "Content-Type: application/xml\r\nContent-Length: \(body.utf8.count)\r\n" }
            if auth != nil { head += "Authorization: " + auth!.header(method: method, uri: path, creds) + "\r\n" }
            let raw = exchange(ip, port, [Data((head + "\r\n" + body).utf8)], timeout: timeout, whole: true).first ?? Data()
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
    /// A recorder answers most commands in a fifth of a second but now and then takes several seconds or says nothing.
    /// A camera left turning is worse than one that started late, so a move that nobody ends is ended here.
    @discardableResult public func move(pan: Double, tilt: Double, zoom: Double) -> Bool {
        let mine = bump()
        let body = RecorderPTZ.moveBody(pan: pan, tilt: tilt, zoom: zoom)
        var ok = call("PUT", base + "/continuous", body, timeout: 2.5).status == 200
        // not taken, and still wanted (nothing newer has been asked): once more
        if !ok, current() == mine { ok = call("PUT", base + "/continuous", body).status == 200 }
        DispatchQueue.global().asyncAfter(deadline: .now() + RecorderPTZ.longestMove) { [weak self] in
            guard let self, self.current() == mine else { return }
            self.stop()
        }
        return ok
    }

    /// Stops the camera. A stop that the recorder did not take is sent again: it must not be lost.
    @discardableResult public func stop() -> Bool {
        _ = bump()
        for attempt in 0..<4 {
            if call("PUT", base + "/continuous", RecorderPTZ.moveBody(pan: 0, tilt: 0, zoom: 0), timeout: attempt == 0 ? 2.5 : 4).status == 200 { return true }
        }
        return false
    }

    static let longestMove = 20.0
    private var turn = 0
    private let turnLock = NSLock()
    private func bump() -> Int { turnLock.lock(); defer { turnLock.unlock() }; turn += 1; return turn }
    private func current() -> Int { turnLock.lock(); defer { turnLock.unlock() }; return turn }

    /// The views saved for this channel.
    public func presets() -> [OnvifClient.Preset] { RecorderPTZ.presets(in: call("GET", base + "/presets").xml) }

    @discardableResult public func goto(preset: String) -> Bool {
        guard let n = Int(preset), n > 0 else { return false }
        _ = bump()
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
