import Foundation

/// A minimal RTSP camera on 127.0.0.1: OPTIONS, DESCRIBE (with the login a profile asks for), SETUP over
/// interleaved TCP, PLAY, keep-alives, TEARDOWN, and a few seconds of real RTP. It is strict where a camera's
/// leniency is not documented: a SETUP must name the track exactly as the SDP and Content-Base define it.
final class FakeRTSPServer {
    struct Stats {
        var requests = [String]()               // "METHOD uri"
        var loginAttempts = 0                   // requests that carried a login
        var failedLogins = 0                    // ... and were wrong: what a camera's lock-out counter sees
        var schemesUsed = Set<String>()         // "basic", "md5", "sha-256"
        var setups = [String]()
        var plays = 0
        var playURIsExact = true                // PLAY named the stream as DESCRIBE, Content-Base or the session control did
        var keepalives = 0
        var unexpected = [String]()
        var viewersNow = 0
        var rtpPacketsSent = 0
    }

    let behaviour: RTSPBehaviour
    let user: String, password: String
    private var listener: FakeListener!
    private let lock = NSLock()
    private var nonces = Set<String>()
    private var staleDone = false
    private var _stats = Stats()
    private var stopped = false
    /// How long video is sent after PLAY before the server stops by itself.
    var streamSeconds = 20.0
    /// Frames sent before the connection is dropped without a word (hostile-input tests). nil = never.
    var dropAfterFrames: Int?
    var silenceAfterFrames: Int?
    var omitVideoFrame: Int?
    /// An RTP packet with a number of its own and nothing in it before every picture, as some cameras send to keep a path open.
    var emptyPackets = false
    var initialSequence: UInt16?
    var privateTrailer = false
    /// Every so many frames the camera names another picture rate in its settings, and later the first one again, as some
    /// do in poor light: the picture's size and kind stay what they were. nil = never.
    var alterRateEvery: Int?

    var port: UInt16 { listener.port }
    var stats: Stats { lock.lock(); defer { lock.unlock() }; return _stats }
    var connections: Int { listener.accepted }
    private func note(_ f: (inout Stats) -> Void) { lock.lock(); f(&_stats); lock.unlock() }

    init(_ b: RTSPBehaviour, user: String, password: String) {
        behaviour = b; self.user = user; self.password = password
        listener = FakeListener { [weak self] c in self?.serve(c) }
        precondition(listener != nil, "could not listen on loopback")
    }

    func stop() { lock.lock(); stopped = true; lock.unlock(); listener.stop() }
    deinit { stop() }

    func fill(_ t: String, clip: FakeClip? = nil, url: String = "", session: String = "") -> String {
        var s = t.replacingOccurrences(of: "{host}", with: "127.0.0.1").replacingOccurrences(of: "{port}", with: "\(port)")
            .replacingOccurrences(of: "{url}", with: url).replacingOccurrences(of: "{session}", with: session)
            .replacingOccurrences(of: "{realm}", with: behaviour.realm).replacingOccurrences(of: "{date}", with: cameraDate())
        if let c = clip {
            s = s.replacingOccurrences(of: "{sps}", with: c.sps64).replacingOccurrences(of: "{pps}", with: c.pps64).replacingOccurrences(of: "{vps}", with: c.vps64)
            if c.codec == .h264 { s = s.replacingOccurrences(of: "{sprop}", with: c.spropH264) }
        }
        return s
    }

    private func pathOf(_ uri: String) -> String {
        guard let r = uri.range(of: "://") else { return uri }
        let rest = uri[r.upperBound...]
        guard let slash = rest.firstIndex(of: "/") else { return "/" }
        return String(rest[slash...])
    }

    private func stream(for uri: String) -> RTSPBehaviour.Stream? {
        let p = pathOf(uri)
        return behaviour.streams.first { $0.path == p || $0.aliases.contains(p) }
    }

