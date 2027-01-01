import Foundation
import Testing
@testable import CamKit

/// Whether the server is doing its job: the judging of each fault on plain values, and who is told when.
@Suite("Health: what counts as wrong, and when it is news")
struct HealthJudgeTests {
    static let now = 1_800_000_000.0

    /// A server an hour old with one camera, everything in order.
    static func well() -> HealthFacts {
        var f = HealthFacts(now: now, started: now - 3600)
        var c = HealthFacts.Cam(id: "a", name: "Gate", live: true, status: "Live")
        c.recLastWrite = now - 1; c.full = true; c.fullStatus = "Recording"; c.fullLastWrite = now - 2
        f.cams = [c]
        f.rec = HealthFacts.Disk(on: true, available: true, free: 50_000_000_000, total: 100_000_000_000, reserve: 5_000_000_000)
        f.full = HealthFacts.Disk(on: true, available: true, free: 900_000_000_000, total: 4_000_000_000_000, reserve: 200_000_000_000)
        return f
    }

    @Test("a server in order has nothing wrong")
    func nothingWrong() {
        #expect(HealthJudge.problems(Self.well()).isEmpty)
        let j = HealthJudge.json(Self.well(), problems: [], version: "1")
        #expect(j["ok"] as? Bool == true && j["cameras"] as? Int == 1 && j["live"] as? Int == 1 && j["uptime"] as? Int == 3600)
    }

    @Test("a camera that is not sending is offline, and that one line stands for its recording too")
    func offline() {
        var f = Self.well()
        f.cams[0].live = false; f.cams[0].status = "The camera refused the login."
        f.cams[0].recLastWrite = Self.now - 900; f.cams[0].fullLastWrite = Self.now - 900
        let p = HealthJudge.problems(f)
        #expect(p.count == 1 && p[0].kind == .cameraOffline && p[0].key == "offline:a" && p[0].camera == "Gate")
        #expect(p[0].text == "Gate is offline: The camera refused the login.")
    }

    @Test("pictures arriving and nothing written for two minutes is a stopped recording, of either kind")
    func stopped() {
        var f = Self.well()
        f.cams[0].recLastWrite = Self.now - 119
        #expect(HealthJudge.problems(f).isEmpty)
        f.cams[0].recLastWrite = Self.now - 121
        #expect(HealthJudge.problems(f).map { $0.key } == ["rec-stopped:a"])
        f.cams[0].fullLastWrite = Self.now - 500; f.cams[0].fullStatus = "The camera refused the login."
        let p = HealthJudge.problems(f)
        #expect(p.map { $0.key } == ["rec-stopped:a", "full-stopped:a"] && p.allSatisfy { $0.kind == .recordingStopped })
        #expect(p[1].text.hasSuffix("The camera refused the login."))
        // a camera not chosen for full quality has no full-quality recording to stop
        f.cams[0].full = false
        #expect(HealthJudge.problems(f).map { $0.key } == ["rec-stopped:a"])
    }

    @Test("a server that has only just started has not stopped recording")
    func justStarted() {
        var f = Self.well()
        f.started = Self.now - 30
        f.cams[0].recLastWrite = 0; f.cams[0].fullLastWrite = 0
        #expect(HealthJudge.problems(f).isEmpty)
        f.started = Self.now - 200
        #expect(HealthJudge.problems(f).count == 2)
    }

    @Test("a folder that is not there is one fault, not one for every camera, and not a full disk")
    func shareMissing() {
        var f = Self.well()
        f.full.available = false; f.full.notice = "/mnt/camdwell is not mounted"; f.full.free = 0
        f.cams[0].fullLastWrite = Self.now - 900
        let p = HealthJudge.problems(f)
        #expect(p.count == 1 && p[0].kind == .shareMissing && p[0].key == "share:full")
        #expect(p[0].text == "The full-quality recording folder is not there: /mnt/camdwell is not mounted")
        f.rec.available = false
        #expect(HealthJudge.problems(f).map { $0.key } == ["share:rec", "share:full"])
        // switched off is not missing
        f.rec.on = false; f.full.on = false
        #expect(HealthJudge.problems(f).isEmpty)
    }

