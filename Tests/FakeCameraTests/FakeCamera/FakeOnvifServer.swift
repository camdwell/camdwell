import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// A minimal ONVIF device on 127.0.0.1: the calls CamKit makes (GetSystemDateAndTime, GetDeviceInformation,
/// GetCapabilities, GetServices, GetProfiles, GetStreamUri, GetPresets, ContinuousMove, Stop, GotoPreset), with the
/// login check, namespaces and oddities a brand profile describes. The XML is built from the profile's values in
/// the shape the cited captures show; it is not a byte-for-byte replay of any one capture.
final class FakeOnvifServer {
    struct Stats {
        var calls = [String]()                  // operation names in order
        var failedLogins = 0                    // what the camera's lock-out counter would see
        var wrongPath = [String]()
        var moves = 0, stops = 0
        var gotos = [String]()
    }

    let b: OnvifBehaviour
    let user: String, password: String
    let rtspPort: UInt16
    private var listener: FakeListener!
    private let lock = NSLock()
    private var nonces = Set<String>()
    private var _stats = Stats()

    var port: UInt16 { listener.port }
    var stats: Stats { lock.lock(); defer { lock.unlock() }; return _stats }
    var connections: Int { listener.accepted }
    var deviceURL: String { "http://127.0.0.1:\(port)\(b.devicePath)" }
    private func note(_ f: (inout Stats) -> Void) { lock.lock(); f(&_stats); lock.unlock() }

    init(_ behaviour: OnvifBehaviour, user: String, password: String, rtspPort: UInt16) {
        b = behaviour; self.user = user; self.password = password; self.rtspPort = rtspPort
        listener = FakeListener { [weak self] c in self?.serve(c) }
        precondition(listener != nil, "could not listen on loopback")
    }

    func stop() { listener.stop() }
    deinit { stop() }

    private var e: String { b.envelopePrefix }

    private func xaddr(_ path: String) -> String {
        b.xaddrHasPort ? "http://\(b.reportedHost):\(port)\(path)" : "http://\(b.reportedHost)\(path)"
    }

    private func envelope(_ body: String) -> String {
        b.xmlDeclaration + "<\(e):Envelope xmlns:\(e)=\"http://www.w3.org/2003/05/soap-envelope\" xmlns:tds=\"http://www.onvif.org/ver10/device/wsdl\" "
            + "xmlns:trt=\"http://www.onvif.org/ver10/media/wsdl\" xmlns:tptz=\"http://www.onvif.org/ver20/ptz/wsdl\" xmlns:tt=\"http://www.onvif.org/ver10/schema\" "
            + "xmlns:ter=\"http://www.onvif.org/ver10/error\" xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\"><\(e):Header/><\(e):Body>\(body)</\(e):Body></\(e):Envelope>"
    }

    private func fault(_ code: String, _ subcode: String, _ reason: String) -> String {
        envelope("<\(e):Fault><\(e):Code><\(e):Value>\(e):\(code)</\(e):Value><\(e):Subcode><\(e):Value>\(subcode)</\(e):Value></\(e):Subcode></\(e):Code>"
                 + "<\(e):Reason><\(e):Text xml:lang=\"en\">\(reason)</\(e):Text></\(e):Reason></\(e):Fault>")
    }

    private func send(_ conn: FakeConn, _ status: String, _ body: String, type: String = "application/soap+xml; charset=utf-8", extra: [String] = []) {
        var head = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\n"
        for h in extra { head += h + "\r\n" }
        if b.chunked {
            // the body in two chunks, split in the middle of the XML, as an HTTP/1.1 server may send it
            let bytes = Array(body.utf8), mid = bytes.count / 2
            var out = Data((head + "Transfer-Encoding: chunked\r\nConnection: close\r\n\r\n").utf8)
            for part in [bytes[..<mid], bytes[mid...]] {
                out.append(Data((String(part.count, radix: 16) + "\r\n").utf8)); out.append(contentsOf: part); out.append(Data("\r\n".utf8))
            }
            out.append(Data("0\r\n\r\n".utf8))
            conn.write(out)
        } else {
            conn.write(head + "Connection: close\r\nContent-Length: \(body.utf8.count)\r\n\r\n" + body)
        }
    }

