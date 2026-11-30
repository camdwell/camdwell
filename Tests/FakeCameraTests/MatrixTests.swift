import Foundation
import Testing
@testable import CamKit

// The brand-independent part: every way of logging in, both codecs, every kind of sound, both ways of packing
// RTP, all over interleaved TCP on an ephemeral port; then the oddities cameras are known for, one at a time.
// A case CamKit fails today is marked as a known issue with its reason, and still runs.

struct LoginStyle: CustomTestStringConvertible {
    var id: String
    var challenges: [String]
    var accepts: Set<RTSPBehaviour.Scheme>
    var allowPlain = false
    var knownIssue: String?
    var testDescription: String { id }

    static let all: [LoginStyle] = [
        .init(id: "none", challenges: [], accepts: []),
        .init(id: "basic", challenges: ["Basic realm=\"{realm}\""], accepts: [.basic], allowPlain: true),
        .init(id: "digest-md5", challenges: ["Digest realm=\"{realm}\", nonce=\"{nonce}\""], accepts: [.md5]),
        .init(id: "digest-md5-qop", challenges: ["Digest realm=\"{realm}\", qop=\"auth\", nonce=\"{nonce}\", opaque=\"5ccc069c403ebaf9\""], accepts: [.md5]),
        // the form a Tapo sends on its HTTP stream port: https://github.com/AlexxIT/go2rtc/issues/1174
        .init(id: "digest-md5-named", challenges: ["Digest realm=\"{realm}\",qop=\"auth\",nonce=\"{nonce}\",opaque=\"\",algorithm=\"MD5\""], accepts: [.md5]),
        .init(id: "digest-then-basic", challenges: ["Digest realm=\"{realm}\", nonce=\"{nonce}\", stale=\"FALSE\"", "Basic realm=\"{realm}\""], accepts: [.md5, .basic]),
        .init(id: "basic-then-digest", challenges: ["Basic realm=\"{realm}\"", "Digest realm=\"{realm}\", nonce=\"{nonce}\""], accepts: [.md5, .basic]),
        // SHA-256 alone: https://raw.githubusercontent.com/bluenviron/gortsplib/main/pkg/headers/authenticate_test.go ("digest sha256")
        .init(id: "digest-sha256-only", challenges: ["Digest realm=\"{realm}\", nonce=\"{nonce}\", algorithm=\"SHA-256\", stale=\"FALSE\""], accepts: [.sha256]),
        // the same with a qop, and the "-sess" forms of both hashes (RFC 7616); that a camera sends these is this suite's assumption
        .init(id: "digest-sha256-qop", challenges: ["Digest realm=\"{realm}\", qop=\"auth\", nonce=\"{nonce}\", algorithm=SHA-256"], accepts: [.sha256]),
        .init(id: "digest-sha256-sess", challenges: ["Digest realm=\"{realm}\", qop=\"auth\", nonce=\"{nonce}\", algorithm=SHA-256-sess"], accepts: [.sha256]),
        .init(id: "digest-md5-sess", challenges: ["Digest realm=\"{realm}\", nonce=\"{nonce}\", algorithm=MD5-sess"], accepts: [.md5]),
        // SHA-256 first, MD5 second, a bare one last, one nonce for all three (a LIVE555-based camera):
        // https://forums.developer.nvidia.com/t/digest-md5-sha-256-authentication-when-connecting-to-rtsp-from-gstrtspserver/295200
        .init(id: "sha256-then-md5", challenges: [
            "Digest realm=\"{realm}\", domain=\"video1\", qop=\"auth\", nonce=\"{nonce}\", opaque=\"\", algorithm=\"SHA-256\", stale=\"FALSE\"",
            "Digest realm=\"{realm}\", domain=\"video1\", qop=\"auth\", nonce=\"{nonce}\", opaque=\"\", algorithm=\"MD5\", stale=\"FALSE\"",
            "Digest realm=\"{realm}\", nonce=\"{nonce}\""], accepts: [.sha256, .md5]),
        // MD5 first, SHA-256 second (Milestone's ONVIF bridge): https://forum.milestonesys.com/t/ffmpeg-milestone-open-network-bridge-error-401/13310
        .init(id: "md5-then-sha256", challenges: ["Digest realm=\"{realm}\", nonce=\"{nonce}\", algorithm=\"MD5\"", "Digest realm=\"{realm}\", nonce=\"{nonce}\", algorithm=\"SHA-256\""], accepts: [.sha256, .md5]),
    ]
}