    private func challengeLines(stale: Bool) -> [String] {
        let nonce = randomToken(16)
        lock.lock(); nonces.insert(nonce); lock.unlock()
        return behaviour.challenges.map { line in
            var l = fill(line).replacingOccurrences(of: "{nonce}", with: nonce)
            if stale, l.lowercased().hasPrefix("digest") {
                l = l.replacingOccurrences(of: ",?\\s*stale=\"?\\w+\"?", with: "", options: .regularExpression) + ", stale=TRUE"
            }
            return "WWW-Authenticate: " + l
        }
    }

    private func serve(_ conn: FakeConn) {
        let b = behaviour
        var session = "", stream: RTSPBehaviour.Stream?, describeURL = ""
        var videoChannel: UInt8?, audioChannel: UInt8?
        var playing = false
        var lastRequest = Date()
        let alive = NSLock()
        var open = true
        func isOpen() -> Bool { alive.lock(); defer { alive.unlock() }; return open }
        func hangUp() { alive.lock(); open = false; alive.unlock(); conn.close() }
        defer { if playing { note { $0.viewersNow -= 1 } }; hangUp() }

        func reply(_ cseq: String, _ status: String, _ headers: [String] = [], body: String = "") {
            var s = "RTSP/1.0 \(status)\r\nCSeq: \(cseq)\r\n"
            if let d = b.dateHeader { s += fill(d) + "\r\n" }
            if let sv = b.server { s += "Server: \(sv)\r\n" }
            for h in headers { s += h + "\r\n" }
            if !body.isEmpty { s += "Content-Length: \(body.utf8.count)\r\n" }
            conn.write(s + "\r\n" + body)
        }

        /// True when the request may go ahead. Otherwise the 401 has been sent.
        func allowed(_ method: String, _ head: String, _ cseq: String) -> Bool {
            guard !b.challenges.isEmpty else { return true }
            let h = headerValue("Authorization", head)
            lock.lock(); let known = nonces; lock.unlock()
            let v = checkAuthorization(h, method: method, user: user, password: password, allowBasic: b.accepts.contains(.basic),
                                       allowMD5: b.accepts.contains(.md5), allowSHA256: b.accepts.contains(.sha256), nonces: known)
            if let h {
                let scheme = h.lowercased().hasPrefix("basic") ? "basic" : (digestField("algorithm", h) ?? "MD5").lowercased()
                note { $0.loginAttempts += 1; $0.schemesUsed.insert(scheme) }
            }
            switch v {
            case .ok:
                lock.lock(); let stale = b.staleOnce && !staleDone; if stale { staleDone = true }; lock.unlock()
                if stale { reply(cseq, "401 Unauthorized", challengeLines(stale: true)); return false }
                return true
            case .wrong:
                note { $0.failedLogins += 1 }
                reply(cseq, "401 Unauthorized", challengeLines(stale: false))
                return false
            case .none:
                reply(cseq, "401 Unauthorized", challengeLines(stale: false))
                if b.closesAfterChallenge { hangUp() }
                return false
            }
        }

        while isOpen() {
            let wait = playing ? (b.enforceSessionTimeout ?? 60) : 30
            guard let (head, _) = conn.readMessage(timeout: wait) else { break }
            lastRequest = Date()
            let first = head.components(separatedBy: "\r\n")[0].split(separator: " ").map(String.init)
            guard first.count >= 3, first[2].hasPrefix("RTSP/") else { note { $0.unexpected.append("not RTSP: \(head.prefix(60))") }; break }
            let method = first[0], uri = first[1]
            let cseq = headerValue("CSeq", head) ?? "0"
            note { $0.requests.append("\(method) \(uri)") }
            switch method {
            case "OPTIONS":
                if playing { note { $0.keepalives += 1 } }
                if b.optionsNeedsLogin, !allowed(method, head, cseq) { continue }
                reply(cseq, "200 OK", ["Public: " + b.publicMethods] + (session.isEmpty ? [] : ["Session: \(session)"]))
            case "DESCRIBE":
                guard allowed(method, head, cseq) else { continue }
                guard let st = self.stream(for: uri) else { reply(cseq, "\(b.unknownPathStatus) Not Found"); continue }
                stream = st; describeURL = uri
                let clip = FakeClip.load(st.codec, st.quality)
                let sdp = fill(st.sdp, clip: clip, url: uri).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n")
                var h = ["Content-Type: application/sdp"]
                if let cb = st.contentBase { h.append("Content-Base: " + fill(cb, url: uri)) }
                reply(cseq, "200 OK", h, body: sdp)
            case "SETUP":
                guard allowed(method, head, cseq) else { continue }
                guard let st = stream else { reply(cseq, "455 Method Not Valid in This State"); continue }
                let base = st.contentBase.map { fill($0, url: describeURL) } ?? describeURL
                func resolved(_ control: String) -> String {
                    let c = fill(control, url: describeURL)
                    return c.hasPrefix("rtsp://") ? c : (base.hasSuffix("/") ? base + c : base + "/" + c)
                }
                let transport = headerValue("Transport", head) ?? ""
                guard transport.contains("RTP/AVP/TCP"), let pair = firstGroup("interleaved=(\\d+-\\d+)", transport),
                      let ch = UInt8(pair.split(separator: "-")[0]) else { reply(cseq, "461 Unsupported Transport"); continue }
                if uri == resolved(st.video.control) { videoChannel = ch }
                else if let a = st.audioTrack, uri == resolved(a.control) { audioChannel = ch }
                else {
                    note { $0.unexpected.append("SETUP \(uri) names no track (video is \(resolved(st.video.control)))") }
                    reply(cseq, "404 Not Found"); continue
                }
                if session.isEmpty { session = String(UInt32.random(in: 100_000_000...UInt32.max)) }
                note { $0.setups.append(uri) }
                reply(cseq, "200 OK", [fill(b.sessionHeader, session: session), b.transportReply.replacingOccurrences(of: "{interleaved}", with: pair)])
            case "PLAY":
                guard allowed(method, head, cseq) else { continue }
                guard let st = stream, let vch = videoChannel else { reply(cseq, "455 Method Not Valid in This State"); continue }
                guard (headerValue("Session", head) ?? "").hasPrefix(session), !session.isEmpty else { reply(cseq, "454 Session Not Found"); continue }
                if let max = b.maxViewers, stats.viewersNow >= max {
                    switch b.viewerLimit {
                    case .hangUpAtPlay: hangUp()
                    case .status(let code): reply(cseq, "\(code) Not Enough Bandwidth")
                    }
                    continue
                }
                let base = st.contentBase.map { fill($0, url: describeURL) } ?? describeURL
                let trimmed = base.hasSuffix("/") ? String(base.dropLast()) : base
                let exact = [describeURL, base, trimmed].contains(uri)
                note { $0.plays += 1; $0.viewersNow += 1; if !exact { $0.playURIsExact = false } }
                if b.rtcpBeforePlayReply {
                    // an RTCP sender report (28 bytes) on the control channel, ahead of the PLAY answer
                    var sr = [UInt8](repeating: 0, count: 28); sr[0] = 0x80; sr[1] = 200; sr[3] = 6
                    conn.write(interleaved(vch + 1, Data(sr)))
                }
                reply(cseq, "200 OK", ["Session: \(session)"] + b.playHeaders.map { fill($0, url: describeURL) })
                guard !playing else { continue }
                playing = true
                let aCh = audioChannel
                Thread.detachNewThread { [weak self] in
                    guard let me = self else { return }
                    me.send(st, conn, video: vch, audio: aCh, isOpen: isOpen, hangUp: hangUp, lastRequest: { lastRequest })
                }
            case "GET_PARAMETER", "SET_PARAMETER":
                if playing { note { $0.keepalives += 1 } }
                reply(cseq, "200 OK", session.isEmpty ? [] : ["Session: \(session)"])
            case "TEARDOWN":
                reply(cseq, "200 OK"); return
            default:
                reply(cseq, "405 Method Not Allowed")
            }
        }
    }

