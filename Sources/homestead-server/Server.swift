import Foundation
import CamKit

// The Linux edition: a small service with no screen of its own. It finds cameras, keeps their logins, connects to
// each one, and serves a web page that plays them live. Everything a person does is done in a browser.

func log(_ s: String) { FileHandle.standardError.write(Data(("[\(ISO8601DateFormatter().string(from: Date()))] " + s + "\n").utf8)) }

/// One camera picture as the server keeps it. The login is stored with it: on a server there is no Keychain, so the
/// file is readable by the service's own account only.
struct Camera: Codable {
    var id: String
    var name: String
    var ip: String
    var maker: String?
    var model: String?
    var mac: String?
    var picture: Int
    var mainURL: String
    var subURL: String
    var user: String
    var password: String
    var onvif: String?
    var ptzService: String?
    var ptzProfile: String?
}

struct Settings: Codable {
    var salt = ""
    var passwordHash = ""
    var sessions = [String]()           // random tokens of signed-in browsers (the file is private to the service)
    var record: Bool? = nil             // nil = on
    var recFolder: String? = nil        // nil = a "recordings" folder beside these files
    var recFolderUsed: String? = nil    // the folder that has held the recording before (see Recording.markerFound)
    var recDays: Double? = nil          // nil = 3
}

/// Cameras and settings, each in a small JSON file written atomically with owner-only permissions.
final class Store {
    let dir: URL
    private let lock = NSLock()
    private(set) var cameras = [Camera]()
    private(set) var settings = Settings()

    init(dir: URL) {
        self.dir = dir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if let d = try? Data(contentsOf: dir.appendingPathComponent("cameras.json")), let c = try? JSONDecoder().decode([Camera].self, from: d) { cameras = c }
        if let d = try? Data(contentsOf: dir.appendingPathComponent("settings.json")), let s = try? JSONDecoder().decode(Settings.self, from: d) { settings = s }
    }

    private func write<T: Encodable>(_ v: T, _ name: String) {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let d = try? e.encode(v) else { return }
        let tmp = dir.appendingPathComponent("." + name + ".tmp"), dst = dir.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: tmp)
        guard FileManager.default.createFile(atPath: tmp.path, contents: d, attributes: [.posixPermissions: 0o600]) else { return }
        _ = try? FileManager.default.replaceItemAt(dst, withItemAt: tmp)
        if !FileManager.default.fileExists(atPath: dst.path) { try? FileManager.default.moveItem(at: tmp, to: dst) }
    }

    func update(_ f: (inout [Camera]) -> Void) { lock.lock(); f(&cameras); let c = cameras; lock.unlock(); write(c, "cameras.json") }
    func updateSettings(_ f: (inout Settings) -> Void) { lock.lock(); f(&settings); let s = settings; lock.unlock(); write(s, "settings.json") }
    func all() -> [Camera] { lock.lock(); defer { lock.unlock() }; return cameras }
    func current() -> Settings { lock.lock(); defer { lock.unlock() }; return settings }
}

/// One camera's live connection. Frames are wrapped for browsers as they arrive and handed to everyone watching.
final class Feed {
    let cam: Camera
    private let q: DispatchQueue
    private var client: RTSPClient?
    private var gen = 0
    private var failures = 0
    private var stopped = false
    private let lock = NSLock()
    // guarded by `lock`
    private var track: VideoTrack?
    private var initSeg = Data()
    private var gop = [Data]()                         // every fragment since the last complete picture: a new viewer starts from here
    private var viewers = [Int: (Data) -> Void]()
    private var nextViewer = 0
    private var seq: UInt32 = 0
    private var time: UInt64 = 0
    private var lastRTP: UInt32?
    private var frames = 0
    private var lastFrameAt = 0.0
    private var lastKeyAt = 0.0
    private var keyGap = 0.0
    private(set) var status = "Connecting…"
    /// Where everything this camera sends is kept, when recording is on.
    private let rec: Recording?

    init(_ cam: Camera, rec: Recording?) {
        self.cam = cam
        self.rec = rec
        q = DispatchQueue(label: "feed." + cam.id)
    }