struct MatrixCase: CustomTestStringConvertible {
    var login: LoginStyle
    var codec: FakeCodec
    var audio: FakeAudio
    var packing: RTPPacker.Mode
    var testDescription: String { "\(login.id) \(codec.rawValue) \(audio.rawValue) \(packing.rawValue)" }

    static let all: [MatrixCase] = LoginStyle.all.flatMap { l in
        [FakeCodec.h264, .h265].flatMap { c in
            [FakeAudio.none, .pcma, .pcmu, .aac].flatMap { a in
                // aggregated parameter sets are tried once per codec and login rather than with every sound
                (a == .none ? [RTPPacker.Mode.fragmenting, .aggregating] : [.fragmenting]).map { MatrixCase(login: l, codec: c, audio: a, packing: $0) }
            }
        }
    }
}

func genericProfile(_ id: String = "generic", codec: FakeCodec = .h264, audio: FakeAudio = .none, login: LoginStyle = LoginStyle.all[2],
                    _ change: (inout RTSPBehaviour) -> Void = { _ in }) -> BrandProfile {
    var r = RTSPBehaviour(streams: [plainStream("main", "/stream", codec: codec, quality: .main, audio: audio)])
    r.challenges = login.challenges; r.accepts = login.accepts; r.realm = "Fake Camera"
    change(&r)
    var p = BrandProfile(id: id, name: id, discoveryBrand: nil, onvif: nil, rtsp: r, facts: [])
    p.needsPlainLogin = login.allowPlain
    return p
}

