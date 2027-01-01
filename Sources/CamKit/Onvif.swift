import Foundation

/// One video stream a camera offers.
public struct StreamInfo: Codable, Equatable {
    public var name: String
    public var codec: String            // H264, H265, JPEG ...
    public var width: Int
    public var height: Int
    public var fps: Int?
    /// RTSP address, without the login in it.
    public var url: String
    /// Which lens or recorder channel this stream belongs to.
    public var source: String

    public init(name: String, codec: String, width: Int, height: Int, fps: Int?, url: String, source: String) {
        self.name = name; self.codec = codec; self.width = width; self.height = height; self.fps = fps; self.url = url; self.source = source
    }
}

/// One picture source: a camera, one lens of a multi-lens camera, or one channel of a recorder.
public struct Channel: Codable, Equatable {
    public var source: String
    /// The full-quality stream, for when the picture is enlarged.
    public var main: StreamInfo
    /// A light stream for the wall of many cameras; the same as `main` when the camera offers only one.
    public var sub: StreamInfo
    public var all: [StreamInfo]
    /// Set when this picture can be turned and zoomed: the ONVIF profile to steer it with.
    public var ptzProfile: String?
}

public struct CameraDetails: Codable, Equatable {
    public var manufacturer: String?
    public var model: String?
    public var firmware: String?
    public var serial: String?
    public var channels: [Channel]
    /// Where the device takes turn-and-zoom commands, when it has a moving camera.
    public var ptzService: String?
    /// How the streams were learned: "ONVIF", or "tried the maker's usual addresses".
    public var via: String
}

public enum LoginOutcome {
    case ok(CameraDetails)
    case wrongPassword
    /// Reached, and the login may be right, but no video stream could be found. The text says why, for a person.
    case noVideo(String)
    case unreachable
}

private func tag(_ name: String, _ xml: String) -> String? {
    guard let re = try? NSRegularExpression(pattern: "<(?:\\w+:)?" + name + "\\b[^>]*>([^<]*)</(?:\\w+:)?" + name + ">", options: [.dotMatchesLineSeparators]),
          let m = re.firstMatch(in: xml, range: NSRange(xml.startIndex..., in: xml)), let r = Range(m.range(at: 1), in: xml) else { return nil }
    var v = String(xml[r])
    for (a, b) in [("&#xA;", " "), ("&#xD;", " "), ("&#10;", " "), ("&#13;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"), ("&amp;", "&")] {
        v = v.replacingOccurrences(of: a, with: b)
    }
    v = v.trimmingCharacters(in: .whitespacesAndNewlines)
    return v.isEmpty ? nil : v
}

/// The longest ONVIF answer that is searched. A real one, even a recorder's list of a hundred cameras, is a fraction of this.
let maxOnvifAnswer = 1_000_000