    struct Info { let live: Bool; let status: String; let mime: String?; let width: Int; let height: Int; let frames: Int; let trouble: String }
    var info: Info {
        lock.lock(); defer { lock.unlock() }
        let now = Date().timeIntervalSince1970
        let live = track != nil && now - lastFrameAt < 5
        // a camera that sends a complete picture only every ten seconds takes that long to start and to recover
        let gap = lastKeyAt > 0 ? max(keyGap, now - lastKeyAt) : 0
        let trouble = live && gap > 8 ? "slow to start: full pictures \(Int(gap)) s apart" : ""
        return Info(live: live, status: live ? "Live" : status, mime: track?.mime, width: track?.width ?? 0, height: track?.height ?? 0, frames: frames, trouble: trouble)
    }

    func start() { q.async { self.connect() } }
    func stop() { q.async { self.stopped = true; self.gen += 1; self.client?.stop(); self.client = nil } }

    private func connect() {
        guard !stopped, let url = URL(string: cam.subURL) else { return }
        gen += 1
        let g = gen
        client?.stop()
        let c = RTSPClient(url: url, credentials: cam.user.isEmpty ? nil : Credentials(user: cam.user, password: cam.password), queue: q)
        c.onParams = { [weak self] codec, sets in
            guard let self, g == self.gen else { return }
            guard let t = FMP4.track(codec, sets) else { self.say("This camera's video could not be understood."); return }
            self.rec?.params(self.cam.id, codec, sets)
            self.lock.lock()
            if self.track != t {
                // the picture's size or settings changed: viewers must start again from a fresh header
                self.track = t; self.initSeg = FMP4.initSegment(t); self.gop = []; self.lastRTP = nil
                let gone = self.viewers; self.viewers = [:]
                self.lock.unlock()
                for v in gone.values { v(Data()) }             // an empty piece tells a viewer to hang up and reconnect
            } else { self.lock.unlock() }
        }
        c.onFrame = { [weak self] nals, key, rtp in
            guard let self, g == self.gen else { return }
            self.rec?.append(self.cam.id, nals, key: key)
            self.lock.lock()
            if key {
                let now = Date().timeIntervalSince1970
                if self.lastKeyAt > 0 { self.keyGap = now - self.lastKeyAt }
                self.lastKeyAt = now
            }
            guard self.track != nil, key || !self.gop.isEmpty else { self.lock.unlock(); return }
            // how long this picture lasts on screen, from the camera's own clock (guarding against jumps)
            var dur: UInt32 = 3600
            if let last = self.lastRTP { let d = rtp &- last; if d > 0 && d < 90_000 { dur = d } }
            self.lastRTP = rtp
            let frag = FMP4.fragment(sequence: self.seq, time: self.time, duration: dur, nals: nals, key: key)
            self.seq &+= 1; self.time += UInt64(dur)
            if key { self.gop = [] }
            if self.gop.count < 600 { self.gop.append(frag) }
            self.frames += 1
            self.lastFrameAt = Date().timeIntervalSince1970
            if self.failures != 0 { self.failures = 0 }
            let vs = Array(self.viewers.values)
            self.lock.unlock()
            for v in vs { v(frag) }
        }
        c.onClose = { [weak self, weak c] why in
            guard let self, g == self.gen else { return }
            let refused = c?.loginRefused == true
            self.say(refused ? "The camera refused the login." : "No picture: \(why). Trying again…")
            self.failures += 1
            // a refused login is not hammered (cameras lock the account); anything else is retried, more slowly each time
            let wait = refused ? 60.0 : min(3.0 * Double(self.failures), 30)
            self.q.asyncAfter(deadline: .now() + wait) { if g == self.gen { self.connect() } }
        }
        client = c
        c.start()
    }

    private func say(_ s: String) { lock.lock(); status = s; lock.unlock() }