    @Test("a disk is nearly full when half of what is kept free has gone")
    func diskFull() {
        var f = Self.well()
        f.rec.free = 2_500_000_000
        #expect(HealthJudge.problems(f).isEmpty)                    // at the line, not under it
        f.rec.free = 2_400_000_000
        let p = HealthJudge.problems(f)
        #expect(p.count == 1 && p[0].kind == .diskFull && p[0].key == "disk:rec" && p[0].text.contains("2.4 GB free of 100.0 GB"))
        f.rec.total = 0                                             // a disk that could not be measured is not called full
        #expect(HealthJudge.problems(f).isEmpty)
    }

    @Test("a fault is news once it has lasted, is told once, and its end is told only if it was")
    func desk() {
        let d = AlertDesk()
        let off = Problem(key: "offline:a", kind: .cameraOffline, camera: "Gate", text: "Gate is offline.")
        let t = Self.now
        #expect(d.step([off], at: t).raised.isEmpty)
        #expect(d.step([off], at: t + 179).raised.isEmpty && d.current.isEmpty)
        #expect(d.step([off], at: t + 180).raised == [off])
        #expect(d.current == [off])
        #expect(d.step([off], at: t + 600).raised.isEmpty)          // told once, however long it lasts
        let over = d.step([], at: t + 700)
        #expect(over.cleared == [off] && over.raised.isEmpty && d.current.isEmpty)
        // a camera that drops and comes back inside its three minutes is nobody's news, and the count starts again
        #expect(d.step([off], at: t + 1000).raised.isEmpty)
        let quiet = d.step([], at: t + 1100)
        #expect(quiet.cleared.isEmpty && quiet.raised.isEmpty)
        #expect(d.step([off], at: t + 1200).raised.isEmpty)
        #expect(d.step([off], at: t + 1379).raised.isEmpty)
        #expect(d.step([off], at: t + 1380).raised == [off])
        #expect(d.recent.compactMap { $0["what"] as? String } == ["raised", "cleared", "raised"])
    }

    @Test("each kind waits its own time, and the words told are the newest")
    func graces() {
        let d = AlertDesk()
        let share = Problem(key: "share:full", kind: .shareMissing, camera: "", text: "one")
        let disk = Problem(key: "disk:rec", kind: .diskFull, camera: "", text: "two")
        _ = d.step([share, disk], at: 0)
        #expect(d.step([share, disk], at: 60).raised == [share])
        let later = Problem(key: "disk:rec", kind: .diskFull, camera: "", text: "three")
        #expect(d.step([share, later], at: 300).raised.map { $0.text } == ["three"])
        #expect(d.step([share, later], at: 2, hurry: 60).raised.isEmpty)
        let fast = AlertDesk()
        _ = fast.step([share], at: 0, hurry: 60)
        #expect(fast.step([share], at: 1, hurry: 60).raised == [share])
    }

    @Test("what was told before a restart is still known after it, and nothing is called over while cameras are still connecting")
    func deskAcrossRestart() {
        let off = Problem(key: "offline:a", kind: .cameraOffline, camera: "Gate", text: "Gate is offline.")
        let kept = try? JSONDecoder().decode([Problem].self, from: JSONEncoder().encode([off]))
        #expect(kept == [off])
        let d = AlertDesk(told: [off], at: 100)
        #expect(d.current == [off])
        #expect(d.step([off], at: 130).raised.isEmpty)                         // not told a second time
        let early = d.step([], at: 160, clearing: false)
        #expect(early.cleared.isEmpty && d.current == [off])                   // too soon to say
        #expect(d.step([], at: 500).cleared == [off])
        // a fault not yet told is still forgotten while settling: it was never news
        let other = Problem(key: "share:rec", kind: .shareMissing, camera: "", text: "x")
        _ = d.step([other], at: 600)
        _ = d.step([], at: 610, clearing: false)
        #expect(d.step([other], at: 665).raised.isEmpty)                       // its minute began again at 665
    }

