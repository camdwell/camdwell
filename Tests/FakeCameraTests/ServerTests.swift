import Foundation
import Testing
@testable import CamKit

/// The server as a whole: the real program is started on a spare port with a folder of its own, a fake camera is
/// added through its web interface, and everything is checked from outside, the way a browser or the phone app
/// meets it. Nothing here reaches into the program.
@Suite("The server, from outside", .serialized)
struct ServerTests {

    /// One running copy of the server.
    final class Running {
        let port: UInt16
        let data: URL
        private var process: Process?
        var cookie = ""

        /// The optimised build: an unoptimised one takes over a minute to hash a password, which no test can wait for.
        /// `./run-fake-camera-tests.sh` builds it first.
        static var binary: String {
            URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent(".build/release/camdwell").path
        }

        /// Extra environment for the server (the health tests hurry its waiting).
        let env: [String: String]

        init?(env: [String: String] = [:]) {
            self.env = env
            guard FileManager.default.isExecutableFile(atPath: Self.binary) else { return nil }
            data = FileManager.default.temporaryDirectory.appendingPathComponent("camdwell-servertest-\(UUID().uuidString)", isDirectory: true)
            port = deadLoopbackPort()
            start()
        }

        func start() {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: Self.binary)
            p.arguments = ["--port", "\(port)", "--data", data.path]
            if !env.isEmpty { p.environment = ProcessInfo.processInfo.environment.merging(env) { _, new in new } }
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try? p.run()
            process = p
            for _ in 0..<100 { if get("/api/state").status == 200 { return }; usleep(100_000) }
        }

        /// Stops it the hard way, as a power cut or a crash would.
        func kill() {
            guard let p = process else { return }
            Foundation.kill(p.processIdentifier, SIGKILL)
            p.waitUntilExit()
            process = nil
        }

        func clean() { kill(); try? FileManager.default.removeItem(at: data) }