/// Every `<name ...>body</name>` in `xml` (with or without a namespace prefix), left to right: each opening tag is paired
/// with the first closing tag after it, and the search goes on after that closing tag. One pass over the text: the
/// pairing used to be a lazy regular expression, which on an answer with many unclosed tags rescanned the rest of the
/// text from every one of them.
func blocks(_ name: String, _ xml: String) -> [(attrs: String, body: String)] {
    guard xml.utf8.count <= maxOnvifAnswer else { return [] }
    let n = Array(name.utf8)
    var text = xml
    var out = [(attrs: String, body: String)]()
    text.withUTF8 { b in
        let count = b.count
        guard count > 0, let base = b.baseAddress else { return }
        func isWord(_ c: UInt8) -> Bool { (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c >= 128 }
        /// The next `byte` at or after `from`, or nil.
        func find(_ byte: Int32, from: Int) -> Int? {
            guard from < count, let p = memchr(base + from, byte, count - from) else { return nil }
            return base.distance(to: p.assumingMemoryBound(to: UInt8.self))
        }
        /// Where the element name ends when one starts at `i`, after an optional `prefix:`; nil when it is not `name`.
        func nameEnd(_ i: Int) -> Int? {
            func plain(_ j: Int) -> Int? {
                guard j + n.count <= count, memcmp(base + j, n, n.count) == 0 else { return nil }
                return j + n.count
            }
            var j = i
            while j < count, isWord(base[j]) { j += 1 }
            if j > i, j < count, base[j] == 58, let e = plain(j + 1) { return e }       // "prefix:name"
            return plain(i)
        }
        var pos = 0
        while let lt = find(60, from: pos) {
            // an opening tag: "<", name, a word boundary, attributes up to ">"
            pos = lt + 1
            guard let e = nameEnd(lt + 1), e >= count || !isWord(base[e]) else { continue }
            guard let gt = find(62, from: e) else { break }                       // no ">" left anywhere
            // its closing tag: the first "</", name, ">" after it. With none, no later opening tag has one either.
            var close = gt + 1
            var found: (start: Int, end: Int)?
            while let c = find(60, from: close) {
                if c + 1 < count, base[c + 1] == 47, let ce = nameEnd(c + 2), ce < count, base[ce] == 62 { found = (c, ce + 1); break }
                close = c + 1
            }
            guard let f = found else { break }
            out.append((String(decoding: UnsafeBufferPointer(start: base + e, count: gt - e), as: UTF8.self),
                        String(decoding: UnsafeBufferPointer(start: base + gt + 1, count: f.start - gt - 1), as: UTF8.self)))
            pos = f.end
        }
    }
    return out
}

private func attr(_ name: String, _ attrs: String) -> String? {
    guard let re = try? NSRegularExpression(pattern: "\\b" + name + "\\s*=\\s*\"([^\"]*)\""),
          let m = re.firstMatch(in: attrs, range: NSRange(attrs.startIndex..., in: attrs)), let r = Range(m.range(at: 1), in: attrs) else { return nil }
    return String(attrs[r])
}

/// Talks ONVIF to one device. ONVIF is the common language of IP cameras: it says what the device is and where its video is.
public final class OnvifClient {
    let ip: UInt32
    let device: URL
    let creds: Credentials
    /// Cameras refuse a login stamped with a time far from their own clock, so every request carries the camera's time, not the Mac's.
    private var clockOffset = 0.0
    private var httpAuth: AuthChallenge?

    public init?(ip: String, onvif: String?, _ creds: Credentials) {
        guard let v = ipValue(ip), let u = URL(string: onvif ?? "http://\(ip)/onvif/device_service") else { return nil }
        self.ip = v; device = u; self.creds = creds
    }

    private func security() -> String {
        let nonce = (0..<16).map { _ in UInt8.random(in: 0...255) }
        let f = ISO8601DateFormatter()
        let created = f.string(from: Date().addingTimeInterval(clockOffset))
        var d = Data(nonce); d.append(Data(created.utf8)); d.append(Data(creds.password.utf8))
        let digest = Data(sha1([UInt8](d))).base64EncodedString()
        func esc(_ s: String) -> String { s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;") }
        return "<s:Header><Security s:mustUnderstand=\"1\" xmlns=\"http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-wssecurity-secext-1.0.xsd\"><UsernameToken><Username>\(esc(creds.user))</Username><Password Type=\"http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-username-token-profile-1.0#PasswordDigest\">\(digest)</Password><Nonce EncodingType=\"http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-soap-message-security-1.0#Base64Binary\">\(Data(nonce).base64EncodedString())</Nonce><Created xmlns=\"http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-wssecurity-utility-1.0.xsd\">\(created)</Created></UsernameToken></Security></s:Header>"
    }

    /// One ONVIF request. Returns the HTTP status and the answer; status 0 means the device did not answer.
    func call(_ url: URL, _ body: String, auth: Bool = true) -> (status: Int, xml: String) {
        guard let port = UInt16(exactly: url.port ?? 80) else { return (0, "") }
        let path = url.path.isEmpty ? "/" : url.path
        let env = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><s:Envelope xmlns:s=\"http://www.w3.org/2003/05/soap-envelope\" xmlns:tt=\"http://www.onvif.org/ver10/schema\">\(auth ? security() : "")<s:Body>\(body)</s:Body></s:Envelope>"
        var silent = 0
        var attempt = 0
        while attempt < 2 {
            var head = "POST \(path) HTTP/1.1\r\nHost: \(ipString(ip)):\(port)\r\nContent-Type: application/soap+xml; charset=utf-8\r\nContent-Length: \(env.utf8.count)\r\nConnection: close\r\n"
            if auth, httpAuth != nil { head += "Authorization: " + httpAuth!.header(method: "POST", uri: path, creds) + "\r\n" }
            let raw = exchange(ip, port, [Data((head + "\r\n" + env).utf8)], timeout: 4, whole: true).first ?? Data()
            let text = String(decoding: raw, as: UTF8.self)
            // older cameras sometimes drop a request when several arrive close together: ask once more before giving up
            guard text.hasPrefix("HTTP/") else { silent += 1; if silent > 2 { return (0, "") }; usleep(silent == 1 ? 500_000 : 1_500_000); continue }
            let status = Int(text.split(separator: " ").dropFirst().first ?? "") ?? 0
            let parts = text.components(separatedBy: "\r\n\r\n")
            var xml = parts.dropFirst().joined(separator: "\r\n\r\n")
            // "Transfer-Encoding: chunked": the chunk sizes are not part of the XML
            if headerValues("Transfer-Encoding", parts[0]).contains(where: { $0.lowercased().contains("chunked") }), let sep = raw.range(of: Data("\r\n\r\n".utf8)) {
                xml = String(decoding: unchunk(raw[sep.upperBound...]).data, as: UTF8.self)
            }
            // some cameras want the web-style login as well as (or instead of) the ONVIF one
            if status == 401, attempt == 0, auth, let ch = AuthChallenge(headerValues("WWW-Authenticate", parts[0]), allowPlain: creds.allowPlain) { httpAuth = ch; attempt += 1; continue }
            // an answer cut off part-way (the same older cameras do this under load) is asked for once more
            if status == 200, !xml.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("Envelope>"), silent < 2 { silent += 1; usleep(silent == 1 ? 500_000 : 1_500_000); continue }
            return (status, xml)
        }
        return (401, "")
    }

    private func refused(_ r: (status: Int, xml: String)) -> Bool {
        if r.status == 401 { return true }
        let l = r.xml.lowercased()
        return l.contains("notauthorized") || l.contains("failedauthentication") || l.contains("not authorized") || l.contains("authority failure")
    }

    /// Logs in and lists every video stream the device offers.
    public func details() -> LoginOutcome {
        // the camera's clock, asked without a login
        let t = call(device, "<GetSystemDateAndTime xmlns=\"http://www.onvif.org/ver10/device/wsdl\"/>", auth: false)
        guard t.status != 0 else { return .unreachable }
        if let utc = blocks("UTCDateTime", t.xml).first?.body {
            func n(_ k: String) -> Int? { tag(k, utc).flatMap { Int($0) } }
            var c = DateComponents()
            c.timeZone = TimeZone(identifier: "UTC")
            c.year = n("Year"); c.month = n("Month"); c.day = n("Day"); c.hour = n("Hour"); c.minute = n("Minute"); c.second = n("Second")
            if let d = Calendar(identifier: .gregorian).date(from: c) { clockOffset = d.timeIntervalSinceNow }
        }
        let info = call(device, "<GetDeviceInformation xmlns=\"http://www.onvif.org/ver10/device/wsdl\"/>")
        if refused(info) { return .wrongPassword }
        var out = CameraDetails(manufacturer: tag("Manufacturer", info.xml), model: tag("Model", info.xml), firmware: tag("FirmwareVersion", info.xml),
                                serial: tag("SerialNumber", info.xml), channels: [], ptzService: nil, via: "ONVIF")
        // where the media service lives; the address a camera reports can be wrong behind a router, so only its port and path are kept
        let caps = call(device, "<GetCapabilities xmlns=\"http://www.onvif.org/ver10/device/wsdl\"><Category>All</Category></GetCapabilities>")
        if refused(caps) { return .wrongPassword }
        var media = device
        if let m = blocks("Media", caps.xml).first.flatMap({ tag("XAddr", $0.body) }), let u = URL(string: m),
           var c = URLComponents(url: device, resolvingAgainstBaseURL: false) {
            c.port = u.port ?? device.port; c.path = u.path
            if let fixed = c.url { media = fixed }
        }
        let profs = call(media, "<GetProfiles xmlns=\"http://www.onvif.org/ver10/media/wsdl\"/>")
        if refused(profs) { return .wrongPassword }
        if ProcessInfo.processInfo.environment["CAMDWELL_DEBUG"] != nil {
            let all = blocks("Profiles", profs.xml)
            FileHandle.standardError.write(Data("profiles: \(all.count) [\(all.compactMap { attr("token", $0.attrs) }.joined(separator: ", "))] xml \(profs.xml.count) bytes\n".utf8))
        }
        var streams = [StreamInfo]()
        var ptzBySource = [String: String]()
        for p in blocks("Profiles", profs.xml) {
            guard let token = attr("token", p.attrs) else { continue }
            if !blocks("PTZConfiguration", p.body).isEmpty {
                let src = blocks("VideoSourceConfiguration", p.body).first.flatMap { tag("SourceToken", $0.body) } ?? "0"
                if ptzBySource[src] == nil { ptzBySource[src] = token }
            }
            let enc = blocks("VideoEncoderConfiguration", p.body).first?.body ?? ""
            guard !enc.isEmpty else { continue }                    // a profile with no video in it
            let res = blocks("Resolution", enc).first?.body ?? ""
            let source = blocks("VideoSourceConfiguration", p.body).first.flatMap { tag("SourceToken", $0.body) } ?? "0"
            let uri = call(media, "<GetStreamUri xmlns=\"http://www.onvif.org/ver10/media/wsdl\"><StreamSetup><tt:Stream>RTP-Unicast</tt:Stream><tt:Transport><tt:Protocol>RTSP</tt:Protocol></tt:Transport></StreamSetup><ProfileToken>\(token)</ProfileToken></GetStreamUri>")
            guard var u = tag("Uri", uri.xml), u.lowercased().hasPrefix("rtsp") else { continue }
            // again, trust our own address for the device over the one it reports
            if var c = URLComponents(string: u) { c.host = ipString(ip); c.user = nil; c.password = nil; u = c.string ?? u }
            streams.append(StreamInfo(name: tag("Name", p.body) ?? token, codec: (tag("Encoding", enc) ?? "?").uppercased(),
                                      width: tag("Width", res).flatMap { Int($0) } ?? 0, height: tag("Height", res).flatMap { Int($0) } ?? 0,
                                      fps: tag("FrameRateLimit", enc).flatMap { Int($0) }, url: u, source: source))
        }
        guard !streams.isEmpty else {
            return .noVideo(profs.status == 200 ? "The device answered ONVIF but listed no video streams." : "The device does not answer ONVIF stream requests (HTTP \(profs.status)).")
        }
        out.channels = OnvifClient.group(streams)
        var ptzAddr = blocks("PTZ", caps.xml).first.flatMap { tag("XAddr", $0.body) }
        if !ptzBySource.isEmpty, ptzAddr == nil {
            // the profiles say the camera moves but the first answer did not say where to send moves: ask again
            let again = call(device, "<GetCapabilities xmlns=\"http://www.onvif.org/ver10/device/wsdl\"><Category>PTZ</Category></GetCapabilities>")
            ptzAddr = blocks("PTZ", again.xml).first.flatMap { tag("XAddr", $0.body) }
        }
        if !ptzBySource.isEmpty, let x = ptzAddr, let u = URL(string: x),
           var c = URLComponents(url: device, resolvingAgainstBaseURL: false) {
            c.port = u.port ?? device.port; c.path = u.path
            out.ptzService = c.string
            for i in out.channels.indices { out.channels[i].ptzProfile = ptzBySource[out.channels[i].source] }
        }
        return .ok(out)
    }

    // MARK: turning and zooming

    public struct Preset: Codable, Equatable, Identifiable { public var id: String; public var name: String }

    /// Starts the camera moving and keeps it moving until `stop`, or, when `timeout` (seconds) is given, until that long has
    /// passed: a caller that is sent away without a stop then leaves the camera turning for a few seconds, not for ever.
    /// Each value is a speed from -1 to 1.
    @discardableResult public func move(service: URL, profile: String, pan: Double, tilt: Double, zoom: Double, timeout: Double? = nil) -> Bool {
        prepareClock()
        let limit = timeout.map { "<Timeout>PT\(max(1, Int($0.rounded())))S</Timeout>" } ?? ""
        let r = call(service, "<ContinuousMove xmlns=\"http://www.onvif.org/ver20/ptz/wsdl\"><ProfileToken>\(xmlText(profile))</ProfileToken><Velocity><tt:PanTilt x=\"\(pan)\" y=\"\(tilt)\"/><tt:Zoom x=\"\(zoom)\"/></Velocity>\(limit)</ContinuousMove>")
        return r.status == 200 && !r.xml.contains("Fault")
    }

    @discardableResult public func stop(service: URL, profile: String) -> Bool {
        prepareClock()
        let r = call(service, "<Stop xmlns=\"http://www.onvif.org/ver20/ptz/wsdl\"><ProfileToken>\(xmlText(profile))</ProfileToken><PanTilt>true</PanTilt><Zoom>true</Zoom></Stop>")
        return r.status == 200 && !r.xml.contains("Fault")
    }

    /// The views saved in the camera.
    public func presets(service: URL, profile: String) -> [Preset] {
        prepareClock()
        let r = call(service, "<GetPresets xmlns=\"http://www.onvif.org/ver20/ptz/wsdl\"><ProfileToken>\(xmlText(profile))</ProfileToken></GetPresets>")
        if ProcessInfo.processInfo.environment["CAMDWELL_DEBUG"] != nil {
            let body = r.xml.range(of: "GetPresetsResponse").map { String(r.xml[$0.lowerBound...].prefix(700)) } ?? String(r.xml.prefix(300))
            FileHandle.standardError.write(Data(("presets xml: " + body + "\n").utf8))
        }
        // (preset, whether the camera gave it a name)
        var slots: [(preset: Preset, named: Bool)] = blocks("Preset", r.xml).compactMap { b in
            // some firmware lists its views with no identifier at all: those cannot be asked for
            guard let t = attr("token", b.attrs), !t.isEmpty else { return nil }
            let name = tag("Name", b.body)
            return (Preset(id: t, name: name ?? "View \(t)"), name != nil)
        }
        // other firmware lists every slot it has (255 of them, "Preset001"...) whether or not a view was saved in it
        // (Hikvision lists 300, most of them as empty elements with no name at all). The ones somebody named are kept,
        // with the first few "Preset N" ones; slots with no name are unused and are left out before the list is cut.
        func unnamed(_ p: Preset) -> Bool { p.name.range(of: "^Preset ?\\d+$", options: .regularExpression) != nil }
        if slots.count > 32 {
            slots = slots.filter { $0.named }
            let named = slots.filter { !unnamed($0.preset) }.count
            var spare = max(3, 16 - named)
            slots = slots.filter { s in
                if !unnamed(s.preset) { return true }
                spare -= 1
                return spare >= 0
            }
            if slots.count > 40 { slots = Array(slots.prefix(40)) }
        }
        let list = slots.map { $0.preset }
        return list
    }

    @discardableResult public func goto(service: URL, profile: String, preset: String) -> Bool {
        prepareClock()
        let r = call(service, "<GotoPreset xmlns=\"http://www.onvif.org/ver20/ptz/wsdl\"><ProfileToken>\(xmlText(profile))</ProfileToken><PresetToken>\(xmlText(preset))</PresetToken></GotoPreset>")
        return r.status == 200 && !r.xml.contains("Fault")
    }

    private var clockKnown = false
    /// Reads the camera's clock once, so that logins carry its time (see `clockOffset`).
    private func prepareClock() {
        guard !clockKnown else { return }
        clockKnown = true
        let t = call(device, "<GetSystemDateAndTime xmlns=\"http://www.onvif.org/ver10/device/wsdl\"/>", auth: false)
        if let utc = blocks("UTCDateTime", t.xml).first?.body {
            func n(_ k: String) -> Int? { tag(k, utc).flatMap { Int($0) } }
            var c = DateComponents()
            c.timeZone = TimeZone(identifier: "UTC")
            c.year = n("Year"); c.month = n("Month"); c.day = n("Day"); c.hour = n("Hour"); c.minute = n("Minute"); c.second = n("Second")
            if let d = Calendar(identifier: .gregorian).date(from: c) { clockOffset = d.timeIntervalSinceNow }
        }
    }

    /// Streams sorted into picture sources, each with a main and a light stream picked.
    static func group(_ streams: [StreamInfo]) -> [Channel] {
        var order = [String](), by = [String: [StreamInfo]]()
        for s in streams { if by[s.source] == nil { order.append(s.source) }; by[s.source, default: []].append(s) }
        return order.map { src in
            let all = by[src]!
            let video = all.filter { $0.codec != "JPEG" && $0.codec != "MJPEG" }
            let pool = video.isEmpty ? all : video
            let main = pool.max { $0.width * $0.height < $1.width * $1.height }!
            // the light stream: the smallest that still reads well as a wall tile (640 wide), else the smallest there is
            let others = pool.filter { $0 != main }
            let lighter = others.filter { $0.width >= 640 }.min { $0.width * $0.height < $1.width * $1.height }
                ?? others.max { $0.width * $0.height < $1.width * $1.height }
            return Channel(source: src, main: main, sub: lighter ?? main, all: all, ptzProfile: nil)
        }
    }
}


/// What asking a camera about turn and zoom came to.
public enum PTZProbe {
    case found(device: String, service: String, profile: String)
    case refused
    case cannotMove(String)
    case unreachable

    /// Asks the camera at `address` (optionally with ":port") once per likely ONVIF port whether it accepts the login
    /// and can turn. A refused login ends the asking at once: cameras lock an account after a few wrong passwords.
    public static func ask(address: String, user: String, password: String) -> PTZProbe {
        let parts = address.trimmingCharacters(in: .whitespaces).split(separator: ":").map(String.init)
        guard let host = parts.first, ipValue(host) != nil else { return .unreachable }
        let port = parts.count > 1 ? Int(parts[1]) : nil
        let cr = Credentials(user: user, password: password)
        for p in (port.map { [$0] } ?? [80, 8000, 2020, 8899, 8080, 5000]) {
            let device = "http://\(host):\(p)/onvif/device_service"
            guard let c = OnvifClient(ip: host, onvif: device, cr) else { continue }
            switch c.details() {
            case .wrongPassword: return .refused
            case .unreachable: continue
            case .noVideo(let why): return .cannotMove(why)
            case .ok(let det):
                guard let service = det.ptzService, let profile = det.channels.compactMap({ $0.ptzProfile }).first else {
                    return .cannotMove("That camera answered, but says it cannot turn or zoom.")
                }
                return .found(device: device, service: service, profile: profile)
            }
        }
        return .unreachable
    }
}

/// A name or token as it may stand between two XML tags: what a camera or a person supplied cannot become a tag of its own.
func xmlText(_ s: String) -> String {
    s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
}