    @Test("a sign-in ends after thirty days, and watchers cannot push the owner out")
    func logins() {
        let now = Self.now
        #expect(Login(token: "a", made: now - 29 * 86_400).alive(at: now))
        #expect(!Login(token: "a", made: now - 30 * 86_400).alive(at: now))
        #expect(!Login(token: "a", made: now + 2 * 86_400).alive(at: now))      // made "in the future": the clock was set back
        var list = [Login(token: "owner", made: now - 86_400), Login(token: "old", made: now - 40 * 86_400)]
        for i in 0..<60 { list = Login.adding(Login(token: "v\(i)", made: now, viewer: true), to: list, at: now) }
        #expect(list.contains { $0.token == "owner" } && !list.contains { $0.token == "old" })
        #expect(list.filter { $0.viewer == true }.count == 40 && list.contains { $0.token == "v59" } && !list.contains { $0.token == "v0" })
        for i in 0..<45 { list = Login.adding(Login(token: "o\(i)", made: now), to: list, at: now) }
        #expect(list.filter { $0.viewer != true }.count == 40 && list.filter { $0.viewer == true }.count == 40)
    }

    @Test("the figures for Prometheus are well formed, whatever a camera is called")
    func metrics() {
        var f = Self.well()
        f.cams[0].name = "Back \"door\"\\\nyard"
        f.cams[0].live = false
        f.cams[0].recDropped = 3
        let p = HealthJudge.problems(f)
        let m = HealthJudge.metrics(f, problems: p, version: "9.9")
        #expect(m.contains("camdwell_info{version=\"9.9\"} 1\n"))
        #expect(m.contains("camdwell_camera_live{camera=\"Back \\\"door\\\"\\\\ yard\",id=\"a\"} 0\n"))
        #expect(m.contains("camdwell_problems{kind=\"camera-offline\"} 1\n") && m.contains("camdwell_problems{kind=\"disk-full\"} 0\n"))
        #expect(m.contains("id=\"a\",quality=\"wall\"} 3\n") && m.contains("camdwell_recording_disk_free_bytes{quality=\"full\"} 900000000000\n"))
        #expect(m.contains("camdwell_uptime_seconds 3600\n"))
        // every line is a comment or `name{labels} number`
        for line in m.split(separator: "\n") where !line.hasPrefix("#") {
            #expect(line.range(of: #"^[a-z_]+(\{[^\n]*\})? -?[0-9.e+]+$"#, options: .regularExpression) != nil, "\(line)")
        }
        // a recording that is off has no figures, and one whose folder is away has no free space to state
        f.rec.on = false; f.full.available = false
        let m2 = HealthJudge.metrics(f, problems: [], version: "1")
        #expect(!m2.contains("quality=\"wall\"") && !m2.contains("camdwell_recording_disk_free_bytes") && m2.contains("camdwell_recording_folder_available{quality=\"full\"} 0\n"))
    }
}

/// The same from outside: the real program, its doors and its telling.
@Suite("Health and access, from outside", .serialized)
struct HealthServerTests {
    typealias Running = ServerTests.Running