    /// Starts sending this camera to one more browser. Returns what to send first (the header and the pictures since the
    /// last complete one) and a number to stop with; nil while the camera has not sent a complete picture yet.
    func watch(_ sink: @escaping (Data) -> Void) -> (first: [Data], id: Int)? {
        lock.lock(); defer { lock.unlock() }
        guard track != nil, !gop.isEmpty else { return nil }
        nextViewer += 1
        viewers[nextViewer] = sink
        return ([initSeg] + gop, nextViewer)
    }
    func unwatch(_ id: Int) { lock.lock(); viewers[id] = nil; lock.unlock() }
}

final class Server {
    let store: Store
    private var feeds = [String: Feed]()
    private let lock = NSLock()
    private var failures = 0
    private var lockedUntil = 0.0
    private var rec: Recording?
    private var ptz = [String: OnvifClient]()

    var defaultRecFolder: URL { store.dir.appendingPathComponent("recordings", isDirectory: true) }

    init(store: Store) {
        self.store = store
        let s = store.current()
        if s.record ?? true {
            let folder = s.recFolder.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? defaultRecFolder
            let r = Recording(folder: folder, usedBefore: s.recFolder != nil && s.recFolderUsed == folder.path, days: { [store] in store.current().recDays ?? 3 })
            r.onState = { ok, note in log(ok ? "Recording to \(folder.path)" + (note.isEmpty ? "" : " · " + note) : "Recording paused: " + note) }
            if r.markerFound { store.updateSettings { $0.recFolderUsed = folder.path } }
            rec = r
            log(r.available ? "Recording to \(folder.path), keeping \(Int(s.recDays ?? 3)) days" : "Recording paused: " + r.notice)
        } else { log("Recording is switched off") }
        for c in store.all() { feeds[c.id] = Feed(c, rec: rec); feeds[c.id]?.start() }
    }

    private func feed(_ id: String) -> Feed? { lock.lock(); defer { lock.unlock() }; return feeds[id] }

    private func sync() {
        let cams = store.all()
        lock.lock()
        let ids = Set(cams.map { $0.id })
        for (id, f) in feeds where !ids.contains(id) { f.stop(); feeds[id] = nil }
        for c in cams where feeds[c.id] == nil { let f = Feed(c, rec: rec); feeds[c.id] = f; f.start() }
        lock.unlock()
    }

    // MARK: answering

    struct Request { let method: String; let path: String; let query: [String: String]; let headers: [String: String]; let body: Data; let fd: Int32 }

    func send(_ r: Request, _ status: String = "200 OK", type: String = "application/json", extra: [String] = [], _ body: Data) {
        var h = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\n"
        h += "X-Content-Type-Options: nosniff\r\nX-Frame-Options: DENY\r\nReferrer-Policy: no-referrer\r\n"
        for e in extra { h += e + "\r\n" }
        _ = tcpWrite(r.fd, Data((h + "\r\n").utf8) + body)
    }
    func json(_ r: Request, _ o: Any, status: String = "200 OK", extra: [String] = []) {
        send(r, status, extra: extra, (try? JSONSerialization.data(withJSONObject: o)) ?? Data("{}".utf8))
    }
    func fail(_ r: Request, _ status: String, _ why: String) { json(r, ["error": why], status: status) }

    private func token(_ r: Request) -> String? {
        for part in (r.headers["cookie"] ?? "").split(separator: ";") {
            let kv = part.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
            if kv.count == 2, kv[0] == "hs" { return String(kv[1]) }
        }
        return nil
    }
    private func signedIn(_ r: Request) -> Bool { token(r).map { t in store.current().sessions.contains { sameText($0, t) } } ?? false }

    private func newSession(_ r: Request) -> [String] {
        let t = randomHex(32)
        store.updateSettings { $0.sessions.append(t); if $0.sessions.count > 40 { $0.sessions.removeFirst($0.sessions.count - 40) } }
        let secure = (r.headers["x-forwarded-proto"] ?? "").lowercased() == "https"
        return ["Set-Cookie: hs=\(t); Path=/; Max-Age=2592000; HttpOnly; SameSite=Strict\(secure ? "; Secure" : "")"]
    }

    private func body(_ r: Request) -> [String: Any] { (try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any] ?? [:] }

