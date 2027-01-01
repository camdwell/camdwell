import Foundation

/// Minimal RTSP-over-TCP (interleaved) client for H.264 / H.265 video, talking straight to a camera or recorder
/// (Basic and Digest logins). Delivers complete access units as arrays of raw NAL units (no start codes, no length prefixes).
public final class RTSPClient {
    public enum Codec: String { case h264, h265 }

    public var onParams: ((Codec, [Data]) -> Void)?
    public var onAU: (([Data], Bool) -> Void)?
    /// Like `onAU`, with the frame's own clock reading from the camera (1/90000 s units, wrapping every 13 hours).
    public var onFrame: (([Data], Bool, UInt32) -> Void)?
    /// Opt in to reporting broken HEVC picture chains on the receive queue.
    public var onHEVCLoss: (() -> Void)?
    private var sequence: UInt16?
    private var numbered = false
    private var brokenTime: UInt32?
    public var onBytes: ((Int) -> Void)?
    /// Set to false before `start()` to leave the camera's sound alone.
    public var wantAudio = true
    /// What was said while the stream was being set up, in a few words each (the tracks offered, what became of the
    /// sound track), for working out why a stream has no picture or no sound. Read on the client's queue.
    public private(set) var trail = [String]()
    /// Ask for the sound alone when the stream offers any (for the sound of footage whose picture is fetched elsewhere):
    /// the picture is then never sent, which over a slow link is nearly all of the traffic. A stream with no sound, or
    /// one that will not give its sound alone, is played whole as usual.
    public var soundOnly = false
    /// Called once, before the first sound, when the camera sends sound in a form that is understood.
    public var onAudioFormat: ((AudioFormat) -> Void)?
    /// One packet of sound as the camera sent it (G.711 bytes, or one AAC frame), with the camera's clock reading.
    public var onAudio: ((Data, UInt32) -> Void)?
    /// Called once when the stream ends, with a reason a person can read.
    public var onClose: ((String) -> Void)?
    /// The last failure was the camera refusing the login.
    public private(set) var loginRefused = false
    /// The first socket never opened. A rejected login or a failed reconnect
    /// after an authentication challenge must never trigger a route change.
    public private(set) var initialConnectionFailed = false
    /// The camera would not take another viewer (503, or 453 "not enough bandwidth"): cameras serve only so many at once.
    public private(set) var refusedViewer = false

    /// The longest body accepted on an RTSP reply.
    static let maxReplyBody = 1_000_000

    private let creds: Credentials?
    private var challenge: AuthChallenge?
    /// Every `WWW-Authenticate` value of the reply being handled: a camera may offer MD5 and SHA-256 on two lines.
    private var loginOffers = [String]()
    private var lastRequest: (String, String, [String])?
    private var retriedAuth = false
    private var retriedStale = false
    /// Counts connections, so that what a connection that has been given up on says is ignored.
    private var generation = 0
    private var reconnected = false
    /// How long DESCRIBE, SETUP and PLAY together may take, from `start()`.
    static let handshakeLimit = 30.0
    /// `timeout=` of the camera's `Session:` header, in seconds, when it states one.
    private var sessionTimeout: Double?

    private let host: String
    private let port: UInt16
    private let url: String
    private let q: DispatchQueue
    private var fd: Int32 = -1
    private var buf = [UInt8]()
    private var cseq = 0
    private enum Step { case describe, setup, setupAudio, play, playing }
    private var audio: AudioFormat?
    private var audioControl = ""
    private var alone = false                 // the sound was set up without the picture
    private var audioPT = -1
    private var aacSizeBits = 13, aacIndexBits = 3
    private var step = Step.describe
    private var session = ""
    private var base = ""
    private var control = ""
    private var codec = Codec.h265
    private var params: [UInt8: Data] = [:]
    private var fu = [UInt8]()
    private var au = [Data]()
    private var auKey = false
    private var auBytes = 0                       // received for the picture in hand
    private static let largestPicture = 16_000_000
    private var curTS: UInt32 = 0
    private var closed = false
    private var keepalive: DispatchSourceTimer?