    private func send(_ st: RTSPBehaviour.Stream, _ conn: FakeConn, video: UInt8, audio: UInt8?, isOpen: () -> Bool, hangUp: () -> Void, lastRequest: () -> Date) {
        let clip = FakeClip.load(st.codec, st.quality)
        var vp = RTPPacker(payloadType: st.videoPayload), ap = RTPPacker(payloadType: st.audioPayload)
        if let initialSequence { vp.seq = initialSequence }
        var ts = UInt32.random(in: 0...1_000_000), ats = UInt32.random(in: 0...1_000_000)
        let started = Date()
        var n = 0, aacIndex = 0
        let aac = FakeAAC.shared.frames
        while isOpen(), Date().timeIntervalSince(started) < streamSeconds {
            lock.lock(); let off = stopped; lock.unlock()
            if off { break }
            if let t = behaviour.enforceSessionTimeout, Date().timeIntervalSince(lastRequest()) > t { hangUp(); return }
            if let limit = silenceAfterFrames, n >= limit { usleep(50_000); continue }
            if let d = dropAfterFrames, n >= d { hangUp(); return }
            var out = Data(), count = 0
            var nals = clip.frames[n % clip.frames.count]
            if let every = alterRateEvery, (n / every) % 2 == 1 { nals = nals.map { $0 == clip.sets[1] ? clip.otherRate : $0 } }
            if emptyPackets {
                var nothing = Data([0x80, st.videoPayload])
                withUnsafeBytes(of: vp.seq.bigEndian) { nothing.append(contentsOf: $0) }
                for var part in [ts.bigEndian, vp.ssrc.bigEndian] { withUnsafeBytes(of: &part) { nothing.append(contentsOf: $0) } }
                vp.seq &+= 1
                out.append(interleaved(video, nothing)); count += 1
            }
            for p in vp.video(nals, codec: st.codec, ts: ts, mode: behaviour.packing) {
                if omitVideoFrame != n { out.append(interleaved(video, p)); count += 1 }
            }
            if privateTrailer, st.codec == .h265, n % 5 == 1 {
                // A reserved NAL uses the same sequence number as the next picture.
                var trailer = Data([0x80, 0x80 | st.videoPayload])
                withUnsafeBytes(of: vp.seq.bigEndian) { trailer.append(contentsOf: $0) }
                for var part in [ts.bigEndian, vp.ssrc.bigEndian] { withUnsafeBytes(of: &part) { trailer.append(contentsOf: $0) } }
                trailer.append(contentsOf: [n % 10 == 1 ? 16 : 20, 9, 1])
                out.append(interleaved(video, trailer)); count += 1
            }
            if let a = audio {
                switch st.audio {
                case .pcma, .pcmu:
                    for _ in 0..<5 { out.append(interleaved(a, ap.g711(alaw: st.audio == .pcma, ts: ats))); ats &+= 160; count += 1 }
                case .aac:
                    for _ in 0..<(n % 2 == 0 ? 2 : 1) {
                        let f = aac[aacIndex % aac.count]; aacIndex += 1
                        out.append(interleaved(a, ap.aac(behaviour.adtsInRTP ? f.adts : f.bare, ts: ats))); ats &+= 1024; count += 1
                    }
                case .none: break
                }
            }
            guard conn.write(out) else { return }
            note { $0.rtpPacketsSent += count }
            ts &+= 9000; n += 1
            if behaviour.realTimeFrames {
                // Each picture is due by the clock, as in a real camera: on a busy machine one may be sent late, but
                // the camera's own time never falls behind the true time.
                let due = started.addingTimeInterval(Double(n) * 0.1).timeIntervalSinceNow
                if due > 0 { usleep(UInt32(due * 1_000_000)) }
            } else { usleep(25_000) }
        }
    }
}