    /// The WS-Security UsernameToken of a request: nil when there is none, else whether it is right.
    private func tokenVerdict(_ xml: String) -> AuthVerdict {
        guard xml.contains("UsernameToken") else { return .none }
        guard let u = firstGroup("<(?:\\w+:)?Username\\b[^>]*>([^<]*)<", xml), let digest = firstGroup("<(?:\\w+:)?Password[^>]*>([^<]*)<", xml),
              let nonce64 = firstGroup("<(?:\\w+:)?Nonce[^>]*>([^<]*)<", xml), let created = firstGroup("<(?:\\w+:)?Created[^>]*>([^<]*)<", xml),
              let nonce = Data(base64Encoded: nonce64) else { return .wrong }
        var d = nonce; d.append(Data(created.utf8)); d.append(Data(password.utf8))
        guard u == user, Data(Insecure.SHA1.hash(data: d)).base64EncodedString() == digest else { return .wrong }
        if let maxAge = b.maxTokenAge {
            // the stamp must be close to the camera's own clock, which may be hours from the real time
            guard let t = ISO8601DateFormatter().date(from: created) else { return .wrong }
            if abs(t.timeIntervalSince(Date().addingTimeInterval(b.clockSkew))) > maxAge { return .wrong }
        }
        return .ok
    }