    /// `url` is the stream's RTSP address; a login written into it is used unless `credentials` is given.
    public init(url: URL, credentials: Credentials? = nil, queue: DispatchQueue) {
        host = url.host ?? ""
        port = url.port.map { UInt16(exactly: $0) ?? 0 } ?? 554        // a port that cannot be: nothing answers there
        var c = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let inURL = (c?.user).map { Credentials(user: $0.removingPercentEncoding ?? $0, password: (c?.password ?? "").removingPercentEncoding ?? "") }
        creds = credentials ?? inURL
        c?.user = nil; c?.password = nil
        let clean = c?.string ?? url.absoluteString
        self.url = clean
        self.base = clean
        self.q = queue
    }

    public func start() {
        // a camera that answers a byte at a time, or never finishes, is given up on: the read timeout alone only limits the gaps
        q.asyncAfter(deadline: .now() + RTSPClient.handshakeLimit) { [weak self] in
            guard let self, !self.closed, self.step != .playing else { return }
            self.fail("the camera did not get the stream started within \(Int(RTSPClient.handshakeLimit)) seconds")
        }
        connect()
    }

    private func connectionFailed(_ reason: String, generation attempt: Int) {
        guard !closed, generation == attempt else { return }
        initialConnectionFailed = !reconnected
        fail(reason)
    }

    private func connect() {
        generation += 1
        let gen = generation
        let host = self.host, port = self.port
        // connecting and reading wait on the network, so they have a thread of their own; everything else happens on `q`
        Thread.detachNewThread { [weak self] in
            guard let ip = resolveIPv4(host) else { self?.q.async { self?.connectionFailed("the camera's address could not be found", generation: gen) }; return }
            let fd = connectTCP(ip, port, timeout: 6)
            guard fd >= 0 else { self?.q.async { self?.connectionFailed("the camera did not answer", generation: gen) }; return }
            setReadTimeout(fd, seconds: 15)
            guard let me = self else { shutClose(fd); return }
            me.q.async {
                if me.closed || me.generation != gen { shutdown(fd, Int32(2)); return }      // the reading thread below then ends, and closes it
                me.fd = fd
                me.send("DESCRIBE", me.url, ["Accept: application/sdp"])
            }
            var chunk = [UInt8](repeating: 0, count: 1 << 16)
            while true {
                let n = recv(fd, &chunk, chunk.count, 0)
                if n <= 0 {
                    let hungUp = n == 0 || errno == ECONNRESET || errno == EPIPE
                    let why = n == 0 ? "the camera closed the connection" : "the camera stopped sending"
                    me.q.async {
                        guard me.generation == gen else { return }
                        // Some recorders hang up after asking for a login: the answer goes over a fresh connection, once.
                        if hungUp, me.canReconnect() { me.reconnect(); return }
                        // Some cameras (Tapo) accept the sign-in and then hang up at the last step when as many are watching as they allow.
                        me.fail(n == 0 && me.step == .play ? "the camera hung up as the picture was about to start; it may already have as many viewers as it allows" : why)
                    }
                    // Only now is the connection's number given back, and on `q`, after everything above: see `hangUp`.
                    me.q.async { if me.fd == fd { me.fd = -1 }; close(fd) }
                    return
                }
                let got = Array(chunk[0..<n])
                me.q.async {
                    guard !me.closed, me.generation == gen else { return }
                    me.onBytes?(got.count)
                    me.buf.append(contentsOf: got)
                    me.parse()
                }
            }
        }
    }

    /// Ends a connection without giving its number back. A number that is closed is handed out again at once, to
    /// whichever camera connects next; the thread still reading this connection would then read that camera's video.
    /// So the connection is only shut here, which wakes the reading thread, and that thread has it closed when it is
    /// done with it.
    private func hangUp(_ fd: Int32) { shutdown(fd, Int32(2)) }

