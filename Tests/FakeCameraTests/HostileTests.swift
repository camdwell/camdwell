import Foundation
import Testing
@testable import CamKit

// Broken and hostile devices. Each test hands CamKit something a camera should never send and checks two things:
// the caller gets a clean answer (no crash), and gets it within a stated time (no hang). Inputs that can bring the
// whole process down are run in a child process (an "exit test"), so one crash cannot take the other tests with it.

/// Answers DESCRIBE, SETUP and PLAY properly, then returns so the caller can send whatever it likes as "video".
func answerUntilPlay(_ conn: FakeConn, sdp: String) -> Bool {
    while let (head, _) = conn.readMessage(timeout: 10) {
        let first = head.components(separatedBy: "\r\n")[0].split(separator: " ").map(String.init)
        guard first.count >= 2 else { return false }
        let cseq = headerValue("CSeq", head) ?? "0"
        switch first[0] {
        case "DESCRIBE": conn.write("RTSP/1.0 200 OK\r\nCSeq: \(cseq)\r\nContent-Type: application/sdp\r\nContent-Length: \(sdp.utf8.count)\r\n\r\n\(sdp)")
        case "SETUP": conn.write("RTSP/1.0 200 OK\r\nCSeq: \(cseq)\r\nSession: 12345678;timeout=60\r\nTransport: RTP/AVP/TCP;unicast;interleaved=0-1\r\n\r\n")
        case "PLAY": conn.write("RTSP/1.0 200 OK\r\nCSeq: \(cseq)\r\nSession: 12345678\r\n\r\n"); return true
        default: conn.write("RTSP/1.0 200 OK\r\nCSeq: \(cseq)\r\n\r\n")
        }
    }
    return false
}

let minimalSDP = "v=0\r\no=- 0 0 IN IP4 127.0.0.1\r\ns=x\r\nt=0 0\r\nm=video 0 RTP/AVP 96\r\na=rtpmap:96 H264/90000\r\na=control:trackID=0\r\nm=audio 0 RTP/AVP 97\r\na=rtpmap:97 MPEG4-GENERIC/16000/1\r\na=fmtp:97 sizelength=13;indexlength=3\r\na=control:trackID=1\r\n"

/// A small repeatable random source, so a fuzz run that fails can be run again.
struct Lcg {
    var s: UInt64
    mutating func next() -> UInt8 { s = s &* 6364136223846793005 &+ 1442695040888963407; return UInt8(truncatingIfNeeded: s >> 33) }
    mutating func bytes(_ n: Int) -> [UInt8] { (0..<n).map { _ in next() } }
}

/// Body of the exit test: a DESCRIBE answer whose Content-Length is negative.
func runNegativeContentLength() {
    let l = FakeListener { conn in
        guard let (head, _) = conn.readMessage(timeout: 5) else { return }
        conn.write("RTSP/1.0 200 OK\r\nCSeq: \(headerValue("CSeq", head) ?? "1")\r\nContent-Type: application/sdp\r\nContent-Length: -5\r\n\r\n")
        _ = conn.read(timeout: 3)
    }!
    _ = watch("rtsp://127.0.0.1:\(l.port)/x", nil, timeout: 4)
    l.stop()
}

/// Body of the exit test: a proper handshake followed by thousands of malformed RTP packets on both channels.
func runRTPFuzz(codec: String, seed: UInt64) {
    let sdp = minimalSDP.replacingOccurrences(of: "H264", with: codec)
    let l = FakeListener { conn in
        guard answerUntilPlay(conn, sdp: sdp) else { return }
        var g = Lcg(s: seed)
        var out = Data()
        for i in 0..<6000 {
            // lengths cluster around the edges the depacketiser has to guard: empty, header only, just over
            let len = [0, 1, 2, 11, 12, 13, 14, 15, 16, 20, 40, 200][Int(g.next()) % 12]
            var p = g.bytes(len)
            if len > 1, i % 3 == 0 { p[0] = 0x80 | (g.next() & 0x3f); p[1] = (g.next() & 0x80) | 96 }      // often a plausible RTP header
            if len > 13, i % 4 == 0 { p[12] = [24, 28, 96, 98, 0x7c, 0x62][Int(g.next()) % 6] }            // aggregation and fragment headers
            out.append(interleaved(i % 5 == 0 ? 2 : 0, Data(p)))
        }
        conn.write(out)
        _ = conn.read(timeout: 2)
    }!
    let w = watch("rtsp://127.0.0.1:\(l.port)/x", nil, timeout: 6) { _ in false }
    _ = w.frames
    l.stop()
}

