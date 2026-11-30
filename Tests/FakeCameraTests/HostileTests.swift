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
            #expect(status != 200)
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
        #expect(w.closed != nil && w.seconds < 33, "still waiting after \(Int(w.seconds)) s")
        #expect(w.closed?.contains("30 seconds") == true, "\(w.closed ?? "-")")
    }

    /// The pairing of opening and closing tags that `blocks` replaced, kept here as the reference to compare with.
    static func regexBlocks(_ name: String, _ xml: String) -> [(attrs: String, body: String)] {
        let re = try! NSRegularExpression(pattern: "<(?:\\w+:)?" + name + "\\b([^>]*)>(.*?)</(?:\\w+:)?" + name + ">", options: [.dotMatchesLineSeparators])
        return re.matches(in: xml, range: NSRange(xml.startIndex..., in: xml)).compactMap { m in
            guard let a = Range(m.range(at: 1), in: xml), let b = Range(m.range(at: 2), in: xml) else { return nil }
            return (String(xml[a]), String(xml[b]))
        }
    }

    @Test("chunked HTTP bodies are put back together, and a cut-off or odd one does no harm")
    func unchunking() {
        func d(_ s: String) -> Data { Data(s.utf8) }
        let whole = unchunk(d("5\r\nhello\r\n7;ext=1\r\n wörld\r\n0\r\n\r\n"))
        #expect(String(decoding: whole.data, as: UTF8.self) == "hello wörld" && whole.complete)         // sizes count bytes, not characters
        let upper = unchunk(d("A\r\n0123456789\r\n0\r\nX-Trailer: 1\r\n\r\n"))
        #expect(upper.data.count == 10 && upper.complete)
        let cut = unchunk(d("5\r\nhello\r\n6\r\nwor"))
        #expect(String(decoding: cut.data, as: UTF8.self) == "hellowor" && !cut.complete)
        #expect(!unchunk(d("5\r\nhello\r\n0\r\n")).complete)                                           // no closing blank line yet
        #expect(!unchunk(d("zz\r\nhello")).complete)                                                    // not a size
        #expect(!unchunk(d("-5\r\nhello")).complete)
        #expect(!unchunk(d("ffffffffffffffffffff\r\nhello")).complete)                                  // more than any Int
        #expect(!unchunk(d("7fffffffffffffff\r\nhello")).complete)                                      // a size far past the data
        #expect(unchunk(Data()).data.isEmpty)
        #expect(httpAnswerComplete(d("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello")))
        #expect(!httpAnswerComplete(d("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhell")))
        #expect(httpAnswerComplete(d("HTTP/1.1 200 OK\r\ncontent-length: 0\r\n\r\n")))
        #expect(!httpAnswerComplete(d("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n")))                    // headers not over
        #expect(!httpAnswerComplete(d("HTTP/1.1 200 OK\r\n\r\nhello")))                                // says no length: only the close ends it
        #expect(!httpAnswerComplete(d("HTTP/1.1 200 OK\r\nContent-Length: -1\r\n\r\nhello")))
        #expect(httpAnswerComplete(d("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n")))
        #expect(!httpAnswerComplete(d("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n")))
        #expect(!httpAnswerComplete(d("not http at all")))
    }

    @Test("the linear tag scan gives what the regular expression gave, on well-formed and on broken text")
    func blocksAgreeWithRegex() {
        var g = Lcg(s: 99)
        // pieces that make up ONVIF-like text: prefixed and bare tags, look-alike names, unclosed and stray tags, attributes, text
        let pieces = ["<Profiles token=\"a\">", "</Profiles>", "<trt:Profiles token=\"b\" fixed=\"true\">", "</trt:Profiles>", "<tt:Name>x</tt:Name>", "<ProfilesExtra>", "</ProfilesExtra>",
                      "<Profiles/>", "<Profile>", "</Profile>", "<s:Profiles>", "</s:Profiles >", "<Profiles", ">", "<", "</", "text ", "\n", "é", "<a:b:Profiles>", "</a:b:Profiles>",
                      "<Profiles:Profiles>", "</Profiles:Profiles>", "<Profiles token=\"c\" >", "<Profiles>"]
        for round in 0..<3000 {
            var s = ""
            for _ in 0..<Int(g.next()) % 40 { s += pieces[Int(g.next()) % pieces.count] }
            let a = HostileTests.regexBlocks("Profiles", s), b = blocks("Profiles", s)
            #expect(a.count == b.count && zip(a, b).allSatisfy { $0.attrs == $1.attrs && $0.body == $1.body }, "round \(round): \(s)")
        }
    }

    @Test("ONVIF answers that are cut off, empty, enormous or not XML", .timeLimit(.minutes(3)), arguments: ["cut", "empty", "huge", "huge-closed", "oversize", "html", "absurd-clock"])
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
                // the same, 20,000 of them (700 KB) in an answer that ends properly, so that nothing is waiting for more of it
                case "huge-closed": body = "<s:Envelope><s:Body>" + String(repeating: "<Profiles token=\"a\"><Name>x</Name>", count: 20_000) + "</s:Body></s:Envelope>"
                // over the 1 MB that is searched at all
                case "oversize": body = "<s:Envelope><s:Body>" + String(repeating: "<Profiles token=\"a\"></Profiles>", count: 40_000) + "</s:Body></s:Envelope>"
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
            // 300 unclosed <Profiles> elements in an answer that stops short of its end: the four ONVIF calls are each asked three
            // times with 2 s of waiting, as for any cut-off answer (Onvif.swift, `call`), which is about 8 s and not the regex's doing.
            // This took 48 s as the suite was first written; about 39 s of that was the guesses at the stream address, each waiting 3 s
            // for a port that the test's helper did not actually refuse (see `RefusingPort`).
            #expect(seconds < 15, "\(kind) took \(Int(seconds)) s")
        } else if kind == "huge-closed" || kind == "oversize" {
            // 0.7 to 1.2 MB, and each of the four ONVIF calls reads and splits it again, which in a debug build is a few seconds
            // in all; with the lazy pattern this did not end for minutes
            #expect(seconds < 20, "\(kind) took \(Int(seconds)) s")
        } else {
            #expect(seconds < 60, "\(kind) took \(Int(seconds)) s")
        }
    }
}