    /// The camera hung up on the way to its first answer after a login was asked for, and there is a login to answer it with.
    private func canReconnect() -> Bool {
        !closed && !reconnected && step == .describe && creds != nil && challenge != nil
    }

    private func reconnect() {
        reconnected = true
        retriedAuth = false             // the fresh connection may hand out a new challenge, which is answered once
        retriedStale = false
        buf.removeAll()
        if fd >= 0 { hangUp(fd); fd = -1 }
        connect()
    }

    public func stop() {
        // Tell the camera its viewer is leaving. Some keep a viewer's place for a while after a bare hang-up, and a
        // camera with few places then refuses the next one (503) though nobody is watching.
        if !closed, fd >= 0, !session.isEmpty { closed = true; send("TEARDOWN", base) }
        closed = true
        keepalive?.cancel()
        keepalive = nil
        if fd >= 0 { hangUp(fd); fd = -1 }
    }

    private func fail(_ why: String) {
        guard !closed else { return }
        closed = true
        keepalive?.cancel()
        if fd >= 0 { hangUp(fd); fd = -1 }
        onClose?(why)
    }

    private func send(_ method: String, _ target: String, _ headers: [String] = []) {
        cseq += 1
        lastRequest = (method, target, headers)
        var s = "\(method) \(target) RTSP/1.0\r\nCSeq: \(cseq)\r\nUser-Agent: Camdwell/0.1\r\n"
        if let c = creds, challenge != nil { s += "Authorization: " + challenge!.header(method: method, uri: target, c) + "\r\n" }
        if !session.isEmpty { s += "Session: \(session)\r\n" }
        for h in headers { s += h + "\r\n" }
        s += "\r\n"
        if fd >= 0, !tcpSend(fd, Data(s.utf8)) {
            // a recorder that hung up after its 401 is dealt with where the hang-up is read (see `canReconnect`)
            if canReconnect() { return }
            fail("the connection to the camera was lost")
        }
    }

    // MARK: stream parsing

    private func parse() {
        var off = 0
        let n = buf.count
        while n - off >= 4 {
            if buf[off] == 0x24 {
                let len = Int(buf[off + 2]) << 8 | Int(buf[off + 3])
                if n - off < 4 + len { break }
                if buf[off + 1] == 0 { rtp(off + 4, len) } else if buf[off + 1] == 2 { rtpAudio(off + 4, len) }
                off += 4 + len
            } else if buf[off] == 0x52 { // "R" of RTSP/1.0
                guard let end = findHeaderEnd(from: off) else {
                    if n - off > 65536 { off += 1 }
                    break
                }
                let head = String(decoding: buf[off..<end], as: UTF8.self)
                var hdr: [String: String] = [:]
                var logins = [String]()
                let lines = head.components(separatedBy: "\r\n")
                for l in lines.dropFirst() {
                    if let i = l.firstIndex(of: ":") {
                        let k = l[..<i].lowercased(), v = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
                        // a camera may offer two logins on two lines: keep the Digest one
                        if k == "www-authenticate" { logins.append(v) }
                        if k == "www-authenticate", let old = hdr[k], old.lowercased().hasPrefix("digest") { continue }
                        hdr[k] = v
                    }
                }
                // a reply's body is a few kilobytes at most (an SDP); a negative length is read as none, and one beyond
                // a megabyte is a protocol error, which ends the stream cleanly rather than waiting for it
                let clen = max(0, Int(hdr["content-length"] ?? "0") ?? 0)
                if clen > RTSPClient.maxReplyBody {
                    fail("the camera sent an answer that is too large to be right")
                    return
                }
                if n - (end + 4) < clen { break }
                let body = String(decoding: buf[(end + 4)..<(end + 4 + clen)], as: UTF8.self)
                off = end + 4 + clen
                let parts = lines.first?.split(separator: " ") ?? []
                let code = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
                loginOffers = logins
                response(code, hdr, body)
                if closed { return }
            } else {
                off += 1 // resync
            }
        }
        if off > 0 { buf.removeFirst(min(off, buf.count)) }
    }