@Suite("Malformed and hostile devices")
struct HostileTests {
    @Test("a device that accepts the connection and never answers: the player gives up")
    func silentPlayer() async {
        let w = await offThread { () -> Watched in
            let l = FakeListener { c in while c.read(timeout: 30) != nil {} }!
            defer { l.stop() }
            return watch("rtsp://127.0.0.1:\(l.port)/x", nil, timeout: 25)
        }
        #expect(w.closed != nil, "still waiting after \(Int(w.seconds)) s")
        #expect(w.seconds < 20)
    }

    @Test("a device that accepts the connection and never answers: the login probe gives up")
    func silentProbe() async {
        let (status, seconds) = await offThread { () -> (Int, Double) in
            let l = FakeListener { c in while c.read(timeout: 30) != nil {} }!
            defer { l.stop() }
            let t = Date()
            return (CameraLogin.describe("rtsp://127.0.0.1:\(l.port)/x", nil).status, Date().timeIntervalSince(t))
        }
        #expect(status == 0)
        #expect(seconds < 8)
    }

    @Test("a device silent on both ONVIF and RTSP: logging in to it ends, in bounded time", .timeLimit(.minutes(3)))
    func silentEverything() async {
        let (text, seconds) = await offThread { () -> (String, Double) in
            let a = FakeListener { c in while c.read(timeout: 120) != nil {} }!, b = FakeListener { c in while c.read(timeout: 120) != nil {} }!
            defer { a.stop(); b.stop() }
            let t = Date()
            let o = CameraLogin.login(FoundDevice(ip: "127.0.0.1", onvif: "http://127.0.0.1:\(a.port)/onvif/device_service", rtspPort: Int(b.port)), Credentials(user: "admin", password: "x"))
            var text = "ok"
            switch o { case .ok: break; case .wrongPassword: text = "wrongPassword"; case .noVideo(let w): text = w; case .unreachable: text = "unreachable" }
            return (text, Date().timeIntervalSince(t))
        }
        #expect(text != "ok" && text != "wrongPassword", "\(text)")
        // measured about 55 s: three ONVIF tries of 4 s, then 3 s for each of thirteen stream addresses
        #expect(seconds < 90, "took \(Int(seconds)) s")
    }

    @Test("an SDP shorter than its Content-Length, then a closed connection")
    func truncatedSDP() async {
        let w = await offThread { () -> Watched in
            let l = FakeListener { c in
                guard let (head, _) = c.readMessage(timeout: 5) else { return }
                c.write("RTSP/1.0 200 OK\r\nCSeq: \(headerValue("CSeq", head) ?? "1")\r\nContent-Type: application/sdp\r\nContent-Length: 600\r\n\r\n" + String(minimalSDP.prefix(70)))
            }!
            defer { l.stop() }
            return watch("rtsp://127.0.0.1:\(l.port)/x", nil, timeout: 8)
        }
        #expect(!w.gotPicture)
        #expect(w.closed != nil && w.seconds < 5, "\(w.closed ?? "still open")")
    }

    @Test("an SDP cut off before it names a video codec", arguments: [20, 45, 60, 75])
    func cutSDP(_ keep: Int) async {
        let w = await offThread { () -> Watched in
            let sdp = String(minimalSDP.prefix(keep))
            let l = FakeListener { c in _ = answerUntilPlay(c, sdp: sdp); _ = c.read(timeout: 3) }!
            defer { l.stop() }
            return watch("rtsp://127.0.0.1:\(l.port)/x", nil, timeout: 8)
        }
        #expect(!w.gotPicture)
        #expect(w.closed?.contains("SDP") == true, "\(w.closed ?? "still open")")
        #expect(w.seconds < 5)
    }