    @Test("the watching password opens the pictures and the past, and nothing that changes anything", .timeLimit(.minutes(2)))
    func watching() throws {
        let s = try #require(Running(), "the server has not been built (swift build -c release --product camdwell)")
        defer { s.clean() }
        let own = "own-" + randomToken(8), watch = "watch-" + randomToken(8)
        #expect(s.post("/api/setup", ["password": own]).status == 200)
        let owner = s.cookie
        #expect(s.get("/api/state").json["viewer"] as? Bool == false)
        #expect(s.get("/api/alerts").json["viewer"] as? Bool == false)
        // it is set with the owner's password, is not the owner's password, and is not short
        #expect(s.post("/api/viewer", ["current": "wrong-" + randomToken(4), "password": watch]).status == 401)
        #expect(s.post("/api/viewer", ["current": own, "password": own]).status == 400)
        #expect(s.post("/api/viewer", ["current": own, "password": "short"]).status == 400)
        #expect(s.post("/api/viewer", ["current": own, "password": watch]).json["viewer"] as? Bool == true)
        #expect(s.get("/api/alerts").json["viewer"] as? Bool == true)
        #expect(s.post("/api/password", ["old": own, "new": watch]).status == 400)       // nor may the owner's become it

        s.cookie = ""
        let inn = s.post("/api/signin", ["password": watch])
        #expect(inn.status == 200 && inn.json["viewer"] as? Bool == true)
        let viewer = s.cookie
        #expect(!viewer.isEmpty && viewer != owner)
        let st = s.get("/api/state").json
        #expect(st["signedIn"] as? Bool == true && st["viewer"] as? Bool == true)
        // the span of the recording, for the timeline; not where it is kept or how its disk is
        let span = s.get("/api/recording").json
        #expect(span["now"] != nil && span["on"] != nil && span["path"] == nil && span["health"] == nil && span["notice"] == nil)
        for path in ["/api/live-boxes", "/api/recording", "/api/events", "/api/footage?id=x", "/api/recordings", "/api/snapshots"] {
            #expect([200, 400, 404].contains(s.get(path).status), "\(path) is shut to someone watching")
        }
        for path in ["/live/x.mp4", "/play/x.mp4?t=1", "/preview/x.jpg?t=1", "/export/x.mp4?from=1&to=2", "/event/x.jpg", "/snapshot/x.jpg", "/still/x.jpg", "/audio/x.snd"] {
            #expect(![401, 403].contains(s.get(path).status), "\(path) is shut to someone watching")
        }
        for path in ["/api/config", "/api/config/example", "/api/clients", "/api/home-assistant", "/api/record-plan", "/api/v1/cameras", "/mcp", "/api/hooks", "/api/full", "/api/detection", "/api/alerts", "/api/ptz?id=x", "/api/health", "/metrics", "/api/nothing"] {
            #expect([401, 403].contains(s.get(path).status), "\(path) answered someone who only watches")
        }
        for path in ["/api/remove", "/api/recording", "/api/full", "/api/hooks", "/api/recording/delete", "/api/add-address", "/api/password", "/api/import-list", "/api/scan",
                     "/api/snapshots", "/api/ptz", "/api/ptz-setup", "/api/rename", "/api/connect", "/api/detection", "/api/camera-detect", "/api/camera-wall", "/api/recorder-login",
                     "/api/viewer", "/api/alerts", "/api/setup", "/api/clients", "/api/home-assistant", "/api/record-plan", "/api/nothing"] {
            let a = s.post(path, ["id": "x", "current": watch, "old": watch, "new": "another-" + randomToken(8), "password": "another-" + randomToken(8), "address": "http://127.0.0.1:1/x", "healthToken": true, "stillToken": true])
            #expect([403, 409].contains(a.status), "\(path) let someone who only watches in (\(a.status))")
        }
        // nor may a watcher switch the built-in detector on or choose its cameras
        #expect(s.post("/api/detection", ["recognise": true]).status == 403 && s.post("/api/detection", ["recogniseCamera": "x", "look": false]).status == 403)
        #expect(s.cookie == viewer)                                                    // and none of that made it anyone else
        // the owner is still the owner, and nothing was changed
        s.cookie = owner
        #expect((s.get("/api/detection").json["recognise"] as? [String: Any])?["on"] as? Bool == false)
        #expect(s.get("/api/hooks").status == 200 && s.get("/api/alerts").json["healthToken"] as? String == "" && s.get("/api/alerts").json["stillToken"] as? String == "")

        // a new watching password signs the watchers out, and leaves the owner in
        #expect(s.post("/api/viewer", ["current": own, "password": "watch2-" + randomToken(8)]).status == 200)
        #expect(s.get("/api/state").json["signedIn"] as? Bool == true)
        s.cookie = viewer
        #expect(s.get("/api/recording").status == 401 && s.get("/api/state").json["signedIn"] as? Bool == false)
        s.cookie = ""
        #expect(s.post("/api/signin", ["password": watch]).status == 401)
        // and with none set, there is no second way in
        s.cookie = owner
        #expect(s.post("/api/viewer", ["current": own, "password": ""]).json["viewer"] as? Bool == false)
        s.cookie = ""
        #expect(s.post("/api/signin", ["password": ""]).status == 401)
        // signing out ends that sign-in
        s.cookie = owner
        #expect(s.post("/api/signout", [:]).status == 200)
        s.cookie = owner
        #expect(s.get("/api/recording").status == 401)
    }