    private func findHeaderEnd(from: Int) -> Int? {
        let n = buf.count
        if n - from < 4 { return nil }
        var i = from
        while i + 3 < n {
            if buf[i] == 13 && buf[i + 1] == 10 && buf[i + 2] == 13 && buf[i + 3] == 10 { return i }
            i += 1
        }
        return nil
    }

    private func response(_ code: Int, _ hdr: [String: String], _ body: String) {
        if step == .playing { return } // keepalive replies
        if step == .setupAudio, alone, code != 200, code != 401 {
            // it will not give its sound alone: set up the picture first, as for any stream
            alone = false
            step = .setup
            let target = control.hasPrefix("rtsp://") ? control : (control.isEmpty ? base : base + "/" + control)
            send("SETUP", target, ["Transport: RTP/AVP/TCP;unicast;interleaved=0-1"])
            return
        }
        if step == .setupAudio, code != 200, code != 401 {
            // the camera will not hand over its sound this way: carry on with the picture alone
            trail.append("sound refused (\(code))")
            audio = nil
            step = .play
            send("PLAY", base, ["Range: npt=0.000-"])
            return
        }
        if code == 401 {
            if let cr = creds, let ch = AuthChallenge(loginOffers, allowPlain: cr.allowPlain), let (m, t, h) = lastRequest {
                if !retriedAuth {
                    retriedAuth = true
                    challenge = ch
                    send(m, t, h)
                    return
                }
                // A login that was right but sent on a nonce that has since expired: the camera says so (stale=true) and
                // hands out a new one. That is answered once; a refusal is reported only if it fails again.
                if ch.digest, ch.stale, !retriedStale, ch.nonce != challenge?.nonce {
                    retriedStale = true
                    challenge = ch
                    send(m, t, h)
                    return
                }
            }
            loginRefused = true
            fail(creds == nil ? "the camera asks for a username and password" : "the camera refused the username or password")
            return
        }
        retriedAuth = false
        retriedStale = false
        if code != 200 { trail.append("answered \(code) to \(step)") }
        if code == 503 || code == 453 { refusedViewer = true; fail("the camera has no room for another viewer (it serves only so many at once)"); return }
        guard code == 200 else { fail(code == 404 ? "the camera has no stream at this address" : "the camera answered \(code) while starting the stream"); return }
        switch step {
        case .describe:
            if let cb = hdr["content-base"], !cb.isEmpty { base = cb.hasSuffix("/") ? String(cb.dropLast()) : cb }
            trail.append("offered: " + body.components(separatedBy: .newlines).filter { $0.hasPrefix("m=") || $0.hasPrefix("a=rtpmap") }.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " | "))
            guard parseSDP(body) else { fail("no H.264/H.265 video track in SDP"); return }
            if soundOnly, wantAudio, audio != nil, !audioControl.isEmpty {
                alone = true
                step = .setupAudio
                let target = audioControl.hasPrefix("rtsp://") ? audioControl : base + "/" + audioControl
                send("SETUP", target, ["Transport: RTP/AVP/TCP;unicast;interleaved=2-3"])
                return
            }
            step = .setup
            let target = control.hasPrefix("rtsp://") ? control : (control.isEmpty ? base : base + "/" + control)
            send("SETUP", target, ["Transport: RTP/AVP/TCP;unicast;interleaved=0-1"])
        case .setup:
            if let s = hdr["session"] {
                session = String(s.split(separator: ";").first ?? "")
                // "Session: 12345678;timeout=15": the camera drops a session it hears nothing on for that many seconds
                for part in s.split(separator: ";").dropFirst() {
                    let t = part.trimmingCharacters(in: .whitespaces).lowercased()
                    if t.hasPrefix("timeout="), let v = Double(t.dropFirst("timeout=".count)), v > 0 { sessionTimeout = v }
                }
            }
            if wantAudio, audio != nil, !audioControl.isEmpty {
                trail.append("sound asked for")
                step = .setupAudio
                let target = audioControl.hasPrefix("rtsp://") ? audioControl : base + "/" + audioControl
                send("SETUP", target, ["Transport: RTP/AVP/TCP;unicast;interleaved=2-3"])
            } else {
                trail.append(audio == nil ? "no sound this client can play" : "sound track has no address")
                audio = nil
                step = .play
                send("PLAY", base, ["Range: npt=0.000-"])
            }
        case .setupAudio:
            trail.append("sound agreed" + (hdr["transport"].map { " (" + $0 + ")" } ?? ""))
            if alone, let s = hdr["session"] {
                // asked for alone, the sound's is the only answer that names the session
                session = String(s.split(separator: ";").first ?? "")
                for part in s.split(separator: ";").dropFirst() {
                    let t = part.trimmingCharacters(in: .whitespaces).lowercased()
                    if t.hasPrefix("timeout="), let v = Double(t.dropFirst("timeout=".count)), v > 0 { sessionTimeout = v }
                }
            }
            if let a = audio { onAudioFormat?(a) }
            step = .play
            send("PLAY", base, ["Range: npt=0.000-"])
        case .play:
            step = .playing
            let t = DispatchSource.makeTimerSource(queue: q)
            // 20 s unless the camera states its session timeout: then about half of it, but not oftener than every 5 s or rarer than every 30 s
            let every = sessionTimeout.map { min(30, max(5, $0 / 2)) } ?? 20
            t.schedule(deadline: .now() + every, repeating: every)
            t.setEventHandler { [weak self] in
                guard let self, !self.closed else { return }
                self.send("OPTIONS", self.base)
            }
            t.resume()
            keepalive = t
        case .playing: break
        }
    }

    private func parseSDP(_ sdp: String) -> Bool {
        var inVideo = false, inAudio = false, found = false
        for raw in sdp.components(separatedBy: .newlines) {
            let l = raw.trimmingCharacters(in: .whitespaces)
            if l.hasPrefix("m=") {
                inVideo = l.hasPrefix("m=video")
                inAudio = l.hasPrefix("m=audio") && audioControl.isEmpty && audio == nil
                if inAudio {
                    // "m=audio 0 RTP/AVP 0": types 0 and 8 are G.711 by definition, without a line of their own
                    let f = l.split(separator: " ")
                    audioPT = f.count > 3 ? Int(f[3]) ?? -1 : -1                // the first format offered
                    if audioPT == 0 { audio = AudioFormat(kind: .pcmu, rate: 8000, channels: 1) }
                    if audioPT == 8 { audio = AudioFormat(kind: .pcma, rate: 8000, channels: 1) }
                }
                continue
            }
            if inAudio { sdpAudio(l); continue }
            guard inVideo else { continue }
            if l.hasPrefix("a=rtpmap:") {
                let u = l.uppercased()
                if u.contains("H265") || u.contains("HEVC") { codec = .h265; found = true }
                else if u.contains("H264") { codec = .h264; found = true }
            } else if l.hasPrefix("a=control:") {
                control = String(l.dropFirst("a=control:".count))
            } else if l.hasPrefix("a=fmtp:"), let sp = l.firstIndex(of: " ") {
                for kv in l[l.index(after: sp)...].split(separator: ";") {
                    let t = kv.trimmingCharacters(in: .whitespaces)
                    guard let eq = t.firstIndex(of: "=") else { continue }
                    let k = t[..<eq].lowercased(), v = String(t[t.index(after: eq)...])
                    if k.hasPrefix("sprop-") {
                        for b in v.split(separator: ",") {
                            if let d = Data(base64Encoded: String(b)), d.count > 2 { add([UInt8](d)[...], fromSDP: true) }
                        }
                    }
                }
            }
        }
        return found
    }

    private func sdpAudio(_ l: String) {
        if l.hasPrefix("a=control:") { audioControl = String(l.dropFirst("a=control:".count)); return }
        if l.hasPrefix("a=rtpmap:"), let sp = l.firstIndex(of: " ") {
            guard Int(l.dropFirst("a=rtpmap:".count).prefix { $0 != " " }) == audioPT else { return }
            let f = l[l.index(after: sp)...].split(separator: "/").map(String.init)
            guard let name = f.first?.uppercased() else { return }
            let rate = f.count > 1 ? Int(f[1]) ?? 8000 : 8000
            let ch = f.count > 2 ? Int(f[2]) ?? 1 : 1
            switch name {
            case "PCMU": audio = AudioFormat(kind: .pcmu, rate: rate, channels: ch)
            case "PCMA": audio = AudioFormat(kind: .pcma, rate: rate, channels: ch)
            case "MPEG4-GENERIC": audio = AudioFormat(kind: .aac, rate: rate, channels: ch)
            default: audio = nil            // G.726, Opus and the rest: the picture plays without sound
            }
        } else if l.hasPrefix("a=fmtp:"), let sp = l.firstIndex(of: " ") {
            for kv in l[l.index(after: sp)...].split(separator: ";") {
                let t = kv.trimmingCharacters(in: .whitespaces).lowercased()
                if t.hasPrefix("sizelength="), let v = Int(t.dropFirst("sizelength=".count)) { aacSizeBits = v }
                if t.hasPrefix("indexlength="), let v = Int(t.dropFirst("indexlength=".count)) { aacIndexBits = v }
            }
        }
    }

    /// Some cameras (Aqara) put an ADTS header in front of every AAC frame, although frames sent this way are meant
    /// to be bare. Decoders choke on it, so it is taken off: the header says how long the whole frame is, which is
    /// how a real one is told from sound that merely starts with the same bits.
    static func bareAAC(_ f: ArraySlice<UInt8>) -> Data {
        let s = f.startIndex
        guard f.count > 9, f[s] == 0xff, f[s + 1] & 0xf6 == 0xf0 else { return Data(f) }
        let length = Int(f[s + 3] & 3) << 11 | Int(f[s + 4]) << 3 | Int(f[s + 5]) >> 5
        guard length == f.count else { return Data(f) }
        return Data(f[(s + (f[s + 1] & 1 == 1 ? 7 : 9))...])
    }

    private func rtpAudio(_ start: Int, _ len: Int) {
        guard let a = audio, len > 12, let out = onAudio else { return }
        let b0 = buf[start]
        guard Int(buf[start + 1] & 0x7f) == audioPT else { return }
        let ts = UInt32(buf[start + 4]) << 24 | UInt32(buf[start + 5]) << 16 | UInt32(buf[start + 6]) << 8 | UInt32(buf[start + 7])
        var o = 12 + Int(b0 & 0x0f) * 4
        if b0 & 0x10 != 0 {
            guard len >= o + 4 else { return }
            o += 4 + (Int(buf[start + o + 2]) << 8 | Int(buf[start + o + 3])) * 4
        }
        var end = len
        if b0 & 0x20 != 0 { end -= Int(buf[start + len - 1]) }
        guard end - o >= 1 else { return }
        let pl = buf[(start + o)..<(start + end)]
        guard a.kind == .aac else { out(Data(pl), ts); return }
        // AAC arrives as a list of frame sizes followed by the frames themselves
        guard pl.count > 2, aacSizeBits + aacIndexBits == 16 else { return }
        let s = pl.startIndex
        let headers = (Int(pl[s]) << 8 | Int(pl[s + 1])) / 16
        var data = s + 2 + headers * 2
        guard headers > 0, data <= pl.endIndex else { return }
        for i in 0..<headers {
            let h = Int(pl[s + 2 + i * 2]) << 8 | Int(pl[s + 3 + i * 2])
            let size = h >> aacIndexBits
            guard size > 0, data + size <= pl.endIndex else { return }
            out(RTSPClient.bareAAC(pl[data..<(data + size)]), ts &+ UInt32(i * 1024))
            data += size
        }
    }

    // MARK: RTP depacketisation

    private func rtp(_ start: Int, _ len: Int) {
        guard len >= 12 else { return }
        let b0 = buf[start]
        let marker = buf[start + 1] & 0x80 != 0
        let ts = UInt32(buf[start + 4]) << 24 | UInt32(buf[start + 5]) << 16 | UInt32(buf[start + 6]) << 8 | UInt32(buf[start + 7])
        var o = 12 + Int(b0 & 0x0f) * 4
        if b0 & 0x10 != 0 {
            guard len >= o + 4 else { return }
            o += 4 + (Int(buf[start + o + 2]) << 8 | Int(buf[start + o + 3])) * 4
        }
        var end = len
        if b0 & 0x20 != 0 { end -= Int(buf[start + len - 1]) }
        let seq = UInt16(buf[start + 2]) << 8 | UInt16(buf[start + 3])
        guard end - o >= 2 else {
            // an empty packet carries a number all the same: the next one has not skipped it
            if let last = sequence, seq &- last == 1 { sequence = seq }
            return
        }
        if codec == .h265, onHEVCLoss != nil {
            // Require evidence of numbering before relying on it. Some bridges
            // send a constant sequence field. Normal 16-bit wrap is contiguous.
            // Some relays reuse a trailer's number for the next timestamp.
            // Repetition is not a skipped packet. A forward skip is evidence
            // of loss, regardless of the NAL type used for private metadata.
            let distance = sequence.map { seq &- $0 } ?? 0
            if distance == 0 && numbered && ts == curTS { return }
            if distance == 1 { numbered = true }
            let missing = numbered && distance > 1 && distance < 0x8000
            sequence = seq
            if missing || (ts != curTS && !fu.isEmpty) {
                // Never splice parts of two pictures or submit a partial slice.
                au.removeAll(keepingCapacity: true); auKey = false; fu.removeAll(keepingCapacity: true)
                if ts == curTS { brokenTime = ts }
                onHEVCLoss?()
            }
            if brokenTime == ts { return }
            brokenTime = nil
        }
        if ts != curTS && !au.isEmpty { flush(); auBytes = fu.count }
        curTS = ts
        let pl = buf[(start + o)..<(start + end)]
        codec == .h265 ? depack265(pl) : depack264(pl)
        // a picture that never ends must not fill the memory
        auBytes += pl.count
        if auBytes > RTSPClient.largestPicture { fu.removeAll(); au.removeAll(); auKey = false; auBytes = 0 }
        if marker, codec == .h265, !fu.isEmpty, let onHEVCLoss {
            fu.removeAll(keepingCapacity: true); au.removeAll(keepingCapacity: true); auKey = false
            brokenTime = ts
            onHEVCLoss()
        } else if marker { flush() }
        if au.isEmpty && fu.isEmpty { auBytes = 0 }
    }

    private func depack265(_ pl: ArraySlice<UInt8>) {
        let s = pl.startIndex, n = pl.count
        let t = (pl[s] >> 1) & 0x3f
        if t == 48 {
            var i = s + 2
            while i + 2 <= pl.endIndex {
                let sz = Int(pl[i]) << 8 | Int(pl[i + 1])
                i += 2
                guard sz > 0, i + sz <= pl.endIndex else { break }
                add(pl[i..<(i + sz)])
                i += sz
            }
        } else if t == 49 {
            guard n > 3 else { return }
            let fh = pl[s + 2]
            if fh & 0x80 != 0 { fu = [(pl[s] & 0x81) | ((fh & 0x3f) << 1), pl[s + 1]] }
            guard !fu.isEmpty else { return }
            fu.append(contentsOf: pl[(s + 3)...])
            if fh & 0x40 != 0 { add(fu[...]); fu.removeAll(keepingCapacity: true) }
        } else {
            add(pl)
        }
    }

    private func depack264(_ pl: ArraySlice<UInt8>) {
        let s = pl.startIndex, n = pl.count
        let t = pl[s] & 0x1f
        if t == 24 {
            var i = s + 1
            while i + 2 <= pl.endIndex {
                let sz = Int(pl[i]) << 8 | Int(pl[i + 1])
                i += 2
                guard sz > 0, i + sz <= pl.endIndex else { break }
                add(pl[i..<(i + sz)])
                i += sz
            }
        } else if t == 28 {
            guard n > 2 else { return }
            let fh = pl[s + 1]
            if fh & 0x80 != 0 { fu = [(pl[s] & 0xe0) | (fh & 0x1f)] }
            guard !fu.isEmpty else { return }
            fu.append(contentsOf: pl[(s + 2)...])
            if fh & 0x40 != 0 { add(fu[...]); fu.removeAll(keepingCapacity: true) }
        } else if t >= 1 && t <= 23 {
            add(pl)
        }
    }

    private func add(_ nal: ArraySlice<UInt8>, fromSDP: Bool = false) {
        guard let first = nal.first else { return }
        if codec == .h265 {
            let t = (first >> 1) & 0x3f
            // Only the base layer is video a decoder can use. Some cameras follow each keyframe with a few private
            // bytes on another layer that read as a keyframe slice; passing them on gets the keyframe refused.
            guard nal.count >= 2, (first & 1) == 0, nal[nal.startIndex + 1] >> 3 == 0 else { return }
            switch t {
            case 32, 33, 34: param(t, nal, need: [32, 33, 34])
            case 35, 39, 40: break
            default:
                // Only real picture slices go to the decoder. Some cameras (Uniview dual-lens) interleave reserved NAL
                // types (e.g. 10) carrying private data; VideoToolbox rejects them and every frame up to the next keyframe.
                guard !fromSDP, t <= 9 || (t >= 16 && t <= 21) else { return }
                if t >= 16 && t <= 21 { auKey = true }
                au.append(Data(trimmed(nal)))
            }
        } else {
            let t = first & 0x1f
            switch t {
            case 7, 8: param(t, nal, need: [7, 8])
            case 6, 9: break
            default:
                guard !fromSDP else { return }
                if t == 5 { auKey = true }
                au.append(Data(nal))
            }
        }
    }

    /// Some cameras (AK 8MP PTZ) tack private bytes on after the video data of every frame: a fixed marker followed by a
    /// counter. Software decoders ignore them, VideoToolbox refuses the frame. Cut them off, with any padding before them.
    private func trimmed(_ nal: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        var end = nal.endIndex
        let from = max(nal.startIndex + 2, end - 40)
        var i = end - 4
        while i >= from {
            if nal[i] == 0x4d, nal[i + 1] == 0x3c, nal[i + 2] == 0x2b, nal[i + 3] == 0x1a { end = i; break }
            i -= 1
        }
        guard end != nal.endIndex else { return nal }
        while end > nal.startIndex + 2, nal[end - 1] == 0 { end -= 1 }
        return nal[nal.startIndex..<end]
    }

    private func param(_ t: UInt8, _ nal: ArraySlice<UInt8>, need: [UInt8]) {
        let d = Data(nal)
        if params[t] == d { return }
        params[t] = d
        let set = need.compactMap { params[$0] }
        if set.count == need.count { onParams?(codec, set) }
    }

    private func flush() {
        guard !au.isEmpty else { return }
        onAU?(au, auKey)
        onFrame?(au, auKey, curTS)
        au = []
        auKey = false
    }
}