@Suite("Generic matrix: login x codec x sound")
struct MatrixTests {
    @Test("plays", .timeLimit(.minutes(2)), arguments: MatrixCase.all)
    func plays(_ c: MatrixCase) async {
        let (problems, used) = await offThread { () -> ([String], Set<String>) in
            let p = genericProfile(codec: c.codec, audio: c.audio, login: c.login) { $0.packing = c.packing }
            let cam = FakeCamera(p)
            defer { cam.stop() }
            let w = watch(cam.url("main"), c.login.challenges.isEmpty ? nil : cam.creds()) { $0.gotPicture && (c.audio == .none || $0.audioPackets > 0) }
            var problems = [String]()
            if !w.gotPicture { problems.append("no picture: \(w.closed ?? "timed out")") }
            if w.codec?.rawValue != c.codec.rawValue { problems.append("codec \(w.codec?.rawValue ?? "-")") }
            if let t = w.track, t.width != 640 || t.height != 360 { problems.append("size \(t.width)x\(t.height)") }
            if w.gotPicture, systemDecodes(w) == false { problems.append("keyframe not decodable") }
            if c.audio != .none {
                let want: AudioFormat.Kind = c.audio == .aac ? .aac : c.audio == .pcma ? .pcma : .pcmu
                if w.audioFormat?.kind != want || w.audioPackets == 0 { problems.append("sound: \(String(describing: w.audioFormat)), \(w.audioPackets) packets") }
            }
            return (problems, cam.rtsp.stats.schemesUsed)
        }
        if let why = c.login.knownIssue {
            withKnownIssue("\(why)") { #expect(problems.isEmpty, "\(problems)") }
        } else {
            #expect(problems.isEmpty, "\(problems)")
            // offered both, the scrambled login is the one used
            if c.login.challenges.count > 1, !c.login.allowPlain { #expect(!used.contains("basic")) }
            // offered both hashes, the stronger one is the one used
            if c.login.challenges.contains(where: { $0.contains("SHA-256") }) { #expect(used.allSatisfy { $0.hasPrefix("sha-256") } && !used.isEmpty, "\(used)") }
            if c.login.challenges.contains(where: { $0.contains("MD5-sess") }) { #expect(used == ["md5-sess"], "\(used)") }
        }
    }

    @Test("a camera that only takes an unscrambled password is not sent one unless that was allowed")
    func plainNeedsLeave() async {
        let (w, sent, status) = await offThread { () -> (Watched, Int, Int) in
            let cam = FakeCamera(genericProfile(login: LoginStyle.all[1]))
            defer { cam.stop() }
            let w = watch(cam.url("main"), cam.creds(plain: false), timeout: 6)
            let d = CameraLogin.describe(cam.url("main"), cam.creds(plain: false))
            return (w, cam.rtsp.stats.loginAttempts, d.status)
        }
        #expect(!w.gotPicture)
        #expect(w.closed != nil)
        #expect(sent == 0, "the password went out unscrambled")
        #expect(status == -401)
    }

    @Test("a camera set to SHA-256 only is logged in to by the login probe and the player", arguments: ["digest-sha256-only", "digest-sha256-sess", "sha256-then-md5"])
    func sha256Login(_ id: String) async {
        let l = LoginStyle.all.first { $0.id == id }!
        let (status, codec, played, used) = await offThread { () -> (Int, String?, Bool, Set<String>) in
            let cam = FakeCamera(genericProfile(login: l))
            defer { cam.stop() }
            let d = CameraLogin.describe(cam.url("main"), cam.creds())
            let w = watch(cam.url("main"), cam.creds())
            return (d.status, d.codec, w.gotPicture, cam.rtsp.stats.schemesUsed)
        }
        #expect(status == 200)
        #expect(codec == "H264")
        #expect(played)
        #expect(!used.isEmpty && used.allSatisfy { $0.hasPrefix("sha-256") }, "\(used)")
    }

    @Test("a wrong password is tried once and reported as a refused login", arguments: LoginStyle.all.filter { !$0.challenges.isEmpty && $0.knownIssue == nil })
    func wrongPassword(_ l: LoginStyle) async {
        let (w, failed, status, failedAfterDescribe) = await offThread { () -> (Watched, Int, Int, Int) in
            let cam = FakeCamera(genericProfile(login: l))
            defer { cam.stop() }
            let bad = cam.creds(wrong: true)
            let w = watch(cam.url("main"), bad, timeout: 8) { _ in false }
            let n = cam.rtsp.stats.failedLogins
            let d = CameraLogin.describe(cam.url("main"), bad)
            return (w, n, d.status, cam.rtsp.stats.failedLogins - n)
        }
        #expect(w.refused && w.closed != nil, "\(w.closed ?? "still open")")
        #expect(w.seconds < 5)
        #expect(failed == 1, "the player sent a wrong login \(failed) times")
        #expect(status == 401)
        #expect(failedAfterDescribe == 1, "the login probe sent a wrong login \(failedAfterDescribe) times")
    }

    @Test("a password full of awkward characters logs in over ONVIF and RTSP")
    func awkwardPassword() async {
        let ok = await offThread { () -> Bool in
            var p = hikvisionPTZ
            p.password = "p@ss:w/rd#%&<é> 1"
            let cam = FakeCamera(p)
            defer { cam.stop() }
            guard case .ok(let det) = CameraLogin.login(cam.device, cam.creds()) else { return false }
            return watch(det.channels[0].main.url, cam.creds()).gotPicture
        }
        #expect(ok)
    }

    // MARK: oddities, one at a time

    @Test("a recorder that hangs up after asking for the login: the login probe copes")
    func hangsUpAfterChallengeProbe() async {
        let (status, codec) = await offThread { () -> (Int, String?) in
            let cam = FakeCamera(genericProfile { $0.closesAfterChallenge = true })
            defer { cam.stop() }
            let d = CameraLogin.describe(cam.url("main"), cam.creds())
            return (d.status, d.codec)
        }
        #expect(status == 200)
        #expect(codec == "H264")
    }

    @Test("a recorder that hangs up after asking for the login: the player copes")
    func hangsUpAfterChallengePlayer() async {
        let w = await offThread { () -> Watched in
            let cam = FakeCamera(genericProfile { $0.closesAfterChallenge = true })
            defer { cam.stop() }
            return watch(cam.url("main"), cam.creds(), timeout: 8)
        }
        #expect(w.gotPicture, "\(w.closed ?? "timed out")")
    }

    @Test("a login answered with stale=true and a new nonce is sent again, not reported as a wrong password")
    func staleNonce() async {
        let (w, failed) = await offThread { () -> (Watched, Int) in
            let cam = FakeCamera(genericProfile { $0.staleOnce = true })
            defer { cam.stop() }
            let w = watch(cam.url("main"), cam.creds(), timeout: 8)
            return (w, cam.rtsp.stats.failedLogins)
        }
        #expect(failed == 0)
        // stale=TRUE as an Axis camera sends it when a nonce has expired: https://bugzilla.gnome.org/show_bug.cgi?id=635532
        #expect(w.gotPicture && !w.refused, "\(w.closed ?? "timed out")")
    }

    @Test("a camera with all its viewer places taken: a clear message, no hang", arguments: ["hang up", "453"])
    func viewerLimit(_ how: String) async {
        let (first, second) = await offThread { () -> (Bool, Watched) in
            let cam = FakeCamera(genericProfile { $0.maxViewers = 1; $0.viewerLimit = how == "453" ? .status(453) : .hangUpAtPlay })
            defer { cam.stop() }
            // the first viewer stays connected while the second one tries
            let q = DispatchQueue(label: "first")
            var got = false
            let c = RTSPClient(url: URL(string: cam.url("main"))!, credentials: cam.creds(), queue: q)
            c.onAU = { _, _ in got = true }
            c.start()
            let t0 = Date()
            while Date().timeIntervalSince(t0) < 8 { var g = false; q.sync { g = got }; if g { break }; usleep(20_000) }
            let second = watch(cam.url("main"), cam.creds(), timeout: 8)
            q.sync { c.stop() }
            return (got, second)
        }
        #expect(first)
        #expect(!second.gotPicture)
        #expect(second.seconds < 5)
        #expect(second.refused == false)
        if how == "453" { #expect(second.closed?.contains("453") == true, "\(second.closed ?? "-")") }
        else { #expect(second.closed?.contains("viewers") == true, "\(second.closed ?? "-")") }
    }

    @Test("sound the camera will not hand over, or in a form not understood, leaves the picture playing", arguments: ["refused", "opus", "g726"])
    func soundTrouble(_ what: String) async {
        let w = await offThread { () -> Watched in
            let p = genericProfile(audio: .pcma) { r in
                switch what {
                case "refused": r.streams[0].audioTrack = nil                 // the SDP offers it, SETUP is answered 404
                case "opus": r.streams[0].sdp = r.streams[0].sdp.replacingOccurrences(of: "RTP/AVP 8\na=rtpmap:8 PCMA/8000", with: "RTP/AVP 98\na=rtpmap:98 opus/48000/2")
                default: r.streams[0].sdp = r.streams[0].sdp.replacingOccurrences(of: "RTP/AVP 8\na=rtpmap:8 PCMA/8000", with: "RTP/AVP 97\na=rtpmap:97 G726-32/8000")
                }
            }
            let cam = FakeCamera(p)
            defer { cam.stop() }
            return watch(cam.url("main"), cam.creds()) { $0.frames >= 12 }
        }
        #expect(w.gotPicture && w.frames >= 12, "\(w.closed ?? "timed out")")
        #expect(w.audioPackets == 0)
    }

    @Test("a session the camera drops after its stated timeout is kept alive in time")
    func sessionTimeoutHonoured() async {
        let w = await offThread { () -> Watched in
            // "Session: ...;timeout=15" is what a TP-Link camera states:
            // https://raw.githubusercontent.com/AFK-surf/Hardware/b5138ce72b8b02d317a8d081cf05ea5758aa4198/docs/reports/G3-camera-rtsp-transcript.md
            // That the camera really hangs up at 15 s when it hears nothing is this suite's assumption.
            let cam = FakeCamera(genericProfile { $0.sessionHeader = "Session: {session};timeout=15"; $0.enforceSessionTimeout = 15 })
            cam.rtsp.streamSeconds = 40
            defer { cam.stop() }
            return watch(cam.url("main"), cam.creds(), timeout: 19) { _ in false }
        }
        #expect(w.closed == nil, "dropped after \(Int(w.seconds)) s: \(w.closed ?? "")")
    }

    // MARK: ONVIF oddities

    @Test("ONVIF answers sent in chunks are read whole and promptly")
    func onvifChunked() async {
        let (ok, seconds) = await offThread { () -> (Bool, Double) in
            var p = hikvisionIPC
            p.onvif!.chunked = true
            let cam = FakeCamera(p)
            defer { cam.stop() }
            let t = Date()
            var ok = false
            if case .ok(let d) = CameraLogin.login(cam.device, cam.creds()), d.via == "ONVIF", d.channels.count == 1, d.model == "DS-2CD2T32-I3" { ok = true }
            return (ok, Date().timeIntervalSince(t))
        }
        #expect(ok, "login through chunked answers failed")
        // "Transfer-Encoding: chunked" is ordinary HTTP/1.1; which cameras use it for ONVIF could not be sourced
        withKnownIssue("OnvifClient.call does not undo chunked transfer coding (Sources/CamKit/Onvif.swift:121): each answer looks cut off, is asked for three times with 2 s of waiting, and the chunk sizes stay in the XML") {
            #expect(seconds < 6, "took \(Int(seconds)) s")
        }
    }

    @Test("an ONVIF device that leaves the connection open after answering is still read")
    func onvifKeepsOpen() async {
        let (ok, seconds, calls) = await offThread { () -> (Bool, Double, Int) in
            var p = hikvisionIPC
            p.onvif!.keepOpen = true
            let cam = FakeCamera(p)
            defer { cam.stop() }
            let t = Date()
            var ok = false
            if case .ok(let d) = CameraLogin.login(cam.device, cam.creds()), d.via == "ONVIF" { ok = true }
            return (ok, Date().timeIntervalSince(t), cam.onvif!.stats.calls.count)
        }
        #expect(ok)
        // That some cameras ignore "Connection: close" is this suite's assumption; no capture was found.
        withKnownIssue("OnvifClient reads until the camera closes the connection and ignores Content-Length (Sources/CamKit/Net.swift:200): with a device that keeps the connection open every call waits out its 4 s timeout") {
            #expect(seconds < Double(calls) * 1.0, "\(calls) calls took \(Int(seconds)) s")
        }
    }

    @Test("a camera whose clock is days out still accepts the login, because its own time is used")
    func onvifClockSkew() async {
        let ok = await offThread { () -> Bool in
            var p = axis
            p.onvif!.clockSkew = -3 * 86400 - 1234
            let cam = FakeCamera(p)
            defer { cam.stop() }
            if case .ok = CameraLogin.login(cam.device, cam.creds()) { return true }
            return false
        }
        #expect(ok)
    }

    @Test("a login written into the stream address by the camera is not kept in it")
    func onvifUriWithLogin() async {
        let url = await offThread { () -> String in
            var p = dahuaIPC
            p.onvif!.streams[0].uri = p.onvif!.streams[0].uri.replacingOccurrences(of: "rtsp://", with: "rtsp://admin:secret@")
            let cam = FakeCamera(p)
            defer { cam.stop() }
            if case .ok(let d) = CameraLogin.login(cam.device, cam.creds()) { return d.channels[0].main.url }
            return "login failed"
        }
        #expect(url.hasPrefix("rtsp://127.0.0.1:"), "\(url)")
        #expect(!url.contains("secret"))
    }

    @Test("a saved view beyond the first forty slots is still offered")
    func presetBeyondForty() async {
        let names = await offThread { () -> [String] in
            let cam = FakeCamera(hikvisionPTZ)
            defer { cam.stop() }
            guard let onv = cam.onvif, case .found(let device, let service, let profile) = PTZProbe.ask(address: "127.0.0.1:\(onv.port)", user: cam.profile.user, password: cam.profile.password),
                  let c = OnvifClient(ip: "127.0.0.1", onvif: device, cam.creds()), let s = URL(string: service) else { return [] }
            return c.presets(service: s, profile: profile).map { $0.name }
        }
        #expect(names.contains("Front door"))
        // The list is a Hikvision dome's: 255 slots, most of them empty elements without a name
        // (https://raw.githubusercontent.com/hawkeye64/onvif-nvt/master/test/data/xml/hikvision/ptz/GetPresets.Response.xml)
        #expect(names.contains("Gate"), "\(names.count) views: \(names.prefix(8))...")
        #expect(!names.contains("View 7"), "empty slots are listed")
    }

    @Test("a camera that calls its maker \"NONE\" is shown under the maker the scan found")
    func makerNone() async {
        let maker = await offThread { () -> String? in
            let cam = FakeCamera(uniview)
            defer { cam.stop() }
            if case .ok(let d) = CameraLogin.login(cam.device, cam.creds()) { return d.manufacturer }
            return nil
        }
        // Manufacturer "NONE" is what the captured Uniview dome answers:
        // https://github.com/haydenbr/onvif-cloud-server/tree/0d053b9f4ecdfe71eec6bac8a33614de1eef9ac0/examples/acc_unv_192_168_1_104
        #expect(maker == "Uniview", "\(maker ?? "nil")")
    }

    @Test("a maker's name that says nothing is replaced by the scan's, a real one is kept", arguments: ["N/A", "Unknown", "none", "", "Hikvision"])
    func makerPlaceholders(_ given: String) async {
        let maker = await offThread { () -> String? in
            var p = uniview
            p.onvif!.manufacturer = given
            let cam = FakeCamera(p)
            defer { cam.stop() }
            if case .ok(let d) = CameraLogin.login(cam.device, cam.creds()) { return d.manufacturer }
            return nil
        }
        #expect(maker == (given == "Hikvision" ? "Hikvision" : "Uniview"), "\(maker ?? "nil")")
    }

    @Test("a short list of unnamed views is kept as it was: they are listed as View N")
    func fewUnnamedPresets() async {
        let names = await offThread { () -> [String] in
            var p = hikvisionPTZ
            p.onvif!.presets = [.init(token: "1", name: nil), .init(token: "2", name: nil), .init(token: "7", name: "Gate")]
            let cam = FakeCamera(p)
            defer { cam.stop() }
            guard let onv = cam.onvif, case .found(let device, let service, let profile) = PTZProbe.ask(address: "127.0.0.1:\(onv.port)", user: cam.profile.user, password: cam.profile.password),
                  let c = OnvifClient(ip: "127.0.0.1", onvif: device, cam.creds()), let s = URL(string: service) else { return [] }
            return c.presets(service: s, profile: profile).map { $0.name }
        }
        #expect(names == ["View 1", "View 2", "Gate"], "\(names)")
    }

    @Test("a 32-channel recorder is listed whole, in reasonable time")
    func bigRecorder() async {
        let (channels, seconds) = await offThread { () -> (Int, Double) in
            var p = hikvisionNVR
            var streams = [OnvifBehaviour.Stream](), rtsp = [RTSPBehaviour.Stream]()
            for n in 1...32 {
                for (i, q) in [FakeQuality.main, .sub].enumerated() {
                    let token = "Profile_\(n)0\(i + 1)", key = "ch\(n)-\(q.rawValue)"
                    streams.append(.init(token: token, name: q == .main ? "mainStream" : "subStream", sourceToken: "VideoSource_\(n)", reportedEncoding: "H264",
                                         width: q == .main ? 1920 : 704, height: q == .main ? 1080 : 576, fps: 25, rtspKey: key,
                                         uri: "rtsp://{host}:{port}/Streaming/Channels/\(n)0\(i + 1)?transportmode=unicast&profile=\(token)"))
                    rtsp.append(hikStream(key, channel: n * 100 + i + 1, codec: .h264, quality: q, audio: false, profile: token))
                }
            }
            p.onvif!.streams = streams; p.rtsp.streams = rtsp
            let cam = FakeCamera(p)
            defer { cam.stop() }
            let t = Date()
            guard case .ok(let d) = CameraLogin.login(cam.device, cam.creds()) else { return (0, 0) }
            return (d.channels.count, Date().timeIntervalSince(t))
        }
        #expect(channels == 32)
        #expect(seconds < 60, "took \(Int(seconds)) s")
    }
}