    @Test("a sign-in ends after thirty days, and one kept by an older build begins its thirty days", .timeLimit(.minutes(2)))
    func signInsEnd() throws {
        let s = try #require(Running(), "the server has not been built (swift build -c release --product camdwell)")
        defer { s.clean() }
        #expect(s.post("/api/setup", ["password": "own-" + randomToken(8)]).status == 200)
        let mine = s.cookie
        #expect(s.get("/api/recording").status == 200)
        let file = s.data.appendingPathComponent("settings.json")
        func edit(_ change: (inout [String: Any]) -> Void) throws {
            s.kill()
            var o = try #require((try JSONSerialization.jsonObject(with: Data(contentsOf: file))) as? [String: Any])
            change(&o)
            try JSONSerialization.data(withJSONObject: o).write(to: file)
            s.start()
        }
        // twenty-nine days old: still good
        try edit { o in o["logins"] = [["token": mine, "made": Date().timeIntervalSince1970 - 29 * 86_400]] }
        #expect(s.get("/api/recording").status == 200)
        // thirty-one: over, as if it had never been
        try edit { o in o["logins"] = [["token": mine, "made": Date().timeIntervalSince1970 - 31 * 86_400]] }
        #expect(s.get("/api/recording").status == 401 && s.get("/api/state").json["signedIn"] as? Bool == false)
        // as an older build kept it: no date
        try edit { o in o["logins"] = [[String: Any]](); o["sessions"] = [mine] }
        #expect(s.get("/api/recording").status == 200)
        let kept = try #require((try JSONSerialization.jsonObject(with: Data(contentsOf: file))) as? [String: Any])
        let logins = kept["logins"] as? [[String: Any]] ?? []
        #expect((kept["sessions"] as? [String] ?? []).isEmpty && logins.count == 1 && abs((logins.first?["made"] as? Double ?? 0) - Date().timeIntervalSince1970) < 120)
    }

    @Test("a camera that goes away is told to the alert address and to a monitor, and so is its end", .timeLimit(.minutes(3)))
    func alerts() throws {
        // a second counts as a minute, so the three minutes a camera may be away are three seconds
        let s = try #require(Running(env: ["CAMDWELL_HEALTH_HURRY": "60"]), "the server has not been built (swift build -c release --product camdwell)")
        defer { s.clean() }
        let cam = FakeCamera(genericProfile(codec: .h264, audio: .none))
        defer { cam.stop() }
        let told = ServerTests.Box()
        let listener = try #require(FakeListener { c in
            guard let m = c.readMessage(timeout: 5) else { return }
            told.add(String(decoding: m.body, as: UTF8.self))
            c.write("HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
        })
        defer { listener.stop() }
        #expect(s.post("/api/setup", ["password": "test-" + randomToken(8)]).status == 200)
        let owner = s.cookie

        // the monitor's door is shut until a key is made, and opens to that key alone
        s.cookie = ""
        #expect(s.get("/api/health").status == 401 && s.get("/metrics").status == 401 && s.get("/api/health?token=").status == 401)
        s.cookie = owner
        #expect(s.get("/api/health").status == 200)                                    // the owner may look without one
        #expect(s.post("/api/alerts", [:]).status == 400)
        let key = try #require(s.post("/api/alerts", ["healthToken": true]).json["healthToken"] as? String)
        #expect(key.count == 32)
        s.cookie = ""
        #expect(s.get("/api/health?token=" + String(repeating: "0", count: 32)).status == 401)
        let well = s.get("/api/health?token=" + key)
        #expect(well.status == 200 && well.json["ok"] as? Bool == true && (well.json["problems"] as? [String])?.isEmpty == true)
        let bearer = s.ask("GET", "/metrics", raw: Data("GET /metrics HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(key)\r\n\r\n".utf8))
        #expect(bearer.status == 200 && bearer.head.contains("text/plain") && String(decoding: bearer.body, as: UTF8.self).contains("camdwell_uptime_seconds "))
        s.cookie = owner