        struct Answer { let status: Int; let head: String; let body: Data
            var json: [String: Any] { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:] } }

        /// One request over a plain socket. `limit` stops reading a stream that would never end.
        func ask(_ method: String, _ path: String, json: [String: Any]? = nil, raw: Data? = nil, limit: Int = 4_000_000, seconds: Double = 10, captureCookie: Bool = true) -> Answer {
            let fd = socket(AF_INET, kSockStream, 0)
            guard fd >= 0 else { return Answer(status: 0, head: "", body: Data()) }
            defer { close(fd) }
            var a = sockaddr_in()
            a.sin_family = sa_family_t(AF_INET); a.sin_port = port.bigEndian; a.sin_addr.s_addr = inet_addr("127.0.0.1")
            let ok = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            guard ok == 0 else { return Answer(status: 0, head: "", body: Data()) }
            var tv = timeval(tv_sec: Int(seconds), tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            var out: Data
            if let raw { out = raw } else {
                let body = json.map { (try? JSONSerialization.data(withJSONObject: $0)) ?? Data() } ?? Data()
                var h = "\(method) \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: \(body.count)\r\n"
                if !cookie.isEmpty { h += "Cookie: hs=\(cookie)\r\n" }
                out = Data((h + "\r\n").utf8) + body
            }
            _ = out.withUnsafeBytes { send(fd, $0.baseAddress, out.count, 0) }
            var got = Data()
            var buf = [UInt8](repeating: 0, count: 65536)
            while got.count < limit { let n = recv(fd, &buf, buf.count, 0); if n <= 0 { break }; got.append(contentsOf: buf[0..<n]) }
            guard let cut = got.range(of: Data("\r\n\r\n".utf8)) else { return Answer(status: 0, head: "", body: got) }
            let head = String(decoding: got[..<cut.lowerBound], as: UTF8.self)
            let status = Int(head.split(separator: " ").dropFirst().first ?? "") ?? 0
            if captureCookie, let c = firstGroup("Set-Cookie: hs=([0-9a-f]+)", head) { cookie = c }
            return Answer(status: status, head: head, body: got[cut.upperBound...])
        }
        func get(_ path: String) -> Answer { ask("GET", path) }
        func post(_ path: String, _ json: [String: Any]) -> Answer { ask("POST", path, json: json) }
        func postRaw(_ path: String, _ body: Data) -> Answer {
            let head = "POST \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\n\(cookie.isEmpty ? "" : "Cookie: hs=\(cookie)\r\n")Content-Type: application/json\r\nContent-Length: \(body.count)\r\n\r\n"
            return ask("POST", path, raw: Data(head.utf8) + body)
        }

        /// Asks until `done` says yes, for at most `seconds`.
        func wait(_ seconds: Double = 20, _ path: String, until done: ([String: Any]) -> Bool) -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end { if done(get(path).json) { return true }; usleep(200_000) }
            return false
        }
    }

    static func boxes(_ d: Data) -> [String] {
        var out = [String](), i = d.startIndex
        while i + 8 <= d.endIndex {
            let n = Int(d[i]) << 24 | Int(d[i + 1]) << 16 | Int(d[i + 2]) << 8 | Int(d[i + 3])
            out.append(String(decoding: d[(i + 4)..<(i + 8)], as: UTF8.self))
            guard n >= 8, i + n <= d.endIndex else { break }
            i += n
        }
        return out
    }

    @Test("two first visitors cannot both choose the password, the page says what a browser may load, and a request has to arrive in time", .timeLimit(.minutes(1)))
    func hardening() throws {
        let s = try #require(Running(), "the server has not been built (swift build -c release --product camdwell)")
        defer { s.clean() }
        // six visitors choose a password at the same moment: one of them does, the rest are told it is chosen
        let codes = Counted()
        let g = DispatchGroup()
        for i in 0..<6 {
            g.enter()
            Thread.detachNewThread {
                let body = "{\"password\":\"test-first-\(i)-\(randomToken(6))\"}"
                let a = s.ask("POST", "/api/setup", raw: Data("POST /api/setup HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)".utf8), captureCookie: false)
                codes.add(a.status); g.leave()
            }
        }
        g.wait()
        #expect(codes.all.filter { $0 == 200 }.count == 1 && codes.all.filter { $0 == 409 }.count == 5, "\(codes.all)")

        let page = s.get("/")
        #expect(page.head.contains("Content-Security-Policy: default-src 'self'") && page.head.contains("frame-ancestors 'none'"))
        #expect(!s.get("/favicon.svg").head.contains("Content-Security-Policy"))

        // a request whose head never finishes is let go after ten seconds, not kept for as long as its sender likes
        let began = Date()
        let slow = s.ask("GET", "/", raw: Data("GET / HTTP/1.1\r\nHost: 127".utf8), seconds: 25)
        let took = Date().timeIntervalSince(began)
        #expect(slow.status == 0 && took > 8 && took < 14, "\(slow.status) after \(took) s")
        #expect(s.get("/").status == 200)
    }

    @Test("password rotation revokes every concurrent sign-in with the previous password", .timeLimit(.minutes(1)))
    func concurrentRotation() throws {
        let s = try #require(Running())
        defer { s.clean() }
        let old = randomToken(16), next = randomToken(16)
        try #require(s.post("/api/setup", ["password": old]).status == 200)
        let group = DispatchGroup(), issued = Box(), codes = Counted()
        for _ in 0..<4 {
            group.enter()
            Thread.detachNewThread {
                defer { group.leave() }
                let reply = s.ask("POST", "/api/signin", json: ["password": old], captureCookie: false)
                codes.add(reply.status)
                if let cookie = firstGroup("Set-Cookie: hs=([0-9a-f]+)", reply.head) { issued.add(cookie) }
            }
        }
        usleep(30_000)
        let reset = s.ask("POST", "/api/password", json: ["old": old, "new": next], captureCookie: false)
        group.wait()
        #expect(reset.status == 200)
        #expect(codes.all.allSatisfy { [200, 401, 409].contains($0) })
        #expect(issued.all.count == codes.all.filter { $0 == 200 }.count)
        for cookie in issued.all + [s.cookie] {
            s.cookie = cookie
            #expect(s.get("/api/recording").status == 401)
        }
        s.cookie = ""
        #expect(s.post("/api/signin", ["password": next]).status == 200)
    }

    @Test("the first visitor chooses the password; after that every door needs it", .timeLimit(.minutes(1)))
    func doors() throws {
        let s = try #require(Running(), "the server has not been built (swift build -c release --product camdwell)")
        defer { s.clean() }
        let first = s.get("/api/state")
        #expect(first.json["needsSetup"] as? Bool == true)
        #expect(first.head.contains("X-Content-Type-Options: nosniff") && first.head.contains("X-Frame-Options: DENY"))
        for path in ["/api/recording", "/api/full", "/api/footage", "/api/recordings", "/api/hooks", "/api/events", "/api/detection", "/mux?ids=x", "/live/x.mp4", "/play/x.mp4?t=1", "/audio/x.snd", "/preview/x.jpg?t=1", "/export/x.mp4?from=1&to=2", "/event/x.jpg", "/api/ptz?id=x", "/api/snapshots", "/snapshot/x.jpg"] {
            #expect(s.get(path).status == 401, "\(path) answered without a password")
        }
        for path in ["/api/remove", "/api/recording", "/api/full", "/api/hooks", "/api/recording/delete", "/api/add-address", "/api/password", "/api/import-list", "/api/scan", "/api/snapshots"] {
            #expect(s.post(path, ["id": "x"]).status == 401, "\(path) answered without a password")
        }
        #expect(s.post("/api/setup", ["password": "short"]).status == 400)
        let pw = "test-" + randomToken(8)
        #expect(s.post("/api/setup", ["password": pw]).status == 200)
        let settings = try #require(String(data: Data(contentsOf: s.data.appendingPathComponent("settings.json")), encoding: .utf8))
        #expect(!settings.contains(s.cookie), "the session cookie must not be stored in plaintext")
        #expect(settings.contains("sha256:"), "the stored session should be a one-way digest")
        #expect(!s.cookie.isEmpty)
        #expect(s.post("/api/setup", ["password": "another-" + randomToken(8)]).status == 409)
        #expect(s.get("/api/state").json["signedIn"] as? Bool == true)
        #expect(s.get("/api/recording").status == 200)

        // without the cookie, and with a made-up one, nothing opens
        let mine = s.cookie
        s.cookie = ""
        #expect(s.get("/api/recording").status == 401)
        s.cookie = randomToken(32)
        #expect(s.get("/api/recording").status == 401)
        #expect(s.get("/api/state").json["signedIn"] as? Bool == false)

        // signing out ends that session for good
        s.cookie = mine
        #expect(s.post("/api/signout", [:]).status == 200)
        s.cookie = mine
        #expect(s.get("/api/recording").status == 401)

        // five wrong passwords shut the door for a while, even to the right one
        s.cookie = ""
        for _ in 0..<5 { #expect(s.post("/api/signin", ["password": "wrong-" + randomToken(4)]).status == 401) }
        #expect(s.post("/api/signin", ["password": pw]).status == 429)
    }

    @Test("forwarded HTTPS is trusted only from a configured proxy, and enforcement rejects direct HTTP", .timeLimit(.minutes(1)))
    func trustedHTTPS() throws {
        let plain = try #require(Running(), "the server has not been built (swift build -c release --product camdwell)")
        defer { plain.clean() }
        let plainBody = "{\"password\":\"test-\(randomToken(8))\"}"
        let fakeForwarded = "POST /api/setup HTTP/1.1\r\nHost: 127.0.0.1\r\nX-Forwarded-Proto: https\r\nContent-Length: \(plainBody.utf8.count)\r\n\r\n\(plainBody)"
        let plainAnswer = plain.ask("POST", "/api/setup", raw: Data(fakeForwarded.utf8))
        #expect(plainAnswer.status == 200)
        #expect(!plainAnswer.head.lowercased().contains("; secure"), "an untrusted forwarded header must not set Secure cookies")

        let proxy = try #require(Running(env: ["CAMDWELL_TRUSTED_PROXIES": "127.0.0.1", "CAMDWELL_REQUIRE_HTTPS": "1"]), "the server has not been built (swift build -c release --product camdwell)")
        defer { proxy.clean() }
        #expect(proxy.post("/api/state", [:]).status == 400)
        let body = "{\"password\":\"test-\(randomToken(8))\"}"
        let trusted = "POST /api/setup HTTP/1.1\r\nHost: 127.0.0.1\r\nX-Forwarded-Proto: https\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        let secureAnswer = proxy.ask("POST", "/api/setup", raw: Data(trusted.utf8))
        #expect(secureAnswer.status == 200)
        #expect(secureAnswer.head.lowercased().contains("; secure"))
    }

    @Test("a legacy plaintext session is migrated without signing its browser out", .timeLimit(.minutes(1)))
    func legacySessionMigration() throws {
        let s = try #require(Running(), "the server has not been built (swift build -c release --product camdwell)")
        defer { s.clean() }
        let password = "test-" + randomToken(8)
        #expect(s.post("/api/setup", ["password": password]).status == 200)
        let oldCookie = s.cookie
        let settingsURL = s.data.appendingPathComponent("settings.json")
        var settings = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL)) as? [String: Any])
        var logins = try #require(settings["logins"] as? [[String: Any]])
        logins[0]["token"] = oldCookie
        settings["logins"] = logins
        try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys]).write(to: settingsURL, options: .atomic)
        s.kill()
        s.start()
        s.cookie = oldCookie
        #expect(s.get("/api/recording").status == 200, "the old browser cookie remains valid after migration")
        for name in ["settings.json", "settings.json.bak"] {
            let saved = String(decoding: try Data(contentsOf: s.data.appendingPathComponent(name)), as: UTF8.self)
            #expect(!saved.contains(oldCookie), "\(name) must contain only the session digest")
        }
    }

    @Test("the watching password does not wipe the count of wrong guesses at the owner's", .timeLimit(.minutes(1)))
    func watchingDoesNotWipe() throws {
        let s = try #require(Running(), "the server has not been built (swift build -c release --product camdwell)")
        defer { s.clean() }
        let pw = "test-" + randomToken(8), watch = "watch-" + randomToken(8)
        #expect(s.post("/api/setup", ["password": pw]).status == 200)
        #expect(s.post("/api/viewer", ["current": pw, "password": watch]).status == 200)
        s.cookie = ""
        for _ in 0..<4 { #expect(s.post("/api/signin", ["password": "wrong-" + randomToken(4)]).status == 401) }
        #expect(s.post("/api/signin", ["password": watch]).status == 200)
        s.cookie = ""
        // the fifth wrong guess still counts as the fifth: the door shuts
        #expect(s.post("/api/signin", ["password": "wrong-" + randomToken(4)]).status == 401)
        #expect(s.post("/api/signin", ["password": pw]).status == 429)
    }

    /// A sign-in sent as if through a proxy on this machine, for the address `from`, carrying a device mark when given one.
    private func signIn(_ s: Running, _ pw: String, from: String, device: String = "", header: String = "X-Forwarded-For", remember: Bool = true) -> (status: Int, mark: String?, took: Double) {
        let body = "{\"password\":\"\(pw)\"\(remember ? ",\"remember\":true" : "")}"
        var h = "POST /api/signin HTTP/1.1\r\nHost: 127.0.0.1\r\n\(header): \(from)\r\nContent-Length: \(body.utf8.count)\r\n"
        if !device.isEmpty { h += "Cookie: hd=\(device)\r\n" }
        let began = Date()
        let a = s.ask("POST", "/api/signin", raw: Data((h + "\r\n" + body).utf8), seconds: 20)
        return (a.status, firstGroup("Set-Cookie: hd=([0-9a-f]+)", a.head), Date().timeIntervalSince(began))
    }

    @Test("behind a proxy on this machine each visitor is counted by the address the proxy passes on", .timeLimit(.minutes(1)))
    func proxiedAddresses() throws {
        // a server that trusts no proxy takes no notice of what a caller writes in these headers
        let plain = try #require(Running(), "the server has not been built (swift build -c release --product camdwell)")
        let ppw = "test-" + randomToken(8)
        #expect(plain.post("/api/setup", ["password": ppw]).status == 200)
        for i in 0..<5 { #expect(signIn(plain, "wrong-" + randomToken(4), from: "203.0.113.\(i)").status == 401) }
        #expect(signIn(plain, ppw, from: "198.51.100.99").status == 429)
        plain.clean()

        let s = try #require(Running(env: ["CAMDWELL_TRUSTED_PROXIES": "127.0.0.1"]), "the server has not been built (swift build -c release --product camdwell)")
        defer { s.clean() }
        let pw = "test-" + randomToken(8)
        #expect(s.post("/api/setup", ["password": pw]).status == 200)
        for _ in 0..<5 { #expect(signIn(s, "wrong-" + randomToken(4), from: "203.0.113.7").status == 401) }
        #expect(signIn(s, pw, from: "203.0.113.7").status == 429)
        // someone else behind the same tunnel is not shut out by that guesser
        #expect(signIn(s, pw, from: "198.51.100.20").status == 200)
        #expect(signIn(s, pw, from: "198.51.100.21").status == 200)
        // CF-Connecting-IP is a header any caller can write: it is not believed
        for i in 0..<5 { #expect(signIn(s, "wrong-" + randomToken(4), from: "203.0.113.\(50 + i)", header: "CF-Connecting-IP").status == 401) }
        #expect(signIn(s, pw, from: "198.51.100.23", header: "CF-Connecting-IP").status == 429)
        // an IPv4 address written as IPv6, or with a leading nought, is the same visitor
        for _ in 0..<5 { #expect(signIn(s, "wrong-" + randomToken(4), from: "::ffff:192.0.2.44").status == 401) }
        #expect(signIn(s, pw, from: "192.0.2.044").status == 429)
        #expect(signIn(s, pw, from: "192.0.2.45").status == 200)
        // what a caller wrote into X-Forwarded-For comes before the proxy's own entry, and is not believed
        #expect(signIn(s, pw, from: "198.51.100.22, 203.0.113.7").status == 429)
        // an IPv6 subscriber's whole /64 is one asker
        for i in 0..<5 { #expect(signIn(s, "wrong-" + randomToken(4), from: "2001:db8:1:2::\(i + 1)").status == 401) }
        #expect(signIn(s, pw, from: "2001:db8:1:2:ffff::9").status == 429)
        #expect(signIn(s, pw, from: "2001:db8:1:3::1").status == 200)
    }

    @Test("the owner's own device still gets in quickly while many addresses guess", .timeLimit(.minutes(2)))
    func ownerDeviceLane() throws {
        let s = try #require(Running(env: ["CAMDWELL_TRUSTED_PROXIES": "127.0.0.1"]), "the server has not been built (swift build -c release --product camdwell)")
        defer { s.clean() }
        let pw = "test-" + randomToken(8)
        #expect(s.post("/api/setup", ["password": pw]).status == 200)
        let first = signIn(s, pw, from: "198.51.100.1")
        let mark = try #require(first.mark, "the owner's sign-in gives the device a mark")
        #expect(signIn(s, pw, from: "198.51.100.1", device: mark).mark == nil, "a device that has a mark is not given another")
        #expect(signIn(s, pw, from: "198.51.100.3", remember: false).mark == nil, "a sign-in that does not ask to be remembered gets no mark")
        // forty wrong passwords from eight addresses: every stranger's sign-in is now slowed
        for a in 0..<8 { for _ in 0..<5 { _ = signIn(s, "wrong-" + randomToken(4), from: "203.0.113.\(a + 10)") } }
        let stranger = signIn(s, pw, from: "198.51.100.2")
        #expect(stranger.status == 200 && stranger.took >= 2.9, "\(stranger)")
        // the owner's device is neither slowed nor shut out, even from an address that has used up its tries
        let mine = signIn(s, pw, from: "203.0.113.10", device: mark)
        #expect(mine.status == 200 && mine.took < 2.5, "\(mine)")
        // a made-up mark is worth nothing
        #expect(signIn(s, pw, from: "203.0.113.10", device: String(repeating: "ab", count: 24)).status == 429)
    }

    @Test("rubbish sent at the server is turned away and does not stop it", .timeLimit(.minutes(1)))
    func rubbish() throws {
        let s = try #require(Running(), "the server has not been built (swift build -c release --product camdwell)")
        defer { s.clean() }
        var noise = Data(count: 20_000)
        for i in noise.indices { noise[i] = UInt8.random(in: 0...255) }
        let attempts: [Data] = [
            noise,
            Data("GET / HTTP/1.1\r\n".utf8) + Data(repeating: 0x41, count: 300_000),
            Data("POST /api/setup HTTP/1.1\r\nContent-Length: 99999999999\r\n\r\n{".utf8),
            Data("POST /api/setup HTTP/1.1\r\nContent-Length: -5\r\n\r\n".utf8),
            Data("GET /../../etc/passwd HTTP/1.1\r\n\r\n".utf8),
            Data("GET /event/..%2f..%2fsettings.json.jpg HTTP/1.1\r\n\r\n".utf8),
            Data("\r\n\r\n".utf8),
        ]
        for a in attempts { _ = s.ask("", "", raw: a, seconds: 3) }
        let leak = s.ask("", "", raw: Data("GET /../../etc/passwd HTTP/1.1\r\n\r\n".utf8), seconds: 3)
        #expect(!String(decoding: leak.body, as: UTF8.self).contains("root:"))
        #expect(s.get("/api/state").status == 200)
        #expect(s.get("/nowhere").status != 200)
    }

    @Test("a camera added through the web interface is recorded, plays back, and survives the server being killed", .timeLimit(.minutes(3)))
    func recordsAndRecovers() throws {
        let s = try #require(Running(), "the server has not been built (swift build -c release --product camdwell)")
        defer { s.clean() }
        let cam = FakeCamera(genericProfile(codec: .h264, audio: .pcmu))
        defer { cam.stop() }
        #expect(s.post("/api/setup", ["password": "test-" + randomToken(8)]).status == 200)
        let c = cam.creds()
        let added = s.post("/api/add-address", ["url": cam.url("main"), "user": c.user, "password": c.password, "name": "Fake"])
        #expect(added.status == 200, "\(String(decoding: added.body, as: UTF8.self))")
        var id = ""
        #expect(s.wait(30, "/api/state") { st in
            guard let one = (st["cameras"] as? [[String: Any]])?.first else { return false }
            id = one["id"] as? String ?? ""
            return one["live"] as? Bool == true
        }, "the camera never came live")

        // it is being written to disk, with nothing lost and nothing refused
        #expect(s.wait(30, "/api/recording") { ($0["usedBytes"] as? Int ?? 0) > 20_000 }, "nothing reached the disk")
        let rec = s.get("/api/recording").json
        #expect(rec["available"] as? Bool == true)
        #expect(rec["notice"] as? String == "")
        let health = try #require((rec["health"] as? [[String: Any]])?.first { $0["camera"] as? String == id })
        #expect(health["errors"] as? Int == 0 && health["dropped"] as? Int == 0)
        #expect((health["lastWrite"] as? Double ?? 0) > Date().timeIntervalSince1970 - 10)

        // live and look-back both hand a browser a playable stream
        #expect(Self.boxes(s.ask("GET", "/live/\(id).mp4", limit: 30_000).body).prefix(2) == ["ftyp", "moov"])
        usleep(3_000_000)
        let moment = Date().timeIntervalSince1970 - 2
        let play = s.ask("GET", "/play/\(id).mp4?t=\(moment)", limit: 30_000)
        #expect(play.status == 200)
        let b = Self.boxes(play.body)
        #expect(b.prefix(2) == ["ftyp", "moov"] && b.contains("moof") && b.contains("mdat"), "look-back sent \(b.prefix(6))")
        // a viewer that keeps its own clock asks for each picture's true length: still a whole stream
        let whole = s.ask("GET", "/play/\(id).mp4?t=\(moment)&gaps=1", limit: 30_000)
        let wb = Self.boxes(whole.body)
        #expect(whole.status == 200 && wb.prefix(2) == ["ftyp", "moov"] && wb.contains("moof") && wb.contains("mdat"), "look-back with true lengths sent \(wb.prefix(6))")
        let preview = s.ask("GET", "/preview/\(id).jpg?t=\(moment)", limit: 2_000_000)
        if MP4WriterTests.ffprobe != nil {
            #expect(preview.status == 200 && preview.body.prefix(2) == Data([0xff, 0xd8]) && preview.head.contains("Content-Type: image/jpeg"))
        } else {
            #expect(preview.status == 503)
        }
        #expect(s.ask("GET", "/audio/\(id).snd?t=\(moment)", limit: 2_000, seconds: 5).status == 200)

        // the plug is pulled; started again, what was recorded before still plays and recording carries on
        s.kill()
        s.start()
        let again = s.ask("GET", "/play/\(id).mp4?t=\(moment)", limit: 30_000)
        #expect(again.status == 200)
        #expect(Self.boxes(again.body).contains("moof"), "what was recorded before the kill no longer plays")
        let before = s.get("/api/recording").json["usedBytes"] as? Int ?? 0
        #expect(s.wait(40, "/api/recording") { ($0["usedBytes"] as? Int ?? 0) > before + 20_000 }, "recording did not carry on after the restart")
        let after = s.get("/api/recording").json
        #expect(((after["health"] as? [[String: Any]])?.first { $0["camera"] as? String == id }?["errors"] as? Int) == 0)

        // moments and speeds that are not numbers are turned away without harm
        for q in ["t=nan", "t=inf", "t=-1", "t=1e13", "t=1e300", "t=\(moment)&rate=nan", "t=\(moment)&rate=inf", "t=\(moment)&gaps=nan", "t=\(moment)&gaps=1e300"] {
            _ = s.ask("GET", "/play/\(id).mp4?\(q)", limit: 4_000, seconds: 3)
            _ = s.ask("GET", "/audio/\(id).snd?\(q)", limit: 2_000, seconds: 3)
            _ = s.ask("GET", "/mux?ids=\(id)&\(q)", limit: 4_000, seconds: 3)
        }
        // the sound enhancer's amounts, sensible and not: sound still comes and nothing falls over
        for q in ["enh=15,25,70,45,50", "enh=nan,inf,-5,1e300,x", "enh=nan,nan,nan,nan,nan", "enh=1,2", "enh="] {
            #expect(s.ask("GET", "/audio/\(id).snd?\(q)", limit: 2_000, seconds: 5).status == 200, "sound asked with \(q)")
        }
        #expect(s.get("/api/state").status == 200, "a nonsense moment or speed stopped the server")

        // deleting the recording really empties the disk: what was there before is gone, and it then fills again
        let folder = s.data.appendingPathComponent("recordings/\(id)")
        func sizes() -> Int { ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? [])
            .filter { $0.pathExtension == "bin" }.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) } }
        let had = sizes()
        #expect(had > 40_000)
        #expect(s.post("/api/recording/delete", [:]).status == 200)
        #expect(sizes() < had / 2, "the recording was not deleted")
        #expect(s.wait(40, "/api/recording") { _ in sizes() > 20_000 }, "recording did not start again after the delete")

        // removing the camera stops it being recorded
        #expect(s.post("/api/remove", ["id": id]).status == 200)
        #expect((s.get("/api/state").json["cameras"] as? [[String: Any]])?.isEmpty == true)
        usleep(1_500_000)
        let stopped = sizes()
        usleep(2_500_000)
        #expect(sizes() == stopped, "a removed camera was still being written to disk")
    }
    @Test("Manual RTSP Basic authentication requires per-camera consent and survives restart")
    func manualBasic() throws {
        let s = try #require(Running())
        defer { s.clean() }
        let cam = FakeCamera(eufy)
        defer { cam.stop() }
        let pw = "test-" + randomToken(16)
        #expect(s.post("/api/setup", ["password":pw]).status == 200)
        let c = cam.creds()
        var entry: [String:Any] = ["url":cam.url("main"),"user":c.user,"password":c.password]
        #expect(s.post("/api/add-address",entry).status == 400)
        #expect(cam.rtsp.stats.loginAttempts == 0)
        entry["allowBasic"] = true
        #expect(s.post("/api/add-address",entry).status == 200)
        for attempt in 0...1 {
            if attempt == 1 {
                s.kill(); s.start()
                #expect(s.post("/api/signin",["password":pw]).status == 200)
            }
            #expect(s.wait(20, "/api/state") { state in
                (state["cameras"] as? [[String:Any]])?.first?["live"] as? Bool == true
            })
        }
    }

    @Test("An NVIDIA request on a CPU-only Mac falls back to decoded pictures", .enabled(if: DetectorTests.ffmpeg != nil))
    func nvidiaFallback() throws {
        #if os(macOS)
        let s = try #require(Running(env:["CAMDWELL_DECODER":"nvidia"]))
        defer { s.clean() }
        let cam = FakeCamera(genericProfile(codec:.h264,audio:.none))
        defer { cam.stop() }
        #expect(s.post("/api/setup",["password":"test-"+randomToken(8)]).status == 200)
        let c = cam.creds()
        #expect(s.post("/api/add-address", ["url":cam.url("main"),"user":c.user,"password":c.password,"name":"Fixture"]).status == 200)
        #expect(s.wait(45, "/api/detection") { info in
            let a = info["acceleration"] as? [String:Any]
            return a?["requested"] as? Bool == true && a?["active"] as? Int == 0 &&
                a?["fallback"] as? Int == 1 && (info["looked"] as? Int ?? 0) > 0
        })
        #endif
    }
    @Test("Live bounds require a login, conversion is allowlisted, RTSP format claims are checked")
    func videoChoices() throws {
        let s = try #require(Running())
        defer { s.clean() }
        #expect(s.get("/api/live-boxes").status == 401)
        #expect(s.post("/api/setup", ["password":"test-"+randomToken(8)]).status == 200)
        #expect(s.get("/api/live-boxes").json["cameras"] as? [String:String] == [:])
        let cam = FakeCamera(genericProfile(codec:.h264,audio:.none))
        defer { cam.stop() }
        let c = cam.creds()
        var request = ["url":cam.url("main"),"user":c.user,"password":c.password,"format":"h265"]
        #expect(s.post("/api/add-address", request).status == 400)
        request["format"] = "h264"
        #expect(s.post("/api/add-address", request).status == 200)
        #expect(s.post("/api/add-address", ["format":"mjpeg","url":"file:///example"]).status == 400)
        #expect(s.post("/api/add-address", ["format":"mjpeg","url":"http://example.invalid/"]).status == 400)
        // a login over plain HTTP is taken only from someone who was told so and agreed
        var jpeg: [String: Any] = ["format":"mjpeg","url":"http://127.0.0.1:9/video","user":"someone","password":"something"]
        #expect(s.post("/api/add-address", jpeg).status == 400)
        jpeg["allowBasic"] = true
        // such a camera is only taken where FFmpeg is there to turn its pictures into video
        #expect(s.post("/api/add-address", jpeg).status == (DetectorTests.ffmpeg == nil ? 400 : 200))
        #expect(s.get("/live/no-camera.mp4?format=unknown").status == 400)
        // an impossible port is refused, and the server is still there afterwards
        let list: [[String: Any]] = [["mainURL":"rtsp://127.0.0.1:99999/a"],["mainURL":"rtsp://127.0.0.1:9/b","subURL":"rtsp://127.0.0.1:70000/b"]]
        let sent = try JSONSerialization.data(withJSONObject: list)
        #expect(s.postRaw("/api/import-list", sent).json["skipped"] as? Int == 2)
        #expect(s.get("/api/state").status == 200)
    }
    @Test("Optional YAML controls only the selected settings and never overwrites the web values")
    func localYAML() throws {
        let s = try #require(Running())
        defer { s.clean() }
        let path = s.data.appendingPathComponent("config.yaml")
        #expect(s.get("/api/config").status == 401)
        #expect(s.post("/api/setup", ["password":"test-"+randomToken(8)]).status == 200)
        #expect(s.post("/api/recording", ["days":7]).status == 200)
        #expect(s.get("/api/config").json["present"] as? Bool == false)
        let sample = s.get("/api/config/example")
        #expect(sample.status == 200 && sample.head.contains("config.example.yaml"))
        s.kill()
        try """
        recording:
          days: 12 # nonstandard choice
          full_days: 14
        motion:
          enabled: false
          sensitivity: high
        snapshots:
          days: 22
          max_gb: 0.5
        """.write(to:path, atomically:true, encoding:.utf8)
        s.start()
        #expect(s.get("/api/recording").json["days"] as? Int == 12)
        #expect(s.get("/api/full").json["days"] as? Int == 14)
        #expect(s.get("/api/detection").json["on"] as? Bool == false)
        #expect(s.get("/api/detection").json["sensitivity"] as? String == "high")
        #expect(s.get("/api/snapshots").json["gb"] as? Double == 0.5)
        #expect(s.post("/api/recording",["days":2]).status == 409)
        #expect(s.post("/api/full",["days":2]).status == 409)
        #expect(s.post("/api/snapshots",["gb":1]).status == 409)
        #expect(s.post("/api/detection",["on":true]).status == 409)
        #expect(s.post("/api/recording",["on":false]).status == 200)
        s.kill()
        try sample.body.write(to:path)
        s.start()
        #expect(s.get("/api/recording").json["days"] as? Int == 7)
        #expect(s.get("/api/recording").json["on"] as? Bool == false)
        #expect(s.get("/api/detection").json["on"] as? Bool == true)
    }
    @Test("API keys are metadata only and revocation stops both MCP and REST")
    func clientTokens() throws {
        let s = try #require(Running())
        defer { s.clean() }
        let password = "test-"+randomToken(8)
        #expect(s.post("/api/setup", ["password":password]).status == 200)
        let answer = s.post("/api/clients", ["name":"test","days":1])
        guard let token = answer.json["token"] as? String,
              let id = (answer.json["clients"] as? [[String:Any]])?.first?["id"] as? String else {
            Issue.record("Token not issued"); return
        }
        func check(_ path:String,_ rpc:String = "") -> Running.Answer {
            let method = rpc.isEmpty ? "GET" : "POST"
            let raw = "\(method) \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(token)\r\nContent-Type: application/json\r\nContent-Length: \(rpc.utf8.count)\r\n\r\n\(rpc)"
            return s.ask(method,path,raw:Data(raw.utf8))
        }
        let files = try Data(contentsOf:s.data.appendingPathComponent("settings.json"))
        let hidden = files.range(of:Data(token.utf8)) == nil && s.get("/api/clients").body.range(of:Data(token.utf8)) == nil
        #expect(hidden)
        for path in ["cameras","events","recordings"] { #expect(check("/api/v1/"+path).status == 200) }
        #expect(check("/api/clients").status == 401)
        #expect(check("/api/v1/admin").status == 403)
        let initRPC = #"{"jsonrpc":"2.0","id":1,"method":"initialize"}"#
        #expect(check("/mcp",initRPC).json["result"] != nil)
        #expect(check("/mcp",#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#).status == 202)
        #expect(check("/mcp",#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#).json["result"] != nil)
        #expect(check("/mcp",#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"events"}}"#).json["result"] != nil)
        #expect(check("/mcp",#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"delete"}}"#).json["error"] != nil)
        #expect(s.post("/api/clients",["revoke":id]).status == 200)
        #expect(check("/api/v1/events").status == 401)
        #expect(check("/mcp",initRPC).status == 401)
        // a changed password ends every token as well as every sign-in
        let second = s.post("/api/clients", ["name":"again","days":1])
        let other = try #require(second.json["token"] as? String)
        func asks() -> Int { s.ask("GET","/",raw:Data("GET /api/v1/cameras HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(other)\r\n\r\n".utf8)).status }
        #expect(asks() == 200)
        // a change that cannot be saved is refused and not half made (root may write anywhere, so not as root)
        if geteuid() != 0 {
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: s.data.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: s.data.path) }
            #expect(s.post("/api/password", ["old":password,"new":"test-"+randomToken(8)]).status == 500)
            #expect(s.post("/api/clients", ["revoke":second.json["id"] as? String ?? "none"]).status == 500)
            #expect(asks() == 200 && s.get("/api/state").json["signedIn"] as? Bool == true)
        }
        #expect(s.post("/api/password", ["old":password,"new":"test-"+randomToken(8)]).status == 200)
        #expect(asks() == 401)
    }
    @Test("A hook starts buffered recording and the recording stops after the tail", .timeLimit(.minutes(2)))
    func bufferedHookRecording() throws {
        let s = try #require(Running(), "the server has not been built (swift build -c release --product camdwell)")
        defer { s.clean() }
        var profile = genericProfile(codec: .h265, audio: .aac)
        profile.rtsp.realTimeFrames = true
        let cam = FakeCamera(profile)
        defer { cam.stop() }
        #expect(s.post("/api/setup", ["password": "test-" + randomToken(8)]).status == 200)
        let c = cam.creds()
        #expect(s.post("/api/add-address", ["url": cam.url("main"), "user": c.user, "password": c.password, "name": "Back/Yard"]).status == 200)
        var id = ""
        #expect(s.wait(30, "/api/state") { st in
            id = ((st["cameras"] as? [[String: Any]])?.first?["id"] as? String) ?? ""
            return !id.isEmpty
        })
        #expect(s.post("/api/detection", ["on":false]).status == 200)
        let made = s.post("/api/hooks", ["add":["camera":id,"label":"person","snapshot":false]])
        let rule = try #require((made.json["rules"] as? [[String:Any]])?.first)
        let token = try #require(rule["token"] as? String)
        let path = try #require(made.json["path"] as? String)
        let plan: [String:Any] = ["week":String(repeating:"e",count:336),"before":6,"after":3,"zones":[]]
        #expect(s.post("/api/record-plan", ["camera":id,"plan":plan]).status == 200)
        let folder = s.data.appendingPathComponent("share")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        #expect(s.post("/api/full", ["folder":folder.path,"cameras":[id:["gb":1.0]]]).status == 200)
        func spans() -> [[Double]] {
            let cams = s.get("/api/footage").json["cameras"] as? [[String:Any]]
            return cams?.first(where: { $0["id"] as? String == id })?["full"] as? [[Double]] ?? []
        }
        try #require(s.wait(25, "/api/full") { info in
            (info["cameras"] as? [[String:Any]])?.first?["status"] as? String == "Waiting for event"
        })
        Thread.sleep(forTimeInterval: 6)
        #expect(spans().isEmpty)
        let time = Date().timeIntervalSince1970
        let ok = s.get(path + "?token=" + token).json["success"] as? Bool
        #expect(ok == true)
        Thread.sleep(forTimeInterval: 6)
        let span = try #require(spans().first)
        #expect(span[0] >= time-6.5 && span[0] < time)
        #expect(span[1] >= time+2 && span[1] < time+4, "the recording ended \(span[1] - time) s after the event")
        let play = s.ask("GET", "/play/\(id).mp4?t=\(time)&q=full", limit: 30_000, seconds: 10)
        #expect(play.status == 200)
        #expect(play.body.range(of: Data("moof".utf8)) != nil)
        Thread.sleep(forTimeInterval: 2)
        #expect(spans().first == span)
    }
    @Test("Reconnect a silent full recording stream before the old 30 second timeout")
    func silentFullReconnect() throws {
        let s = try #require(Running(), "the server has not been built (swift build -c release --product camdwell)")
        defer { s.clean() }
        let cam = FakeCamera(genericProfile(codec: .h265, audio: .aac))
        cam.rtsp.silenceAfterFrames = 55
        cam.rtsp.streamSeconds = 45
        defer { cam.stop() }
        #expect(s.post("/api/setup", ["password": "test-" + randomToken(8)]).status == 200)
        let c = cam.creds()
        #expect(s.post("/api/add-address", ["url": cam.url("main"), "user": c.user, "password": c.password, "name": "Back/Yard"]).status == 200)
        var id = ""
        #expect(s.wait(30, "/api/state") { st in
            id = ((st["cameras"] as? [[String: Any]])?.first?["id"] as? String) ?? ""
            return !id.isEmpty
        })
        let folder = s.data.appendingPathComponent("share")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(s.post("/api/full", ["folder":folder.path, "days":2.0, "cameras":[id:["gb":5.0]]]).status == 200)
        func bytes() -> Int {
            let cameras = s.get("/api/full").json["cameras"] as? [[String:Any]]
            return cameras?.first?["bytes"] as? Int ?? 0
        }
        Thread.sleep(forTimeInterval: 7)
        let first = bytes()
        #expect(first > 0)
        let deadline = Date().addingTimeInterval(11)
        while Date() < deadline && bytes() <= first { usleep(200_000) }
        #expect(bytes() > first)
    }

    @Test("a camera that keeps changing its picture rate stays in one full-quality file, with no picture lost", .timeLimit(.minutes(2)))
    func changingRateStaysInOneFile() throws {
        let s = try #require(Running(), "the server has not been built (swift build -c release --product camdwell)")
        defer { s.clean() }
        let cam = FakeCamera(genericProfile(codec: .h265, audio: .aac))
        cam.rtsp.alterRateEvery = 25                       // in the middle of a group of ten: the change comes with the next complete picture
        cam.rtsp.streamSeconds = 60
        defer { cam.stop() }
        #expect(s.post("/api/setup", ["password": "test-" + randomToken(8)]).status == 200)
        let c = cam.creds()
        #expect(s.post("/api/add-address", ["url": cam.url("main"), "user": c.user, "password": c.password, "name": "Back/Yard"]).status == 200)
        var id = ""
        #expect(s.wait(30, "/api/state") { st in
            id = ((st["cameras"] as? [[String: Any]])?.first?["id"] as? String) ?? ""
            return !id.isEmpty
        })
        let folder = s.data.appendingPathComponent("share")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(s.post("/api/full", ["folder": folder.path, "days": 2.0, "cameras": [id: ["gb": 5.0]]]).status == 200)
        func files() -> [URL] {
            let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)
            return (e?.compactMap { $0 as? URL } ?? []).filter { $0.pathExtension == "mp4" }
        }
        try #require(s.wait(30, "/api/full") { _ in !files().isEmpty }, "no full-quality file appeared")
        Thread.sleep(forTimeInterval: 8)                                        // a dozen changes of rate
        #expect(files().count == 1, "\(files().map(\.lastPathComponent).sorted())")
        #expect(s.post("/api/full", ["cameras": [:] as [String: Any]]).status == 200)
        usleep(1_500_000)
        // the changed settings really are in the file, and every picture of it can be decoded
        let file = try #require(files().first), d = try Data(contentsOf: file)
        #expect(d.range(of: FakeClip.load(.h265, .main).otherRate) != nil)
        if let p = MP4WriterTests.probe(file) {
            #expect(p.errors.isEmpty && (p.packets.first ?? 0) > 250, "\(p.packets) \(p.errors)")
        }
        if let tool = MP4WriterTests.ffprobe.map({ URL(fileURLWithPath: $0).deletingLastPathComponent().appendingPathComponent("ffmpeg") }),
           FileManager.default.isExecutableFile(atPath: tool.path) {
            let p = Process(), err = Pipe()
            p.executableURL = tool; p.arguments = ["-v", "error", "-i", file.path, "-map", "0:v", "-fps_mode", "passthrough", "-enc_time_base", "1:90000", "-f", "null", "-"]   // times as they are, not rounded to the named rate
            p.standardError = err; p.standardOutput = FileHandle.nullDevice
            try p.run()
            let said = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            p.waitUntilExit()
            #expect(p.terminationStatus == 0 && said.isEmpty, "\(said.prefix(400))")
        }
    }

    @Test("full-quality recording: switched on for a camera, ordinary MP4 files appear; a share that is not there is refused", .timeLimit(.minutes(3)))
    func fullQuality() throws {
        let s = try #require(Running(), "the server has not been built (swift build -c release --product camdwell)")
        defer { s.clean() }
        let cam = FakeCamera(genericProfile(codec: .h265, audio: .aac))
        defer { cam.stop() }
        #expect(s.post("/api/setup", ["password": "test-" + randomToken(8)]).status == 200)
        let c = cam.creds()
        #expect(s.post("/api/add-address", ["url": cam.url("main"), "user": c.user, "password": c.password, "name": "Back/Yard"]).status == 200)
        var id = ""
        #expect(s.wait(30, "/api/state") { st in
            id = ((st["cameras"] as? [[String: Any]])?.first?["id"] as? String) ?? ""
            return !id.isEmpty
        })
        #expect(s.get("/api/full").json["on"] as? Bool == false)                // off until a folder is chosen
        let page = String(decoding: s.get("/").body, as: UTF8.self)
        #expect(page.contains("Full-quality recording") && page.contains("/api/full"))
        // monitor mode and the floating camera are in the page, and the page's rules are the apps' own (MonitorMode)
        #expect(page.contains("function monitorPanel()") && page.contains("id=\"bigFloat\"") && page.contains("id=\"mondim\""))
        #expect(page.contains("turns:[\(MonitorMode.turns.map(String.init).joined(separator: ","))],hideAfter:\(Int(MonitorMode.hideAfter)),touchHold:\(Int(MonitorMode.touchHold)),touchLight:\(Int(MonitorMode.touchLight)),"))
        // the page names its small picture, and the server hands it over to a browser that has not signed in
        #expect(page.contains("href=\"/favicon.svg\""))
        for path in ["/favicon.svg", "/favicon.ico"] {
            let icon = s.ask("GET", path, raw: Data("GET \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".utf8))   // no cookie
            #expect(icon.status == 200 && String(decoding: icon.body, as: UTF8.self).hasPrefix("<svg"), "\(path)")
        }
        // Settings can say which model is in use: nothing while recognition is off
        #expect((s.get("/api/detection").json["recognise"] as? [String: Any])?["model"] as? String == "")

        // a folder that is not there is not made: a share has to be connected first
        let folder = s.data.appendingPathComponent("share")
        #expect(s.post("/api/full", ["folder": folder.path, "cameras": [id: [:] as [String: Any]]]).status == 400)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        let plan: [String:Any] = ["week": String(repeating: "c", count: 336), "before": 5, "after": 20, "zones": []]
        #expect(s.post("/api/record-plan", ["camera": id, "plan": plan]).status == 200)
        #expect(s.post("/api/record-plan", ["camera": id, "plan": ["week":"x"]]).status == 400)
        let savedPlan = s.get("/api/record-plan").json["plans"] as? [String:[String:Any]]
        #expect(savedPlan?[id]?["before"] as? Int == 5)
        #expect(s.post("/api/full", ["folder": "relative/path"]).status == 400)

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let on = s.post("/api/full", ["folder": folder.path, "days": 2.0, "cameras": [id: ["gb": 5.0], "no-such-camera": [:] as [String: Any]]])
        #expect(on.status == 200, "\(String(decoding: on.body, as: UTF8.self))")
        #expect((on.json["cameras"] as? [[String: Any]])?.count == 1)

        // the file is named for the camera (made safe for a folder) and is being added to
        var file: URL?
        #expect(s.wait(40, "/api/full") { j in
            guard let one = (j["cameras"] as? [[String: Any]])?.first, (one["bytes"] as? Int ?? 0) > 30_000 else { return false }
            let dir = folder.appendingPathComponent("Back-Yard")
            for day in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
                let all = ((try? FileManager.default.contentsOfDirectory(at: day, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "mp4" }
                guard all.count == 1 else { return false }                  // one camera, one stretch of time: one file, not a trail of them
                file = all.first
            }
            return file != nil
        }, "no full-quality file appeared")
        let full = s.get("/api/full").json
        #expect(full["available"] as? Bool == true && full["notice"] as? String == "")
        #expect((full["totalBytes"] as? Int ?? 0) > 0)
        #expect(full["sameDisk"] as? Bool == true)                             // the test's folder is on the server's own disk, and the page is told
        // what is in the file can be looked back at, when asked for by name
        let look = s.ask("GET", "/play/\(id).mp4?t=\(Date().timeIntervalSince1970)&q=full", limit: 30_000, seconds: 15)
        #expect(look.status == 200, "\(String(decoding: look.body.prefix(200), as: UTF8.self))")
        #expect(look.body.count > 8 && String(decoding: look.body.dropFirst(4).prefix(4), as: UTF8.self) == "ftyp")
        #expect(look.body.range(of: Data("moof".utf8)) != nil)
        // and the page is told where there is footage to look back at
        let foot = s.get("/api/footage").json["cameras"] as? [[String: Any]] ?? []
        let mine = foot.first { $0["id"] as? String == id }?["full"] as? [[Double]] ?? []
        #expect(mine.count == 1 && (mine.first?.count == 2) && (mine.first?[1] ?? 0) > (mine.first?[0] ?? 0))
        #expect(page.contains("/api/footage"))
        // and the same footage as rows for the table of recordings: which camera, which recording, from when to when, how big
        let listed = s.get("/api/recordings").json
        let rows = (listed["rows"] as? [[String: Any]] ?? []).filter { $0["camera"] as? String == id && $0["quality"] as? String == "full" }
        #expect(rows.count == 1 && listed["more"] as? Bool == false && listed["events"] is [String: Any])
        if let row = rows.first, let span = mine.first {
            #expect(row["start"] as? Double == span[0] && (row["end"] as? Double ?? 0) > span[0] && (row["bytes"] as? Int ?? 0) > 0)
        }
        #expect((s.get("/api/recordings?camera=nobody").json["rows"] as? [Any])?.isEmpty == true)
        #expect(s.get("/api/recordings?from=5&to=1").status == 400 && s.get("/api/recordings?from=0&to=9000000").status == 400)
        #expect(page.contains("/api/recordings") && page.contains("datetime-local"))
        // and when the file holds sound, looking back there has sound (from whichever recording holds the moment)
        if let span = mine.first, let file, let head = try? FileHandle(forReadingFrom: file).read(upToCount: 4000),
           ["ulaw", "alaw", "mp4a"].contains(where: { head.range(of: Data($0.utf8)) != nil }) {
            let snd = s.ask("GET", "/audio/\(id).snd?t=\(span[0] + 0.5)", limit: 2_000, seconds: 8)
            #expect(snd.status == 200 && snd.body.count >= 1000, "\(snd.status) \(snd.body.count)")
        }
        #expect(s.get("/preview/\(id).jpg?t=nan").status == 400)
        #expect(s.get("/preview/\(id).jpg?t=1").status == 404)
        if let span = mine.first, MP4WriterTests.ffprobe != nil {
            let thumb = s.get("/preview/\(id).jpg?t=\(span[0]+0.5)")
            #expect(thumb.status == 200)
            #expect(thumb.head.contains("X-Start:") && thumb.head.contains("no-store"))
            #expect(thumb.body.starts(with: [0xff, 0xd8]))
        }
        // and a stretch of it can be taken away as a file
        if let span = mine.first {
            let clip = s.ask("GET", "/export/\(id).mp4?from=\(span[0])&to=\(span[0] + 600)", limit: 4_000_000, seconds: 15)
            #expect(clip.status == 200, "\(String(decoding: clip.body.prefix(200), as: UTF8.self))")
            #expect(clip.head.contains("attachment; filename="))
            #expect(String(decoding: clip.body.dropFirst(4).prefix(4), as: UTF8.self) == "ftyp" && clip.body.range(of: Data("moof".utf8)) != nil)
            // a converted one says when it is whole: a file cut short does not look finished
            let path = "/export/\(id).mp4?from=\(span[0])&to=\(span[0] + 3)&format=h264"
            if DetectorTests.ffmpeg != nil {
                #expect(s.get(path + "&check=1").json["ok"] as? Bool == true)
                let made = s.ask("GET", path, limit: 40_000_000, seconds: 40)
                #expect(made.status == 200 && made.head.lowercased().contains("transfer-encoding: chunked"))
                #expect(made.body.range(of: Data("ftyp".utf8)) != nil && made.body.suffix(7) == Data("\r\n0\r\n\r\n".utf8))
            } else { #expect(s.get(path + "&check=1").status == 503) }
            #expect(s.get("/export/\(id).mp4?from=\(span[0])&to=\(span[0] + 4000)").status == 400)
            #expect(s.get("/export/\(id).mp4?from=1000&to=1060").status == 404)
            #expect(s.get("/export/nobody.mp4?from=1000&to=1060").status == 404)
        }
        // once found, the folder is remembered as used: an empty folder at that path later is not taken for it
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: s.data.appendingPathComponent("settings.json"))) as? [String: Any]
        #expect((saved?["fullFoldersUsed"] as? [String])?.contains(folder.path) == true)
        let one = try #require((full["cameras"] as? [[String: Any]])?.first)
        #expect(one["errors"] as? Int == 0 && one["dropped"] as? Int == 0 && one["gb"] as? Double == 5)
        let u = try #require(file)
        #expect(Self.boxes(try Data(contentsOf: u)).prefix(3) == ["ftyp", "moov", "moof"])
        if let p = MP4WriterTests.probe(u) {
            #expect(p.streams.first?.hasPrefix("video,hevc,") == true && p.streams.count == 2, "\(p.streams) \(p.errors)")
            #expect((p.packets.first ?? 0) > 10)
        }

        // the server is killed and started again: it carries on in the same folder, in a new file
        s.kill()
        s.start()
        #expect(s.wait(40, "/api/full") { ((($0["cameras"] as? [[String: Any]])?.first)?["files"] as? Int ?? 0) >= 2 }, "recording did not take up again after a restart")

        // switched off for the camera: its connection is let go and nothing more is written
        #expect(s.post("/api/full", ["cameras": [:] as [String: Any]]).status == 200)
        usleep(1_500_000)
        func total() -> Int {
            var n = 0
            let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey])
            while let f = e?.nextObject() as? URL { n += (try? f.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0 }
            return n
        }
        let stopped = total()
        usleep(2_500_000)
        #expect(total() == stopped)
    }
    @Test("Home Assistant webhook is write-only and sends JSON to a local test receiver")
    func homeAssistantWebhook() throws {
        let s = try #require(Running())
        defer { s.clean() }
        let told = Box()
        let listener = try #require(FakeListener { c in
            guard let m = c.readMessage(timeout: 5) else { return }
            told.add(String(decoding: m.body, as: UTF8.self))
            c.write("HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
        })
        defer { listener.stop() }
        #expect(s.post("/api/setup", ["password": "test-" + randomToken(8)]).status == 200)
        let api = "/api/home-assistant"
        let url = "http://127.0.0.1:\(listener.port)/api/webhook/" + randomToken(16)
        #expect(s.post(api, ["action":"save","address":url+"?invalid=1"]).status == 400)
        let answer = s.post(api, ["action":"save","address":url])
        #expect(answer.status == 200)
        let hidden = !String(decoding:s.get(api).body,as:UTF8.self).contains("/api/webhook/")
        #expect(hidden)
        #expect(s.post(api,["action":"test"]).status == 200)
        #expect(told.wait(10) { $0.contains { $0.contains("\"kind\":\"test\"") && $0.contains("\"source\":\"camdwell\"") } })
        #expect(s.post(api,["action":"disconnect"]).status == 200)
        #expect(s.post(api,["action":"test"]).status == 400)
    }
    @Test("detections from outside: the tracker's request makes an event with a picture, and tells another address", .timeLimit(.minutes(3)))
    func detectionsFromOutside() throws {
        let s = try #require(Running(), "the server has not been built (swift build -c release --product camdwell)")
        defer { s.clean() }
        let cam = FakeCamera(genericProfile(codec: .h264, audio: .none))
        defer { cam.stop() }
        // an address that is told about each firing
        let told = Box()
        let listener = try #require(FakeListener { c in
            guard let m = c.readMessage(timeout: 5) else { return }
            told.add(String(decoding: m.body, as: UTF8.self))
            c.write("HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
        })
        defer { listener.stop() }
        #expect(s.post("/api/setup", ["password": "test-" + randomToken(8)]).status == 200)
        let c = cam.creds()
        #expect(s.post("/api/add-address", ["url": cam.url("main"), "user": c.user, "password": c.password, "name": "Fake"]).status == 200)
        var id = ""
        #expect(s.wait(30, "/api/state") { st in
            guard let one = (st["cameras"] as? [[String: Any]])?.first else { return false }
            id = one["id"] as? String ?? ""
            return one["live"] as? Bool == true
        }, "the camera never came live")
        usleep(1_500_000)                                                    // a complete picture has arrived

        // rules are checked before they are kept
        #expect(s.post("/api/hooks", ["add": ["camera": "nobody", "label": "person"]]).status == 400)
        #expect(s.post("/api/hooks", ["add": ["camera": id, "label": "<script>"]]).status == 400)
        #expect(s.post("/api/hooks", ["add": ["camera": id, "label": "person", "webhook": "ftp://x"]]).status == 400)
        #expect(s.post("/api/hooks", ["add": ["camera": id, "label": "person", "webhook": "http://127.0.0.1:\(s.port)/webapi/SurveillanceStation/Webhook/Incoming/v1?token=x"]]).status == 400)
        let made = s.post("/api/hooks", ["add": ["camera": id, "label": "Person", "webhook": "http://127.0.0.1:\(listener.port)/hook"]])
        #expect(made.status == 200, "\(String(decoding: made.body, as: UTF8.self))")
        let rule = try #require((made.json["rules"] as? [[String: Any]])?.first)
        let token = try #require(rule["token"] as? String)
        #expect(token.count == 32 && rule["label"] as? String == "person" && rule["name"] as? String == "Fake person")
        let path = made.json["path"] as? String ?? ""
        #expect(path == "/webapi/SurveillanceStation/Webhook/Incoming/v1")

        // the tracker's side: no session, the token is the key, and the answer is Surveillance Station's
        let mine = s.cookie
        s.cookie = ""
        #expect(s.get(path + "?token=" + String(repeating: "0", count: 32)).json["success"] as? Bool == false)
        #expect(s.get(path).json["success"] as? Bool == false)
        let hit = s.get(path + "?token=" + token)
        #expect(hit.status == 200 && hit.json["success"] as? Bool == true)
        let bearerRequest = "GET \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(token)\r\n\r\n"
        let bearerHit = s.ask("GET", path, raw: Data(bearerRequest.utf8))
        #expect(bearerHit.status == 200 && bearerHit.json["success"] as? Bool == true)
        #expect(s.get("/api/hooks").status == 401)                            // the rules themselves still need signing in
        s.cookie = mine

        // it became an event with the label, and a picture of the moment
        var event: [String: Any] = [:]
        #expect(s.wait(20, "/api/events") { j in
            guard let e = (j["events"] as? [[String: Any]])?.first(where: { ($0["labels"] as? [String: Any])?["person"] != nil }) else { return false }
            event = e
            return e["picture"] as? Bool == true || MP4WriterTests.ffprobe == nil
        }, "no event with a picture")
        #expect(event["source"] as? String == "outside")              // it says where it came from
        if MP4WriterTests.ffprobe != nil, let eid = event["id"] as? String {
            let jpg = s.get("/event/\(eid).jpg")
            #expect(jpg.status == 200 && jpg.body.prefix(2) == Data([0xff, 0xd8]))
        }
        // and the other address was told
        #expect(told.wait(10) { $0.contains { $0.contains("\"label\":\"person\"") && $0.contains("\"camera\":\"Fake\"") } }, "the webhook was not called: \(told.all)")

        // a second firing within the cooldown joins the same event; so does a flood of them, answered at once
        s.cookie = ""
        #expect(s.get(path + "?token=" + token).json["success"] as? Bool == true)
        let began = Date()
        for _ in 0..<60 { #expect(s.get(path + "?token=" + token).json["success"] as? Bool == true) }
        #expect(Date().timeIntervalSince(began) < 15)
        s.cookie = mine
        usleep(500_000)
        let people = (s.get("/api/events").json["events"] as? [[String: Any]] ?? []).filter { ($0["labels"] as? [String: Any])?["person"] != nil }
        #expect(people.count == 1)
        #expect((s.get("/api/hooks").json["history"] as? [[String: Any]])?.first?["what"] as? String == "joined")

        // outside its schedule it does nothing, and says so
        let rid = rule["id"] as? String ?? ""
        #expect(s.post("/api/hooks", ["update": ["id": rid, "schedule": String(repeating: "0", count: 336), "cooldown": 0.0]]).status == 200)
        s.cookie = ""
        _ = s.get(path + "?token=" + token)
        s.cookie = mine
        usleep(500_000)
        #expect((s.get("/api/hooks").json["history"] as? [[String: Any]])?.first?["what"] as? String == "outside its schedule")

        // a new token: the old one stops working at once
        #expect(s.post("/api/hooks", ["newToken": rid]).status == 200)
        s.cookie = ""
        #expect(s.get(path + "?token=" + token).json["success"] as? Bool == false)
        s.cookie = mine
        #expect(s.post("/api/hooks", ["delete": rid]).status == 200)
        #expect((s.get("/api/hooks").json["rules"] as? [[String: Any]])?.isEmpty == true)
    }

    @Test("the snapshot library: a detection's picture is kept, listed and served to the signed in only", .timeLimit(.minutes(2)))
    func snapshotLibrary() throws {
        let s = try #require(Running(), "the server has not been built (swift build -c release --product camdwell)")
        defer { s.clean() }
        let cam = FakeCamera(genericProfile(codec: .h264, audio: .none))
        defer { cam.stop() }
        #expect(s.post("/api/setup", ["password": "test-" + randomToken(8)]).status == 200)
        let c = cam.creds()
        #expect(s.post("/api/add-address", ["url": cam.url("main"), "user": c.user, "password": c.password, "name": "Fake"]).status == 200)
        var id = ""
        #expect(s.wait(30, "/api/state") { st in
            guard let one = (st["cameras"] as? [[String: Any]])?.first else { return false }
            id = one["id"] as? String ?? ""
            return one["live"] as? Bool == true
        }, "the camera never came live")
        usleep(1_500_000)                                                    // a complete picture has arrived

        // an empty library, with its standard limits, and the server's time zone named beside the rules
        func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
        let empty = s.get("/api/snapshots")
        #expect(empty.status == 200 && num(empty.json["count"]) == 0 && num(empty.json["days"]) == 30 && num(empty.json["gb"]) == 2)
        #expect((s.get("/api/hooks").json["zone"] as? String ?? "").isEmpty == false)

        let made = s.post("/api/hooks", ["add": ["camera": id, "label": "person"]])
        let token = try #require(((made.json["rules"] as? [[String: Any]])?.first)?["token"] as? String)
        let mine = s.cookie
        s.cookie = ""
        #expect(s.get("/webapi/SurveillanceStation/Webhook/Incoming/v1?token=" + token).json["success"] as? Bool == true)
        s.cookie = mine

        // the picture the rule made is in the library, under its camera, label and event
        var item: [String: Any] = [:]
        if MP4WriterTests.ffprobe != nil {
            #expect(s.wait(20, "/api/snapshots") { j in
                guard let first = (j["snapshots"] as? [[String: Any]])?.first else { return false }
                item = first
                return true
            }, "no picture in the library")
            let sid = item["id"] as? String ?? ""
            #expect(item["camera"] as? String == id && item["label"] as? String == "person" && (num(item["bytes"]) ?? 0) > 100)
            let event = (s.get("/api/events").json["events"] as? [[String: Any]])?.first?["id"] as? String
            #expect(item["event"] as? String == event && sid.hasSuffix("-person-" + (event ?? "")))
            let listed = s.get("/api/snapshots?camera=\(id)&limit=1")
            #expect(num(listed.json["count"]) == 1 && (num(listed.json["usedBytes"]) ?? 0) > 100)
            #expect((s.get("/api/snapshots?camera=nobody").json["snapshots"] as? [Any])?.isEmpty == true)
            #expect((s.get("/api/snapshots?to=1000").json["snapshots"] as? [Any])?.isEmpty == true)
            let jpg = s.get("/snapshot/\(sid).jpg")
            #expect(jpg.status == 200 && jpg.body.prefix(2) == Data([0xff, 0xd8]))
            #expect(jpg.head.contains("Content-Type: image/jpeg") && jpg.head.contains("Cache-Control: private, max-age=86400") && !jpg.head.contains("no-store"))
            // and it is a file of the library's, where the library says
            let day = String(sid.prefix(8))
            let dayDir = "\(day.prefix(4))-\(day.dropFirst(4).prefix(2))-\(day.suffix(2))"
            #expect(FileManager.default.fileExists(atPath: s.data.appendingPathComponent("snapshots/\(id)/\(dayDir)/\(sid).jpg").path))

            // not signed in: neither the list nor the picture
            s.cookie = ""
            #expect(s.get("/api/snapshots").status == 401)
            #expect(s.get("/snapshot/\(sid).jpg").status == 401)
            #expect(s.post("/api/snapshots", ["days": 1]).status == 401)
            s.cookie = mine

            // nothing but a name of the library's own is looked up
            for path in ["/snapshot/../\(sid).jpg", "/snapshot/..%2F..%2Fsettings.json.jpg", "/snapshot/%2e%2e%2f\(sid).jpg", "/snapshot/\(sid.uppercased()).jpg",
                         "/snapshot/\(id)/\(dayDir)/\(sid).jpg", "/snapshot/\(id)%2F\(dayDir)%2F\(sid).jpg", "/snapshot/\(sid).jpg.jpg", "/snapshot/x\(sid).jpg",
                         "/snapshot/\(sid.dropLast()).jpg", "/snapshot/.jpg"] {
                #expect(s.get(path).status == 404, "\(path) was not refused")
            }
        }
        #expect(s.get("/snapshot/../settings.json.jpg").status == 404)
        #expect(s.get("/snapshot/..%2F..%2Fsettings.jpg").status == 404)
        #expect(s.get("/snapshot/20261201T171000Z-person-0123456789abcdef.jpg").status == 404)

        // retention is checked before it is kept
        for bad: [String: Any] in [[:], ["days": 0], ["days": 366], ["days": "30"], ["gb": 0.05], ["gb": 1001], ["gb": NSNull()], ["days": 7, "gb": -1]] {
            let a = s.post("/api/snapshots", bad)
            #expect(a.status == 400 && !(a.json["error"] as? String ?? "").isEmpty, "\(bad) was taken")
        }
        let still = s.get("/api/snapshots").json
        #expect(num(still["days"]) == 30 && num(still["gb"]) == 2)
        let set = s.post("/api/snapshots", ["days": 7, "gb": 0.5])
        #expect(set.status == 200 && num(set.json["days"]) == 7 && num(set.json["gb"]) == 0.5)
        #expect(num(s.post("/api/snapshots", ["gb": 100]).json["days"]) == 7)
        // kept across a restart, like every other setting
        s.kill()
        s.start()
        let after = s.get("/api/snapshots").json
        #expect(num(after["days"]) == 7 && num(after["gb"]) == 100)
        // what is in the library is found again by the first sweep, which runs as the server starts
        if MP4WriterTests.ffprobe != nil { #expect(s.wait(10, "/api/snapshots") { num($0["count"]) == 1 }, "the library was not found again after a restart") }
    }

    @Test("a picture of a camera as it is now: for the signed in, and for another system with its own key", .timeLimit(.minutes(2)))
    func stillAddress() throws {
        let s = try #require(Running(), "the server has not been built (swift build -c release --product camdwell)")
        defer { s.clean() }
        let cam = FakeCamera(genericProfile(codec: .h264, audio: .none))
        defer { cam.stop() }
        #expect(s.post("/api/setup", ["password": "test-" + randomToken(8)]).status == 200)
        let c = cam.creds()
        #expect(s.post("/api/add-address", ["url": cam.url("main"), "user": c.user, "password": c.password, "name": "Fake"]).status == 200)
        var id = ""
        #expect(s.wait(30, "/api/state") { st in
            guard let one = (st["cameras"] as? [[String: Any]])?.first else { return false }
            id = one["id"] as? String ?? ""
            return one["live"] as? Bool == true
        }, "the camera never came live")
        usleep(1_500_000)                                                    // a complete picture has arrived
        let decoder = MP4WriterTests.ffprobe != nil                          // FFmpeg makes the picture
        func isPicture(_ a: Running.Answer) -> Bool { a.status == 200 && a.body.prefix(2) == Data([0xff, 0xd8]) && a.head.contains("Content-Type: image/jpeg") && a.head.contains("no-store") }
        func bearer(_ path: String, _ key: String) -> Running.Answer { s.ask("GET", path, raw: Data("GET \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(key)\r\n\r\n".utf8)) }

        // signed in: the picture, of a camera that is here
        let mine = s.cookie
        if decoder { #expect(isPicture(s.get("/still/\(id).jpg"))) } else { #expect(s.get("/still/\(id).jpg").status == 503) }
        #expect(s.get("/still/nobody.jpg").status == 404)
        #expect(s.get("/still/..%2Fsettings.jpg").status == 404)
        // there is no key until one is made, and nobody else gets a picture: not with no key, an empty one or a made-up one
        #expect(s.get("/api/alerts").json["stillToken"] as? String == "")
        s.cookie = ""
        for path in ["/still/\(id).jpg", "/still/\(id).jpg?token=", "/still/\(id).jpg?token=" + randomToken(16), "/still/nobody.jpg"] {
            #expect(s.get(path).status == 401, "\(path) answered someone with no key")
        }
        #expect(bearer("/still/\(id).jpg", "").status == 401)

        s.cookie = mine
        let key = try #require(s.post("/api/alerts", ["stillToken": true]).json["stillToken"] as? String)
        #expect(key.count == 32 && key.allSatisfy { $0.isHexDigit })
        // the monitor's key is another key: neither opens the other's door
        let health = try #require(s.post("/api/alerts", ["healthToken": true]).json["healthToken"] as? String)
        #expect(health != key && s.get("/api/alerts").json["stillToken"] as? String == key)
        s.cookie = ""
        #expect(s.get("/still/\(id).jpg?token=" + health).status == 401)
        #expect([401, 403].contains(s.get("/api/health?token=" + key).status) && [401, 403].contains(s.get("/metrics?token=" + key).status))
        // with the key, either way of giving it: the picture, and a plain answer for a camera that is not here
        if decoder {
            #expect(isPicture(s.get("/still/\(id).jpg?token=" + key)))
            #expect(isPicture(bearer("/still/\(id).jpg", key)))
        } else { #expect(s.get("/still/\(id).jpg?token=" + key).status == 503) }
        #expect(s.get("/still/nobody.jpg?token=" + key).status == 404)
        // the key opens nothing else: no list of cameras, no video, no sound, no recording, no settings
        #expect((s.get("/api/state?token=" + key).json["cameras"] as? [Any])?.isEmpty == true)
        for path in ["/live/\(id).mp4", "/play/\(id).mp4?t=1", "/export/\(id).mp4?from=1&to=2", "/audio/\(id).snd", "/mux?ids=\(id)", "/snapshot/\(id).jpg", "/event/\(id).jpg",
                     "/api/snapshots", "/api/events", "/api/footage", "/api/recordings", "/api/recording", "/api/alerts", "/api/hooks", "/still/\(id).mp4", "/still/\(id)", "/preview/\(id).jpg?t=1"] {
            let sep = path.contains("?") ? "&" : "?"
            #expect(s.get(path + sep + "token=" + key).status == 401, "\(path) was opened by the picture key")
            #expect(bearer(path, key).status == 401, "\(path) was opened by the picture key")
        }
        #expect(s.ask("POST", "/still/\(id).jpg?token=" + key, json: [:]).status == 401)
        #expect(s.cookie.isEmpty)                                            // and it signs nobody in

        // a new key ends the old one; switched off, there is none; and both are kept across a restart
        s.cookie = mine
        let second = try #require(s.post("/api/alerts", ["stillToken": true]).json["stillToken"] as? String)
        #expect(second != key && second.count == 32)
        s.kill()
        s.start()
        s.cookie = ""
        #expect(s.get("/still/\(id).jpg?token=" + key).status == 401)
        #expect(s.wait(40, "/still/\(id).jpg?token=" + second) { _ in s.get("/still/\(id).jpg?token=" + second).status == (decoder ? 200 : 503) }, "the key was not kept across a restart")
        s.cookie = mine
        #expect(s.post("/api/alerts", ["stillToken": false]).json["stillToken"] as? String == "")
        s.cookie = ""
        #expect(s.get("/still/\(id).jpg?token=" + second).status == 401)
        #expect(s.get("/still/\(id).jpg?token=").status == 401)
    }

    /// Lines of text gathered from another thread.
    @Test("the built-in detector is off until switched on; one that cannot be had leaves everything else working", .timeLimit(.minutes(3)))
    func builtInDetectorSettings() throws {
        // the library is named, and is not there: switching on must fail plainly, at once, without fetching anything
        let s = try #require(Running(env: ["CAMDWELL_ORT_LIB": "/nowhere/libonnxruntime.so"]), "the server has not been built (swift build -c release --product camdwell)")
        defer { s.clean() }
        let cam = FakeCamera(genericProfile(codec: .h264, audio: .none))
        defer { cam.stop() }
        #expect(s.post("/api/setup", ["password": "test-" + randomToken(8)]).status == 200)
        func rc() -> [String: Any] { s.get("/api/detection").json["recognise"] as? [String: Any] ?? [:] }
        #expect(rc()["on"] as? Bool == false && rc()["state"] as? String == "off" && rc()["looked"] as? Int == 0)
        #expect(!FileManager.default.fileExists(atPath: s.data.appendingPathComponent("detector").path))
        let c = cam.creds()
        #expect(s.post("/api/add-address", ["url": cam.url("main"), "user": c.user, "password": c.password, "name": "Fake"]).status == 200)
        var id = ""
        #expect(s.wait(30, "/api/state") { st in id = ((st["cameras"] as? [[String: Any]])?.first?["id"] as? String) ?? ""; return !id.isEmpty })
        // every camera is looked at unless left out, with the usual least size
        let one = (rc()["cameras"] as? [[String: Any]])?.first ?? [:]
        #expect(one["id"] as? String == id && one["on"] as? Bool == true && one["size"] as? Double == 0.05)

        // requests that make no sense are refused and change nothing
        #expect(s.post("/api/detection", ["recognise": "yes"]).status == 400)
        #expect(s.post("/api/detection", ["recogniseCamera": "nope", "look": false]).status == 400)
        #expect(s.post("/api/detection", ["recogniseCamera": id, "size": 5]).status == 400)
        #expect(s.post("/api/detection", ["recogniseCamera": id, "look": "no"]).status == 400)
        #expect(rc()["on"] as? Bool == false)
        // leaving a camera out, and its least size, do not touch the movement detector's own switch
        let left = s.post("/api/detection", ["recogniseCamera": id, "look": false])
        #expect(left.status == 200 && left.json["on"] as? Bool == true)
        #expect(s.post("/api/detection", ["recogniseCamera": id, "size": 0.1]).status == 200)
        var now = (rc()["cameras"] as? [[String: Any]])?.first ?? [:]
        #expect(now["on"] as? Bool == false && now["size"] as? Double == 0.1)

        // switched on: it tries, fails, says why, and stays on in the settings so that the reason is seen
        #expect(s.post("/api/detection", ["recognise": true]).status == 200)
        #expect(s.wait(20, "/api/detection") { ($0["recognise"] as? [String: Any])?["state"] as? String == "failed" })
        #expect((rc()["reason"] as? String ?? "").contains("CAMDWELL_ORT_LIB") && rc()["on"] as? Bool == true)
        // the rest of the server is as it was: the camera is live, and the figures are there and say nought
        #expect(s.wait(30, "/api/state") { st in ((st["cameras"] as? [[String: Any]])?.first?["live"] as? Bool) == true })
        let key = (s.post("/api/alerts", ["healthToken": true]).json["healthToken"] as? String) ?? ""
        let figures = String(decoding: s.get("/metrics?token=" + key).body, as: UTF8.self)
        #expect(figures.contains("camdwell_recognition_pictures_total 0\n") && figures.contains("camdwell_recognition_dropped_total 0\n"))
        // all of it is kept across a restart
        s.kill(); s.start()
        #expect(s.wait(20, "/api/detection") { ($0["recognise"] as? [String: Any])?["state"] as? String == "failed" })
        now = (rc()["cameras"] as? [[String: Any]])?.first ?? [:]
        #expect(now["on"] as? Bool == false && now["size"] as? Double == 0.1)
        // and switched off it is off, with no figures
        #expect(s.post("/api/detection", ["recognise": false]).status == 200)
        #expect(rc()["on"] as? Bool == false && rc()["state"] as? String == "off")
        #expect(!String(decoding: s.get("/metrics?token=" + key).body, as: UTF8.self).contains("camdwell_recognition"))
    }

    /// The whole of it with the real library and model: a fake camera shows a plain view and then a man stepping
    /// across it (Fixtures/media/h264_person.h264). Nothing but the two files' places is given to the server.
    @Test("the built-in detector, end to end: a person in a camera's view becomes a built-in event with a picture, apart from detections from outside",
          .enabled(if: ProcessInfo.processInfo.environment["CAMDWELL_ORT_LIB"] != nil && ProcessInfo.processInfo.environment["CAMDWELL_DETECT_MODEL"] != nil && MP4WriterTests.ffprobe != nil,
                   "set CAMDWELL_ORT_LIB and CAMDWELL_DETECT_MODEL to run it; it needs FFmpeg"), .timeLimit(.minutes(4)))
    func builtInDetectorEndToEnd() throws {
        let s = try #require(Running(), "the server has not been built (swift build -c release --product camdwell)")
        defer { s.clean() }
        let cam = FakeCamera(genericProfile { $0.streams = [plainStream("main", "/stream", codec: .h264, quality: .person, audio: .none)] })
        cam.rtsp.streamSeconds = 600
        defer { cam.stop() }
        #expect(s.post("/api/setup", ["password": "test-" + randomToken(8)]).status == 200)
        func rc() -> [String: Any] { s.get("/api/detection").json["recognise"] as? [String: Any] ?? [:] }
        #expect(s.post("/api/detection", ["recognise": true]).status == 200)
        #expect(s.wait(30, "/api/detection") { ($0["recognise"] as? [String: Any])?["state"] as? String == "ready" }, "the detector did not start: \(rc())")
        let c = cam.creds()
        #expect(s.post("/api/add-address", ["url": cam.url("main"), "user": c.user, "password": c.password, "name": "Fake"]).status == 200)
        var id = ""
        #expect(s.wait(30, "/api/state") { st in id = ((st["cameras"] as? [[String: Any]])?.first?["id"] as? String) ?? ""; return !id.isEmpty })

        // the man is in view from about 18 seconds in; two pictures of him are needed before anything is said
        var event: [String: Any] = [:]
        #expect(s.wait(120, "/api/events") { j in
            guard let e = (j["events"] as? [[String: Any]])?.first(where: { $0["source"] as? String == "built-in" }) else { return false }
            event = e
            return e["picture"] as? Bool == true
        }, "no built-in event with a picture: \(rc()) \(String(decoding: s.get("/api/events").body, as: UTF8.self))")
        let eid = event["id"] as? String ?? ""
        #expect(event["camera"] as? String == id && ((event["labels"] as? [String: Double])?["person"] ?? 0) >= 0.5)
        // where he was: the photograph is 144 x 200 of 640 x 360, from 120 down, and he fills most of it
        let box = event["box"] as? [Double] ?? []
        #expect(box.count == 4 && box[2] > 0.08 && box[2] < 0.3 && box[1] > 0.3 && box[1] + box[3] < 0.95 && box[3] > 0.3, "\(box)")
        let jpg = s.get("/event/\(eid).jpg")
        #expect(jpg.status == 200 && jpg.body.prefix(2) == Data([0xff, 0xd8]))
        // nothing was looked at while nothing moved: far fewer pictures than the camera has sent
        let looked = rc()["looked"] as? Int ?? 0
        #expect(looked >= 2 && looked < 40 && (rc()["ms"] as? Double ?? 0) > 0 && (rc()["events"] as? [String: Int])?["person"] ?? 0 >= 1, "\(rc())")

        // a detection from outside on the same camera at the same moment makes or joins an event of its own kind,
        // never the detector's; and the detector's event stays the detector's
        let made = s.post("/api/hooks", ["add": ["camera": id, "label": "person"]])
        let token = (made.json["rules"] as? [[String: Any]])?.first?["token"] as? String ?? ""
        let mine = s.cookie
        s.cookie = ""
        #expect(s.get(Self.hookPath + "?token=" + token).json["success"] as? Bool == true)
        s.cookie = mine
        #expect(s.wait(20, "/api/events") { j in (j["events"] as? [[String: Any]])?.contains { $0["source"] as? String == "outside" && ($0["labels"] as? [String: Any])?["person"] != nil } == true })
        let all = s.get("/api/events").json["events"] as? [[String: Any]] ?? []
        let outside = all.filter { $0["source"] as? String == "outside" }, builtIn = all.filter { $0["source"] as? String == "built-in" }
        #expect(outside.count == 1 && !builtIn.isEmpty && !builtIn.contains { $0["id"] as? String == outside.first?["id"] as? String })
        #expect(builtIn.contains { $0["id"] as? String == eid })
        #expect(all.allSatisfy { ["built-in", "outside", "movement"].contains($0["source"] as? String ?? "") })
        // no rule's history, and so no other address, heard of the detector's own events
        #expect((s.get("/api/hooks").json["history"] as? [[String: Any]])?.count == 1)

        // the figures say the same
        let key = (s.post("/api/alerts", ["healthToken": true]).json["healthToken"] as? String) ?? ""
        let figures = String(decoding: s.get("/metrics?token=" + key).body, as: UTF8.self)
        #expect(figures.contains("camdwell_recognition_events_total{label=\"person\"}") && !figures.contains("camdwell_recognition_pictures_total 0\n"))
        // a camera left out is looked at no more
        #expect(s.post("/api/detection", ["recogniseCamera": id, "look": false]).status == 200)
        usleep(1_500_000)
        let then = rc()["looked"] as? Int ?? 0
        usleep(4_000_000)
        #expect(rc()["looked"] as? Int == then)
    }
    static let hookPath = "/webapi/SurveillanceStation/Webhook/Incoming/v1"

    final class Box: @unchecked Sendable {
        private let l = NSLock(); private var items = [String]()
        func add(_ s: String) { l.lock(); items.append(s); l.unlock() }
        var all: [String] { l.lock(); defer { l.unlock() }; return items }
        func wait(_ seconds: Double, _ ok: ([String]) -> Bool) -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end { if ok(all) { return true }; usleep(100_000) }
            return false
        }
    }
}

/// Numbers gathered from several threads at once.
final class Counted: @unchecked Sendable {
    private let lock = NSLock()
    private var list = [Int]()
    func add(_ n: Int) { lock.lock(); list.append(n); lock.unlock() }
    var all: [Int] { lock.lock(); defer { lock.unlock() }; return list }
}