    @Test("endless header bytes or plain noise instead of an answer", arguments: ["header", "noise", "dollars", "Rs"])
    func junk(_ kind: String) async {
        let (w, status) = await offThread { () -> (Watched, Int) in
            let l = FakeListener { c in
                guard c.readMessage(timeout: 5) != nil else { return }
                var g = Lcg(s: 7)
                let blob: Data
                switch kind {
                case "header": blob = Data(("RTSP/1.0 200 OK\r\nX-Pad: " + String(repeating: "a", count: 400_000)).utf8)
                case "noise": blob = Data(g.bytes(400_000))
                case "dollars": blob = Data(repeating: 0x24, count: 400_000)        // every byte looks like the start of a media frame
                default: blob = Data(repeating: 0x52, count: 400_000)               // every byte looks like the start of an answer
                }
                c.write(blob)
            }!
            defer { l.stop() }
            let w = watch("rtsp://127.0.0.1:\(l.port)/x", nil, timeout: 20)
            let d = CameraLogin.describe("rtsp://127.0.0.1:\(l.port)/x", nil)
            return (w, d.status)
        }
        #expect(!w.gotPicture)
        #expect(w.closed != nil && w.seconds < 15, "\(kind): \(w.closed ?? "still open") after \(Int(w.seconds)) s")
        if kind == "header" {
            withKnownIssue("CameraLogin.describe takes the status from the first line of whatever arrives and never checks that the headers ended (Sources/CamKit/Login.swift:21-26): a never-ending header with no blank line is read as a good \"200 OK\", so a device sending noise would be listed as a working camera. Suggested fix: require the blank line after the headers before reading the status.") {
                #expect(status != 200)
            }
        } else {
            #expect(status != 200)
        }
    }

    @Test("the connection dropped in the middle of the video")
    func droppedMidPlay() async {
        let w = await offThread { () -> Watched in
            let cam = FakeCamera(genericProfile(codec: .h265, audio: .pcma))
            cam.rtsp.dropAfterFrames = 7
            defer { cam.stop() }
            return watch(cam.url("main"), cam.creds(), timeout: 10) { _ in false }
        }
        #expect(w.frames >= 5 && w.frames <= 7, "\(w.frames) frames")
        #expect(w.closed == "the camera closed the connection", "\(w.closed ?? "still open")")
        #expect(!w.refused)
        #expect(w.seconds < 5)
    }

    @Test("an answer with a negative Content-Length does not bring the program down")
    func negativeContentLength() async {
        await #expect(processExitsWith: .success) { runNegativeContentLength() }
    }