        // the address is checked before it is kept
        #expect(s.post("/api/alerts", ["address": "ftp://x"]).status == 400)
        #expect(s.post("/api/alerts", ["address": "http://127.0.0.1:\(s.port)/webapi/SurveillanceStation/Webhook/Incoming/v1?token=x"]).status == 400)
        #expect(s.post("/api/alerts", ["test": true]).status == 400)                  // nobody to tell yet
        #expect(s.post("/api/alerts", ["address": "http://127.0.0.1:\(listener.port)/alert?key=secret-in-the-address"]).status == 200)
        #expect(s.post("/api/alerts", ["test": true]).status == 200)
        #expect(told.wait(10) { $0.contains { $0.contains("\"kind\":\"test\"") } }, "the test never reached the address")

        let c = cam.creds()
        #expect(s.post("/api/add-address", ["url": cam.url("main"), "user": c.user, "password": c.password, "name": "Gate"]).status == 200)
        #expect(s.wait(30, "/api/state") { st in ((st["cameras"] as? [[String: Any]])?.first?["live"] as? Bool) == true }, "the camera never came live")
        usleep(4_000_000)                                                             // longer than a fault has to last: none was told
        #expect(!told.all.contains { $0.contains("camera-offline") })
        #expect(s.get("/api/health?token=" + key).status == 200)