    private func serve(_ conn: FakeConn) {
        guard let (head, bodyData) = conn.readMessage(timeout: 10) else { return }
        let xml = String(decoding: bodyData, as: UTF8.self)
        let first = head.components(separatedBy: "\r\n")[0].split(separator: " ").map(String.init)
        guard first.count >= 2 else { return }
        let path = first[1]
        guard first[0] == "POST" else { send(conn, "404 Not Found", "<html><body>Not Found</body></html>", type: "text/html"); return }
        let ops = ["GetSystemDateAndTime", "GetDeviceInformation", "GetCapabilities", "GetServices", "GetProfiles", "GetStreamUri",
                   "GetPresets", "ContinuousMove", "GotoPreset", "Stop"]
        let bodyPart = xml.range(of: "Body", options: .caseInsensitive).map { String(xml[$0.upperBound...]) } ?? xml
        guard let op = ops.first(where: { firstGroup("<(?:\\w+:)?(" + $0 + ")[\\s/>]", bodyPart) != nil }) else {
            send(conn, "400 Bad Request", fault("Receiver", "ter:ActionNotSupported", "Optional Action Not Implemented")); return
        }
        note { $0.calls.append(op) }
        let service: String? = ["GetProfiles", "GetStreamUri"].contains(op) ? b.mediaPath
            : ["GetPresets", "ContinuousMove", "GotoPreset", "Stop"].contains(op) ? b.ptzPath : b.devicePath
        guard let service, path == service else {
            note { $0.wrongPath.append("\(op) at \(path)") }
            send(conn, "404 Not Found", "<html><body>Not Found</body></html>", type: "text/html"); return
        }

        // login
        let open = op == "GetSystemDateAndTime" || (op == "GetDeviceInformation" && b.deviceInfoOpen)
        if !open {
            lock.lock(); let known = nonces; lock.unlock()
            let http = checkAuthorization(headerValue("Authorization", head), method: "POST", user: user, password: password,
                                          allowBasic: false, allowMD5: true, allowSHA256: false, nonces: known)
            let token = tokenVerdict(xml)
            var ok = false, challenge = false
            switch b.auth {
            case .wsUsernameToken:
                ok = token == .ok
                if !ok, token == .wrong { note { $0.failedLogins += 1 } }
            case .httpDigest:
                ok = http == .ok; challenge = !ok
                if http == .wrong { note { $0.failedLogins += 1 } }
            case .either:
                ok = http == .ok || (http == .none && token == .ok); challenge = !ok
                // a wrong token with no web login beside it is answered with the web challenge, not counted as a failure
                if http == .wrong { note { $0.failedLogins += 1 } }
            }
            if !ok {
                if challenge {
                    let nonce = randomToken(16)
                    lock.lock(); nonces.insert(nonce); lock.unlock()
                    send(conn, "401 Unauthorized", "<head> <title>Unauthorized</title> <body> <h2>Access Error: 401 -- Unauthorized</h2> </body> </head>",
                         type: "text/html", extra: ["WWW-Authenticate: Digest realm=\"\(b.model)\", qop=\"auth\", nonce=\"\(nonce)\", opaque=\"\", stale=\"false\""])
                } else if case .soapFault(let status, let sub, let reason) = b.failure {
                    send(conn, "\(status) \(status == 400 ? "Bad Request" : status == 401 ? "Unauthorized" : "Internal Server Error")", fault("Sender", sub, reason))
                } else {
                    send(conn, "401 Unauthorized", "<head> <title>Unauthorized</title> </head>", type: "text/html")
                }
                if b.keepOpen { _ = conn.read(timeout: 8) }
                return
            }
        }

        let x = b.xsiTypes
        var out = ""
        switch op {
        case "GetSystemDateAndTime":
            let now = Date().addingTimeInterval(b.clockSkew)
            var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
            let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: now)
            let dt = "<tt:Time><tt:Hour>\(c.hour!)</tt:Hour><tt:Minute>\(c.minute!)</tt:Minute><tt:Second>\(c.second!)</tt:Second></tt:Time>"
                + "<tt:Date><tt:Year>\(c.year!)</tt:Year><tt:Month>\(c.month!)</tt:Month><tt:Day>\(c.day!)</tt:Day></tt:Date>"
            out = "<tds:GetSystemDateAndTimeResponse><tds:SystemDateAndTime\(x ? " xsi:type=\"tt:SystemDateTime\"" : "")><tt:DateTimeType>Manual</tt:DateTimeType>"
                + "<tt:DaylightSavings>false</tt:DaylightSavings><tt:TimeZone><tt:TZ>CST-8:00:00</tt:TZ></tt:TimeZone><tt:UTCDateTime>\(dt)</tt:UTCDateTime>"
                + (b.omitLocalTime ? "" : "<tt:LocalDateTime>\(dt)</tt:LocalDateTime>") + "</tds:SystemDateAndTime></tds:GetSystemDateAndTimeResponse>"
        case "GetDeviceInformation":
            out = "<tds:GetDeviceInformationResponse><tds:Manufacturer>\(b.manufacturer)</tds:Manufacturer><tds:Model>\(b.model)</tds:Model>"
                + "<tds:FirmwareVersion>\(b.firmware)</tds:FirmwareVersion><tds:SerialNumber>\(b.serial)</tds:SerialNumber><tds:HardwareId>88</tds:HardwareId></tds:GetDeviceInformationResponse>"
        case "GetCapabilities":
            let wantsPTZOnly = xml.contains(">PTZ<")
            var caps = ""
            if !wantsPTZOnly {
                caps += "<tt:Analytics><tt:XAddr>\(xaddr("/onvif/Analytics"))</tt:XAddr><tt:RuleSupport>true</tt:RuleSupport><tt:AnalyticsModuleSupport>true</tt:AnalyticsModuleSupport></tt:Analytics>"
                    + "<tt:Device><tt:XAddr>\(xaddr(b.devicePath))</tt:XAddr><tt:System><tt:DiscoveryResolve>false</tt:DiscoveryResolve></tt:System></tt:Device>"
                    + "<tt:Events><tt:XAddr>\(xaddr("/onvif/Events"))</tt:XAddr><tt:WSSubscriptionPolicySupport>true</tt:WSSubscriptionPolicySupport></tt:Events>"
                    + "<tt:Imaging><tt:XAddr>\(xaddr("/onvif/Imaging"))</tt:XAddr></tt:Imaging>"
                    + "<tt:Media><tt:XAddr>\(xaddr(b.mediaPath))</tt:XAddr><tt:StreamingCapabilities><tt:RTPMulticast>true</tt:RTPMulticast><tt:RTP_TCP>true</tt:RTP_TCP><tt:RTP_RTSP_TCP>true</tt:RTP_RTSP_TCP></tt:StreamingCapabilities></tt:Media>"
            }
            if let p = b.ptzPath { caps += "<tt:PTZ><tt:XAddr>\(xaddr(p))</tt:XAddr></tt:PTZ>" }
            out = "<tds:GetCapabilitiesResponse><tds:Capabilities>\(caps)</tds:Capabilities></tds:GetCapabilitiesResponse>"
        case "GetServices":
            var s = "<tds:Service><tds:Namespace>http://www.onvif.org/ver10/device/wsdl</tds:Namespace><tds:XAddr>\(xaddr(b.devicePath))</tds:XAddr></tds:Service>"
                + "<tds:Service><tds:Namespace>http://www.onvif.org/ver10/media/wsdl</tds:Namespace><tds:XAddr>\(xaddr(b.mediaPath))</tds:XAddr></tds:Service>"
            if let p = b.ptzPath { s += "<tds:Service><tds:Namespace>http://www.onvif.org/ver20/ptz/wsdl</tds:Namespace><tds:XAddr>\(xaddr(p))</tds:XAddr></tds:Service>" }
            out = "<tds:GetServicesResponse>\(s)</tds:GetServicesResponse>"
        case "GetProfiles":
            for s in b.streams {
                out += "<trt:Profiles\(x ? " xsi:type=\"tt:Profile\"" : "") fixed=\"true\" token=\"\(s.token)\"><tt:Name>\(s.name)</tt:Name>"
                    + "<tt:VideoSourceConfiguration token=\"vsc_\(s.sourceToken)\"><tt:Name>VideoSourceConfig</tt:Name><tt:UseCount>\(b.streams.count)</tt:UseCount>"
                    + "<tt:SourceToken>\(s.sourceToken)</tt:SourceToken>"
                    + (x ? "<Bounds xmlns=\"http://www.onvif.org/ver10/schema\" height=\"\(s.height)\" width=\"\(s.width)\" y=\"1\" x=\"1\" xsi:type=\"tt:IntRectangle\"></Bounds>"
                         : "<tt:Bounds x=\"0\" y=\"0\" width=\"\(s.width)\" height=\"\(s.height)\"/>")
                    + "</tt:VideoSourceConfiguration>"
                if let a = s.audioEncoding {
                    out += "<tt:AudioSourceConfiguration token=\"AudioSourceConfigToken\"><tt:Name>AudioSourceConfig</tt:Name><tt:UseCount>\(b.streams.count)</tt:UseCount>"
                        + "<tt:SourceToken>AudioSourceChannel1</tt:SourceToken></tt:AudioSourceConfiguration>"
                }
                out += "<tt:VideoEncoderConfiguration token=\"vec_\(s.token)\"><tt:Name>VideoEncoder_\(s.token)</tt:Name><tt:UseCount>1</tt:UseCount>"
                    + "<tt:Encoding>\(s.reportedEncoding)</tt:Encoding><tt:Resolution><tt:Width>\(s.width)</tt:Width><tt:Height>\(s.height)</tt:Height></tt:Resolution>"
                    + "<tt:Quality>4.000000</tt:Quality><tt:RateControl><tt:FrameRateLimit>\(s.fps)</tt:FrameRateLimit><tt:EncodingInterval>1</tt:EncodingInterval>"
                    + "<tt:BitrateLimit>4096</tt:BitrateLimit></tt:RateControl><tt:H264><tt:GovLength>50</tt:GovLength><tt:H264Profile>Main</tt:H264Profile></tt:H264>"
                    + "<tt:Multicast><tt:Address><tt:Type>IPv4</tt:Type><tt:IPv4Address>0.0.0.0</tt:IPv4Address></tt:Address><tt:Port>8860</tt:Port><tt:TTL>128</tt:TTL>"
                    + "<tt:AutoStart>false</tt:AutoStart></tt:Multicast><tt:SessionTimeout>PT5S</tt:SessionTimeout></tt:VideoEncoderConfiguration>"
                if let a = s.audioEncoding {
                    out += "<tt:AudioEncoderConfiguration token=\"MainAudioEncoderToken\"><tt:Name>AudioEncoderConfig</tt:Name><tt:UseCount>\(b.streams.count)</tt:UseCount>"
                        + "<tt:Encoding>\(a)</tt:Encoding><tt:Bitrate>64</tt:Bitrate><tt:SampleRate>8</tt:SampleRate></tt:AudioEncoderConfiguration>"
                }
                if s.ptz {
                    out += "<tt:PTZConfiguration token=\"PTZToken\"><tt:Name>PTZ</tt:Name><tt:UseCount>\(b.streams.count)</tt:UseCount><tt:NodeToken>PTZNODETOKEN</tt:NodeToken>"
                        + "<tt:DefaultContinuousPanTiltVelocitySpace>http://www.onvif.org/ver10/tptz/PanTiltSpaces/VelocityGenericSpace</tt:DefaultContinuousPanTiltVelocitySpace>"
                        + "<tt:DefaultPTZTimeout>PT300S</tt:DefaultPTZTimeout></tt:PTZConfiguration>"
                }
                out += "</trt:Profiles>"
            }
            out = "<trt:GetProfilesResponse>\(out)</trt:GetProfilesResponse>"
        case "GetStreamUri":
            let token = firstGroup("<(?:\\w+:)?ProfileToken[^>]*>([^<]*)<", xml) ?? ""
            guard let s = b.streams.first(where: { $0.token == token }) else {
                send(conn, "400 Bad Request", fault("Sender", "ter:NoProfile", "Profile Not Exist")); return
            }
            let uri = s.uri.replacingOccurrences(of: "{host}", with: b.reportedHost).replacingOccurrences(of: "{port}", with: "\(rtspPort)")
                .replacingOccurrences(of: "&", with: "&amp;")
            out = "<trt:GetStreamUriResponse><trt:MediaUri><tt:Uri>\(uri)</tt:Uri><tt:InvalidAfterConnect>false</tt:InvalidAfterConnect>"
                + "<tt:InvalidAfterReboot>false</tt:InvalidAfterReboot><tt:Timeout>PT60S</tt:Timeout></trt:MediaUri></trt:GetStreamUriResponse>"
        case "GetPresets":
            for p in b.presets {
                out += "<tptz:Preset token=\"\(p.token)\">" + (p.name.map { "<tt:Name>\($0)</tt:Name>" } ?? "") + "</tptz:Preset>"
            }
            out = "<tptz:GetPresetsResponse>\(out)</tptz:GetPresetsResponse>"
        case "ContinuousMove":
            note { $0.moves += 1 }
            out = "<tptz:ContinuousMoveResponse/>"
        case "Stop":
            note { $0.stops += 1 }
            out = "<tptz:StopResponse/>"
        case "GotoPreset":
            note { $0.gotos.append(firstGroup("<(?:\\w+:)?PresetToken[^>]*>([^<]*)<", xml) ?? "") }
            out = "<tptz:GotoPresetResponse/>"
        default: break
        }
        send(conn, "200 OK", envelope(out))
        // a camera that ignores "Connection: close" leaves the socket open until the client gives up
        if b.keepOpen { _ = conn.read(timeout: 8) }
    }
}