    @Test("a negative or enormous Content-Length ends the stream with a message, at once", arguments: ["-5", "-9223372036854775808", "5000000", "99999999999999999999"])
    func badContentLength(_ length: String) async {
        let w = await offThread { () -> Watched in
            let l = FakeListener { conn in
                guard let (head, _) = conn.readMessage(timeout: 5) else { return }
                conn.write("RTSP/1.0 200 OK\r\nCSeq: \(headerValue("CSeq", head) ?? "1")\r\nContent-Type: application/sdp\r\nContent-Length: \(length)\r\n\r\n")
                _ = conn.read(timeout: 3)
            }!
            defer { l.stop() }
            return watch("rtsp://127.0.0.1:\(l.port)/x", nil, timeout: 8)
        }
        #expect(!w.gotPicture)
        #expect(w.closed != nil && w.seconds < 5, "\(w.closed ?? "still open") after \(Int(w.seconds)) s")
        if length == "5000000" { #expect(w.closed?.contains("too large") == true, "\(w.closed ?? "-")") }
    }

    @Test("thousands of malformed RTP packets do not bring the program down", arguments: [1, 2, 3])
    func rtpFuzzH264(_ seed: Int) async {
        switch seed {
        case 1: await #expect(processExitsWith: .success) { runRTPFuzz(codec: "H264", seed: 1) }
        case 2: await #expect(processExitsWith: .success) { runRTPFuzz(codec: "H264", seed: 2) }
        default: await #expect(processExitsWith: .success) { runRTPFuzz(codec: "H265", seed: 3) }
        }
    }

    @Test("an answer that arrives one byte at a time, for ever, is given up on", .timeLimit(.minutes(2)))
    func slowDrip() async {
        let w = await offThread { () -> Watched in
            let l = FakeListener { c in
                guard c.readMessage(timeout: 5) != nil else { return }
                for ch in "RTSP/1.0 200 OK\r\nCSeq: 1\r\nX-Slow: " + String(repeating: "z", count: 200) { if !c.write(String(ch)) { return }; usleep(500_000) }
            }!
            defer { l.stop() }
            return watch("rtsp://127.0.0.1:\(l.port)/x", nil, timeout: 35) { _ in false }
        }
        // This is a made-up hostile device, not a camera's known behaviour.
        withKnownIssue("RTSPClient has no time limit on the handshake as a whole, only 15 s between bytes (Sources/CamKit/RTSPClient.swift:75): a device that trickles its answer keeps the player \"connecting\" indefinitely") {
            #expect(w.closed != nil, "still waiting after \(Int(w.seconds)) s")
        }
    }

    @Test("ONVIF answers that are cut off, empty, enormous or not XML", .timeLimit(.minutes(3)), arguments: ["cut", "empty", "huge", "html", "absurd-clock"])
    func onvifJunk(_ kind: String) async {
        let (text, seconds) = await offThread { () -> (String, Double) in
            let l = FakeListener { c in
                guard c.readMessage(timeout: 5) != nil else { return }
                let whole = "<?xml version=\"1.0\"?><s:Envelope xmlns:s=\"http://www.w3.org/2003/05/soap-envelope\"><s:Body><GetSystemDateAndTimeResponse><UTCDateTime><Time><Hour>99999999999999999999</Hour><Minute>-7</Minute><Second>61</Second></Time><Date><Year>999999999</Year><Month>13</Month><Day>0</Day></Date></UTCDateTime></GetSystemDateAndTimeResponse></s:Body></s:Envelope>"
                let body: String
                switch kind {
                case "cut": body = String(whole.prefix(150))
                case "empty": body = ""
                case "huge": body = "<s:Envelope><s:Body>" + String(repeating: "<Profiles token=\"a\"><Name>x</Name>", count: 300)
                case "html": body = "<html><body><h1>It works!</h1></body></html>"
                default: body = whole
                }
                c.write("HTTP/1.1 200 OK\r\nContent-Type: application/soap+xml\r\nConnection: close\r\nContent-Length: \(body.utf8.count)\r\n\r\n" + body)
            }!
            let none = RefusingPort()
            defer { l.stop() }
            let t = Date()
            let o = CameraLogin.login(FoundDevice(ip: "127.0.0.1", onvif: "http://127.0.0.1:\(l.port)/onvif/device_service", rtspPort: Int(none.port)), Credentials(user: "admin", password: "x"))
            var text = "ok"
            switch o { case .ok: break; case .wrongPassword: text = "wrongPassword"; case .noVideo(let w): text = "noVideo: " + w; case .unreachable: text = "unreachable" }
            return (text, Date().timeIntervalSince(t))
        }
        #expect(text != "ok" && text != "wrongPassword", "\(kind): \(text)")
        if kind == "huge" {
            // Measured while writing this suite: 4,000 unclosed <Profiles> elements (140 KB) kept the login busy for 115 s.
            // Also measured: 35 KB (1,000 elements) took 51 s; this test sends 10 KB (300) and still takes about 48 s. The cause (a lazy regex retried
            // from every unclosed tag) is read from the code, not profiled.
            withKnownIssue("Onvif.swift:63 blocks(): the regex `<Profiles ...>(.*?)</Profiles>` is tried from every unclosed opening tag and each try scans to the end of the answer, so the work grows much faster than the answer; a broken or hostile device can keep the login busy for minutes. Suggested fix: cap the answer size handed to the regex (e.g. 1 MB is already far above any real answer) and/or split on the closing tag instead of using a lazy regex.") {
                #expect(seconds < 3, "\(kind) took \(Int(seconds)) s")
            }
        } else {
            #expect(seconds < 60, "\(kind) took \(Int(seconds)) s")
        }
    }
}