        cam.stop()
        #expect(told.wait(60) { $0.contains { $0.contains("\"what\":\"raised\"") && $0.contains("\"kind\":\"camera-offline\"") && $0.contains("\"camera\":\"Gate\"") } }, "nobody was told the camera had gone: \(told.all)")
        let ill = s.get("/api/health?token=" + key)
        #expect(ill.status == 503 && ill.json["ok"] as? Bool == false && ((ill.json["problems"] as? [String])?.first ?? "").hasPrefix("Gate is offline"))
        let figures = String(decoding: s.get("/metrics?token=" + key).body, as: UTF8.self)
        #expect(figures.contains("camdwell_camera_live{camera=\"Gate\",id=\"") && figures.contains("\"} 0\n") && figures.contains("camdwell_problems{kind=\"camera-offline\"} 1\n"))
        let page = s.get("/api/alerts").json
        #expect((page["problems"] as? [[String: Any]])?.first?["kind"] as? String == "camera-offline")
        // what is written down of the telling names the host, never the rest of the address
        let lately = (page["history"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
        #expect(lately.contains { $0.hasPrefix("told 127.0.0.1") } && !lately.contains { $0.contains("secret-in-the-address") })
        #expect(told.all.filter { $0.contains("camera-offline") && $0.contains("raised") }.count == 1)       // once, not every look

        // the fault ends (here: the camera is taken off the list), and that is told too
        let id = ((s.get("/api/state").json["cameras"] as? [[String: Any]])?.first?["id"] as? String) ?? ""
        #expect(s.post("/api/remove", ["id": id]).status == 200)
        #expect(told.wait(30) { $0.contains { $0.contains("\"what\":\"cleared\"") && $0.contains("camera-offline") } }, "nobody was told it was over: \(told.all)")
        #expect(s.get("/api/health?token=" + key).status == 200)
        // with the key switched off the door is shut again
        #expect(s.post("/api/alerts", ["healthToken": false]).json["healthToken"] as? String == "")
        s.cookie = ""
        #expect(s.get("/api/health?token=" + key).status == 401)
    }

    @Test("news the address did not take is tried again; a restart does not tell it twice, and still tells its end", .timeLimit(.minutes(3)))
    func alertsKeepTrying() throws {
        let s = try #require(Running(env: ["CAMDWELL_HEALTH_HURRY": "60"]), "the server has not been built (swift build -c release --product camdwell)")
        defer { s.clean() }
        let cam = FakeCamera(genericProfile(codec: .h264, audio: .none))
        defer { cam.stop() }
        let taken = ServerTests.Box(), tried = ServerTests.Box(), answering = ServerTests.Box()
        let listener = try #require(FakeListener { c in
            guard let m = c.readMessage(timeout: 5) else { return }
            let body = String(decoding: m.body, as: UTF8.self)
            tried.add(body)
            if answering.all.isEmpty { c.write("HTTP/1.1 503 Service Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"); return }
            taken.add(body)
            c.write("HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
        })
        defer { listener.stop() }
        #expect(s.post("/api/setup", ["password": "test-" + randomToken(8)]).status == 200)
        let c = cam.creds()
        #expect(s.post("/api/add-address", ["url": cam.url("main"), "user": c.user, "password": c.password, "name": "Gate"]).status == 200)
        #expect(s.wait(30, "/api/state") { st in ((st["cameras"] as? [[String: Any]])?.first?["live"] as? Bool) == true }, "the camera never came live")
        #expect(s.post("/api/alerts", ["address": "http://127.0.0.1:\(listener.port)/alert"]).status == 200)

        // the camera goes while the address is answering 503: the news is offered, refused, and kept
        cam.stop()
        #expect(tried.wait(60) { $0.contains { $0.contains("camera-offline") && $0.contains("raised") } }, "the news was never offered")
        usleep(1_500_000)
        #expect(taken.all.isEmpty && (s.get("/api/alerts").json["waiting"] as? Int ?? 0) >= 1)
        // the address is back: it hears it without anything new having to happen, and hears it once
        answering.add("yes")
        #expect(taken.wait(20) { $0.contains { $0.contains("camera-offline") && $0.contains("raised") } }, "the news was not tried again")
        usleep(2_000_000)
        #expect(taken.all.filter { $0.contains("raised") }.count == 1 && s.get("/api/alerts").json["waiting"] as? Int == 0)

        // a restart: the fault is still there and is not told a second time...
        s.kill(); s.start()
        usleep(9_000_000)                                           // well past the three (hurried) minutes
        #expect(taken.all.filter { $0.contains("raised") }.count == 1, "told again after a restart: \(taken.all)")
        #expect((s.get("/api/alerts").json["problems"] as? [[String: Any]])?.count == 1)
        // ...and its end is told, in words that fit a camera taken off the list
        let id = ((s.get("/api/state").json["cameras"] as? [[String: Any]])?.first?["id"] as? String) ?? ""
        #expect(s.post("/api/remove", ["id": id]).status == 200)
        #expect(taken.wait(30) { $0.contains { $0.contains("\"what\":\"cleared\"") && $0.contains("no longer watched") } }, "its end was not told: \(taken.all)")

        // an address given while something is wrong hears of it then
        let cam2 = FakeCamera(genericProfile(codec: .h264, audio: .none))
        let c2 = cam2.creds()
        #expect(s.post("/api/alerts", ["address": ""]).status == 200)
        #expect(s.post("/api/add-address", ["url": cam2.url("main"), "user": c2.user, "password": c2.password, "name": "Yard"]).status == 200)
        #expect(s.wait(30, "/api/state") { st in ((st["cameras"] as? [[String: Any]])?.first?["live"] as? Bool) == true }, "the second camera never came live")
        cam2.stop()
        #expect(s.wait(60, "/api/alerts") { a in ((a["problems"] as? [[String: Any]])?.first?["camera"] as? String) == "Yard" }, "the second camera was never seen to go")
        #expect(!taken.all.contains { $0.contains("Yard") })
        #expect(s.post("/api/alerts", ["address": "http://127.0.0.1:\(listener.port)/alert"]).status == 200)
        #expect(taken.wait(20) { $0.contains { $0.contains("\"camera\":\"Yard\"") && $0.contains("raised") } }, "the new address was not told what is wrong now")
    }
}