    private func cameraJSON(_ c: Camera) -> [String: Any] {
        let i = feed(c.id)?.info
        return ["id": c.id, "name": c.name, "ip": c.ip, "maker": c.maker ?? "", "model": c.model ?? "", "live": i?.live ?? false, "status": i?.status ?? "Starting…",
                "mime": i?.mime ?? "", "width": i?.width ?? 0, "height": i?.height ?? 0, "frames": i?.frames ?? 0, "ptz": c.ptzProfile != nil && c.ptzService != nil,
                "trouble": i?.trouble ?? ""]
    }

    func handle(_ r: Request) {
        let s = store.current()
        let needsSetup = s.passwordHash.isEmpty
        switch (r.method, r.path) {
        case ("GET", "/"): send(r, type: "text/html; charset=utf-8", Data(Web.page.utf8)); return
        case ("GET", "/api/state"):
            let ok = !needsSetup && signedIn(r)
            json(r, ["needsSetup": needsSetup, "signedIn": ok, "cameras": ok ? store.all().map(cameraJSON) : [], "version": "0.1.0"]); return
        case ("POST", "/api/setup"):
            // the very first visitor chooses the password; after that this door is shut
            guard needsSetup else { fail(r, "409 Conflict", "A password has already been chosen."); return }
            let p = body(r)["password"] as? String ?? ""
            guard p.count >= 8 else { fail(r, "400 Bad Request", "Choose a password of at least 8 characters."); return }
            let salt = randomHex(16)
            store.updateSettings { $0.salt = salt; $0.passwordHash = passwordHash(p, salt: salt); $0.sessions = [] }
            json(r, ["ok": true], extra: newSession(r)); return
        case ("POST", "/api/signin"):
            let now = Date().timeIntervalSince1970
            lock.lock(); let locked = now < lockedUntil; lock.unlock()
            if locked { fail(r, "429 Too Many Requests", "Too many wrong passwords. Wait five minutes and try again."); return }
            let p = body(r)["password"] as? String ?? ""
            if !needsSetup, sameText(passwordHash(p, salt: s.salt), s.passwordHash) {
                lock.lock(); failures = 0; lock.unlock()
                json(r, ["ok": true], extra: newSession(r))
            } else {
                lock.lock(); failures += 1; if failures >= 5 { failures = 0; lockedUntil = now + 300 }; lock.unlock()
                fail(r, "401 Unauthorized", "That password is not right.")
            }
            return
        default: break
        }
        guard !needsSetup, signedIn(r) else { fail(r, "401 Unauthorized", "Sign in first."); return }
        switch (r.method, r.path) {
        case ("POST", "/api/signout"):
            if let t = token(r) { store.updateSettings { $0.sessions.removeAll { $0 == t } } }
            json(r, ["ok": true], extra: ["Set-Cookie: hs=; Path=/; Max-Age=0"])
        case ("POST", "/api/scan"):
            let have = Set(store.all().map { $0.ip })
            let found = CamDiscovery.scan()
            json(r, ["devices": found.map { d in
                ["ip": d.ip, "kind": d.kind.rawValue, "maker": d.brand ?? "", "model": d.model ?? "", "name": d.name ?? "", "mac": d.mac ?? "",
                 "onvif": d.onvif ?? "", "rtspPort": d.rtspPorts.first ?? 554, "have": have.contains(d.ip)] as [String: Any]
            }])
        case ("POST", "/api/connect"):
            connect(r)
        case ("POST", "/api/add-address"):
            let b = body(r)
            let url = (b["url"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            guard url.lowercased().hasPrefix("rtsp://"), let u = URL(string: url), let host = u.host else { fail(r, "400 Bad Request", "A stream address starts with rtsp://"); return }
            let c = Credentials(user: b["user"] as? String ?? u.user ?? "", password: b["password"] as? String ?? u.password ?? "", allowPlain: true)
            let probe = CameraLogin.describe(url, c.user.isEmpty ? nil : c)
            guard probe.status == 200 else {
                fail(r, "400 Bad Request", probe.status == 401 ? "The camera refused the username or password." : probe.status == 0 ? "Nothing answered at that address." : "The camera answered \(probe.status) for that address."); return
            }
            let name = (b["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Camera " + (host.split(separator: ".").last.map(String.init) ?? host)
            store.update { $0.append(Camera(id: UUID().uuidString, name: name, ip: host, maker: nil, model: nil, mac: nil, picture: 0, mainURL: url, subURL: url,
                                            user: c.user, password: c.password, onvif: nil, ptzService: nil, ptzProfile: nil)) }
            sync()
            json(r, ["ok": true])
        case ("POST", "/api/rename"):
            let b = body(r)
            guard let id = b["id"] as? String, let name = (b["name"] as? String)?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { fail(r, "400 Bad Request", "A name is needed."); return }
            store.update { cs in if let i = cs.firstIndex(where: { $0.id == id }) { cs[i].name = String(name.prefix(60)) } }
            json(r, ["ok": true])
        case ("POST", "/api/remove"):
            let id = body(r)["id"] as? String ?? ""
            store.update { $0.removeAll { $0.id == id } }
            sync()
            json(r, ["ok": true])
        case ("GET", _) where r.path.hasPrefix("/live/") && r.path.hasSuffix(".mp4"):
            live(r, String(r.path.dropFirst(6).dropLast(4)))
        case ("GET", _) where r.path.hasPrefix("/play/") && r.path.hasSuffix(".mp4"):
            playBack(r, String(r.path.dropFirst(6).dropLast(4)))
        case ("GET", "/api/recording"):
            json(r, recordingJSON())
        case ("POST", "/api/recording"):
            let b = body(r)
            var restart = false, problem = ""
            if let d = b["days"] as? Double, d >= 1, d <= 365 { store.updateSettings { $0.recDays = d } }
            if let on = b["on"] as? Bool, on != (store.current().record ?? true) { store.updateSettings { $0.record = on }; restart = true }
            if let f = (b["folder"] as? String)?.trimmingCharacters(in: .whitespaces) {
                if f.isEmpty { store.updateSettings { $0.recFolder = nil; $0.recFolderUsed = nil }; rec?.use(folder: defaultRecFolder) }
                else if !f.hasPrefix("/") { problem = "A folder is given by its full path, starting with /" }
                else {
                    let u = URL(fileURLWithPath: f, isDirectory: true)
                    if (try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)) == nil || !FileManager.default.isWritableFile(atPath: u.path) {
                        problem = "Homestead cannot write to \(f). Check that the folder exists and that the service may write there."
                    } else { store.updateSettings { $0.recFolder = u.path; $0.recFolderUsed = u.path }; rec?.use(folder: u) }
                }
            }
            if !problem.isEmpty { fail(r, "400 Bad Request", problem); return }
            var out = recordingJSON()
            if restart { out["restartNeeded"] = true }
            usleep(400_000)                              // let a change of folder take hold before reporting on it
            json(r, restart ? out : recordingJSON())
        case ("POST", "/api/recording/delete"):
            rec?.wipe()
            json(r, recordingJSON())
        case ("POST", "/api/password"):
            let b = body(r), cur = store.current()
            guard sameText(passwordHash(b["old"] as? String ?? "", salt: cur.salt), cur.passwordHash) else { fail(r, "401 Unauthorized", "The current password is not right."); return }
            guard let n = b["new"] as? String, n.count >= 8 else { fail(r, "400 Bad Request", "Choose a password of at least 8 characters."); return }
            let salt = randomHex(16)
            store.updateSettings { $0.salt = salt; $0.passwordHash = passwordHash(n, salt: salt); $0.sessions = [] }     // every browser is signed out
            json(r, ["ok": true], extra: newSession(r))
        case ("GET", "/api/ptz"):
            guard let (c, cam, svc, profile) = ptzFor(r.query["id"] ?? "") else { fail(r, "404 Not Found", "That camera cannot turn."); return }
            _ = cam
            json(r, ["presets": c.presets(service: svc, profile: profile).map { ["id": $0.id, "name": $0.name] }])
        case ("POST", "/api/ptz"):
            let b = body(r)
            guard let (c, _, svc, profile) = ptzFor(b["id"] as? String ?? "") else { fail(r, "404 Not Found", "That camera cannot turn."); return }
            var ok = false
            if let p = b["preset"] as? String { ok = c.goto(service: svc, profile: profile, preset: p) }
            else if b["stop"] as? Bool == true { ok = c.stop(service: svc, profile: profile) }
            else {
                func v(_ k: String) -> Double { min(max((b[k] as? Double) ?? 0, -1), 1) }
                ok = c.move(service: svc, profile: profile, pan: v("pan"), tilt: v("tilt"), zoom: v("zoom"))
            }
            if ok { json(r, ["ok": true]) } else { fail(r, "502 Bad Gateway", "The camera did not accept that.") }
        default:
            fail(r, "404 Not Found", "There is nothing at that address.")
        }
    }

    private func ptzFor(_ id: String) -> (OnvifClient, Camera, URL, String)? {
        guard let cam = store.all().first(where: { $0.id == id }), let svc = cam.ptzService.flatMap({ URL(string: $0) }), let profile = cam.ptzProfile else { return nil }
        lock.lock(); defer { lock.unlock() }
        if let c = ptz[id] { return (c, cam, svc, profile) }
        guard let c = OnvifClient(ip: cam.ip, onvif: cam.onvif, Credentials(user: cam.user, password: cam.password)) else { return nil }
        ptz[id] = c
        return (c, cam, svc, profile)
    }

    private func recordingJSON() -> [String: Any] {
        let s = store.current()
        guard let rec else { return ["on": false, "days": s.recDays ?? 3, "path": s.recFolder ?? defaultRecFolder.path, "default": s.recFolder == nil] }
        let p = rec.place
        return ["on": true, "days": s.recDays ?? 3, "path": p.path, "volume": p.volume, "network": p.network, "available": rec.available, "notice": rec.notice,
                "freeBytes": p.freeBytes, "totalBytes": p.totalBytes, "usedBytes": rec.bytesOnDisk, "perDay": rec.bytesPerDay() ?? -1,
                "reserve": Recording.reserve(total: p.totalBytes), "start": rec.start(), "now": Date().timeIntervalSince1970, "default": s.recFolder == nil]
    }

    /// Plays one camera's recording to a browser from the moment asked for, at the speed asked for, until the browser
    /// leaves or the recording runs out. Pictures are sent a little ahead of when they are due, never in a flood.
    private func playBack(_ r: Request, _ id: String) {
        // only a camera that is really here: the name goes into a folder path, and must not be able to point elsewhere
        guard store.all().contains(where: { $0.id == id }) else { fail(r, "404 Not Found", "That camera is not here."); return }
        guard let rec, let t = Double(r.query["t"] ?? "") else { fail(r, "404 Not Found", "There is no recording."); return }
        let rate = min(max(Double(r.query["rate"] ?? "1") ?? 1, 0.25), 16)
        guard let k = rec.keyframe(id, atOrBefore: t), t - k.t <= 15, let p = rec.paramSet(id, k.pv), let track = FMP4.track(p.0, p.1) else {
            fail(r, "404 Not Found", "Nothing was recorded then."); return
        }
        let head = "HTTP/1.1 200 OK\r\nContent-Type: video/mp4\r\nConnection: close\r\nCache-Control: no-store\r\nX-Start: \(k.t)\r\nX-Mime: \(track.mime)\r\n\r\n"
        guard tcpWrite(r.fd, Data(head.utf8) + FMP4.initSegment(track)) else { return }
        var f = k, seq: UInt32 = 0, time: UInt64 = 0
        let began = Date().timeIntervalSince1970
        while true {
            guard f.pv == k.pv, let nals = rec.read(id, f) else { return }                  // the picture's settings changed: the page asks again from here
            var next = rec.next(id, after: f)
            if next == nil { for _ in 0..<20 { usleep(100_000); next = rec.next(id, after: f); if next != nil { break } } }     // caught up with now: wait a moment
            let dur = next.map { UInt32(min(max(($0.t - f.t) * 90_000, 1), 90_000)) } ?? 3600
            guard tcpWrite(r.fd, FMP4.fragment(sequence: seq, time: time, duration: dur, nals: nals, key: f.key)) else { return }
            seq &+= 1; time += UInt64(dur)
            guard let n = next, n.t - f.t <= 15 else { return }                              // the end of this stretch of recording
            f = n
            // no more than a second ahead of the viewer
            while (f.t - k.t) / rate - (Date().timeIntervalSince1970 - began) > 1.0 { usleep(40_000) }
        }
    }

    /// Tries one login on the devices the user ticked. Each device is tried once per press and at most six at a time.
    private func connect(_ r: Request) {
        let b = body(r)
        let user = (b["user"] as? String ?? "").trimmingCharacters(in: .whitespaces), password = b["password"] as? String ?? ""
        let devices = b["devices"] as? [[String: Any]] ?? []
        guard !user.isEmpty, !devices.isEmpty, devices.count <= 200 else { fail(r, "400 Bad Request", "Tick at least one device and type a username."); return }
        let existing = store.all()
        var results = [[String: Any]](repeating: [:], count: devices.count)
        var added = [Camera]()
        let rl = NSLock()
        let ops = OperationQueue()
        ops.maxConcurrentOperationCount = 6
        for (i, d) in devices.enumerated() {
            ops.addOperation {
                guard let ip = d["ip"] as? String, ipValue(ip) != nil else { return }
                var dev = FoundDevice(ip: ip, brand: (d["maker"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                                      onvif: (d["onvif"] as? String).flatMap { $0.isEmpty ? nil : $0 }, rtspPort: d["rtspPort"] as? Int ?? 554)
                dev.mac = (d["mac"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                dev.model = (d["model"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                dev.name = (d["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                if d["kind"] as? String == "recorder" { dev.kind = .recorder }
                var out: [String: Any] = ["ip": ip]
                switch CameraLogin.login(dev, Credentials(user: user, password: password)) {
                case .ok(let det):
                    out["result"] = "ok"; out["pictures"] = det.channels.count
                    var mine = [Camera]()
                    for (k, ch) in det.channels.enumerated() {
                        // adding a device again keeps the names and identities its pictures already have
                        let old = existing.first { $0.ip == ip && $0.picture == k }
                        let tail = String(ip.split(separator: ".").last ?? "")
                        let base = (dev.kind == .recorder ? "Recorder " : "Camera ") + tail
                        mine.append(Camera(id: old?.id ?? UUID().uuidString, name: old?.name ?? (det.channels.count == 1 ? base : "\(base) · \(k + 1)"), ip: ip,
                                           maker: det.manufacturer ?? dev.brand, model: det.model ?? dev.model, mac: dev.mac, picture: k,
                                           mainURL: ch.main.url, subURL: ch.sub.url, user: user, password: password,
                                           onvif: dev.onvif, ptzService: det.ptzService, ptzProfile: ch.ptzProfile))
                    }
                    rl.lock(); added += mine; rl.unlock()
                case .wrongPassword: out["result"] = "wrong"
                case .noVideo(let why): out["result"] = "novideo"; out["why"] = why
                case .unreachable: out["result"] = "unreachable"
                }
                rl.lock(); results[i] = out; rl.unlock()
            }
        }
        ops.waitUntilAllOperationsAreFinished()
        if !added.isEmpty {
            let ips = Set(added.map { $0.ip })
            store.update { cs in cs.removeAll { ips.contains($0.ip) }; cs += added.sorted { ($0.ip, $0.picture) < ($1.ip, $1.picture) } }
            // a login or address may have changed: restart those feeds
            lock.lock(); for c in added { feeds[c.id]?.stop(); feeds[c.id] = nil }; lock.unlock()
            sync()
        }
        json(r, ["results": results])
    }

    /// Streams one camera to a browser for as long as the browser stays. The connection's own thread does the writing.
    private func live(_ r: Request, _ id: String) {
        guard let f = feed(id) else { fail(r, "404 Not Found", "That camera is not here."); return }
        let cond = NSCondition()
        var queue = [Data](), queued = 0, over = false
        var started: (first: [Data], id: Int)?
        // a camera that has only just connected may need a moment before its first complete picture
        for _ in 0..<40 {
            started = f.watch { d in
                cond.lock()
                if d.isEmpty || queued > 8_000_000 { over = true } else { queue.append(d); queued += d.count }     // a viewer that cannot keep up is let go
                cond.signal(); cond.unlock()
            }
            if started != nil { break }
            usleep(250_000)
        }
        guard let s = started else { fail(r, "503 Service Unavailable", "This camera has no picture yet."); return }
        defer { f.unwatch(s.id) }
        let head = "HTTP/1.1 200 OK\r\nContent-Type: video/mp4\r\nConnection: close\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nX-Mime: \(f.info.mime ?? "")\r\n\r\n"
        var first = Data(head.utf8)
        for d in s.first { first.append(d) }
        guard tcpWrite(r.fd, first) else { return }
        while true {
            cond.lock()
            while queue.isEmpty && !over { if !cond.wait(until: Date().addingTimeInterval(20)) { over = true } }
            let batch = queue; queue = []; queued = 0
            let stop = over
            cond.unlock()
            var out = Data()
            for d in batch { out.append(d) }
            if !out.isEmpty, !tcpWrite(r.fd, out) { return }
            if stop { return }
        }
    }

    // MARK: listening

    func run(port: UInt16) {
        let l = listenTCP(port: port, loopbackOnly: false)
        guard l >= 0 else { log("Port \(port) is already in use. Is Homestead running twice?"); exit(1) }
        log("Homestead is serving on port \(port)")
        let cl = NSLock()
        var open = 0
        while let c = acceptTCP(l) {
            // a flood of connections must not be able to exhaust the machine: beyond 150 at once, new ones are turned away
            cl.lock(); let busy = open >= 150; if !busy { open += 1 }; cl.unlock()
            if busy { _ = tcpWrite(c.fd, Data("HTTP/1.1 503 Service Unavailable\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".utf8)); tcpClose(c.fd); continue }
            Thread.detachNewThread { [self] in
                defer { tcpClose(c.fd); cl.lock(); open -= 1; cl.unlock() }
                var buf = Data()
                let sep = Data("\r\n\r\n".utf8)
                var headEnd: Range<Data.Index>?
                while headEnd == nil, buf.count < 65536 {
                    guard let d = tcpRead(c.fd) else { return }
                    buf.append(d); headEnd = buf.range(of: sep)
                }
                guard let he = headEnd else { return }
                let lines = String(decoding: buf[..<he.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                var headers = [String: String]()
                for line in lines.dropFirst() { if let i = line.firstIndex(of: ":") { headers[line[..<i].lowercased()] = line[line.index(after: i)...].trimmingCharacters(in: .whitespaces) } }
                let need = min(Int(headers["content-length"] ?? "0") ?? 0, 1_000_000)
                var body = Data(buf[he.upperBound...])
                while body.count < need { guard let d = tcpRead(c.fd) else { return }; body.append(d) }
                let parts = (lines.first ?? "").split(separator: " ")
                guard parts.count >= 2 else { return }
                let target = String(parts[1]).split(separator: "?", maxSplits: 1)
                var query = [String: String]()
                if target.count > 1 { for kv in target[1].split(separator: "&") { let p = kv.split(separator: "=", maxSplits: 1); if p.count == 2 { query[String(p[0])] = String(p[1]).removingPercentEncoding ?? "" } } }
                // a web page on another site must not be able to give orders to this server through the visitor's browser
                if parts[0] != "GET", let o = headers["origin"], let host = headers["host"], !o.hasSuffix("//" + host) { _ = tcpWrite(c.fd, Data("HTTP/1.1 403 Forbidden\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".utf8)); return }
                self.handle(Request(method: String(parts[0]), path: String(target.first ?? "/"), query: query, headers: headers, body: body.prefix(need), fd: c.fd))
            }
        }
    }
}
