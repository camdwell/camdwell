import Foundation
import CamKit

// The Linux edition: a small service with no screen of its own. It finds cameras, keeps their logins, connects to
// each one, and serves a web page that plays them live. Everything a person does is done in a browser.

func log(_ s: String) { FileHandle.standardError.write(Data(("[\(ISO8601DateFormatter().string(from: Date()))] " + s + "\n").utf8)) }

/// One camera picture as the server keeps it. The login is stored with it: on a server there is no Keychain, so the
/// file is readable by the service's own account only.
struct Camera: Codable {
    var allowBasic: Bool? = nil
    var multipart: Bool? = nil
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
    /// Movement detection for this camera alone: "off", "low", "medium" or "high"; nil follows the main setting.
    var detect: String?
    /// The wall this camera is shown on; nil or empty = the main "Home" wall.
    var group: String?
    /// A view-only camera (recorded elsewhere, e.g. on an NVR): connected only while someone is watching it, never recorded or analysed here.
    var liveOnly: Bool?
    /// The recorder (NVR/DVR) that keeps a view-only camera's footage, for looking back: its address, this camera's
    /// track on it, and its make ("hik" or "uniview"). The recorder's login is kept with the settings.
    var nvrHost: String?
    var nvrTrack: String?
    var nvrVendor: String?
    /// For a camera shown through a relay: the camera's own address and login, where turn-and-zoom commands go.
    var ptzHost: String?
    var ptzUser: String?
    var ptzPassword: String?
    /// For a camera on a recorder's coax input: the recorder channel that turn-and-zoom commands are sent through
    /// (the recorder is `nvrHost`, its login is kept with the settings).
    var ptzChannel: Int?
    /// The sound this camera was last heard to send ("aac" or "pcm", and its rate), remembered so that a camera
    /// that is only connected while someone watches can still be offered with its speaker button.
    var audioKind: String?
    var audioRate: Int?
}

struct Settings: Codable {
    var clients: [ClientKey]? = nil
    var homeWebhook: String? = nil
    var plans: [String:RecordingPlan]? = nil
    var salt = ""
    var passwordHash = ""
    var sessions = [String]()           // random tokens of signed-in browsers (the file is private to the service)
    var record: Bool? = nil             // nil = on
    var recFolder: String? = nil        // nil = a "recordings" folder beside these files
    var recFolderUsed: String? = nil    // the folder that has held the recording before (see Recording.markerFound)
    var recDays: Double? = nil          // nil = 3
    var detect: Bool? = nil             // nil = on (it only does anything where FFmpeg is installed)
    var sensitivity: String? = nil      // low, medium (nil) or high
    var detector: String? = nil         // address of an object-detection service; nil = movement only
    var recorders: [String: [String: String]]? = nil    // logins of recorders whose footage can be looked back through: address -> user, pass
    var archive: String? = nil          // a folder of recordings kept by a Synology Surveillance Station; nil = /mnt/surveillance when it is there
    var fullFolder: String? = nil       // where full-quality recordings go; nil = full-quality recording is off
    var fullFolderUsed: String? = nil   // (as written by earlier builds: the one folder used before)
    var fullFoldersUsed: [String]? = nil    // every folder that has held them: such a folder's marker must be there, or its disk is not
    var fullDays: Double? = nil         // nil = 5
    var fullCameras: [String: FullRule]? = nil      // the cameras recorded in full quality (by id), and what is kept of each
    var hooks: [HookRule]? = nil        // detections from outside (the tracker): see Hooks.swift
    var snapDays: Double? = nil         // how long the library of their pictures is kept; nil = 30
    var snapGB: Double? = nil           // and how much of the disk it may take; nil = 2
    var logins: [Login]? = nil          // signed-in browsers and apps, each ending thirty days after it began (see Health.swift)
    var viewerSalt: String? = nil
    var viewerHash: String? = nil       // a second password, for someone who may watch and look back and change nothing
    var alertAddress: String? = nil     // an address told (POST, JSON) when something goes wrong, and when it is right again
    var healthToken: String? = nil      // the key to /api/health and /metrics; nil = they answer no one
    var stillToken: String? = nil       // the key to /still/<camera>.jpg for another system; nil = only the signed in get a picture
    var recognise: Bool? = nil          // the server's own detector of people, vehicles, cats and dogs; nil = off (see Recognise.swift)
    var recogniseNot: [String]? = nil   // the cameras it leaves alone (by id); nil = it looks at every recorded camera
    var recogniseSize: [String: Double]? = nil      // camera -> how tall a thing must be, as a share of the picture's height; none = 0.05
    var devices: [String]? = nil        // SHA-256 of the device marks given to browsers and apps where the owner signed in (see `knownDevice`)
}

/// Cameras and settings, each in a small JSON file written atomically with owner-only permissions.
final class Store {
    let dir: URL
    private let lock = NSLock()
    private(set) var cameras = [Camera]()
    private(set) var settings = Settings()

    let config: LocalConfig
    init(dir: URL, config: LocalConfig) {
        self.config = config
        self.dir = dir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if let c: [Camera] = load("cameras.json") { cameras = c }
        if let s: Settings = load("settings.json") { settings = s }
    }

    /// Reads one of the files. Each file that reads properly is copied aside, and that copy is used if the file is
    /// later missing or damaged (a power cut or a full disk at the wrong moment): losing settings.json would otherwise
    /// leave the server asking the next visitor to choose a new password.
    private func load<T: Decodable>(_ name: String) -> T? {
        let u = dir.appendingPathComponent(name), spare = dir.appendingPathComponent(name + ".bak")
        if let d = try? Data(contentsOf: u), let v = try? JSONDecoder().decode(T.self, from: d) {
            try? FileManager.default.removeItem(at: spare)
            if FileManager.default.createFile(atPath: spare.path, contents: d, attributes: [.posixPermissions: 0o600]) == false { log("Could not keep a spare copy of \(name).") }
            return v
        }
        let had = FileManager.default.fileExists(atPath: u.path)
        if let d = try? Data(contentsOf: spare), let v = try? JSONDecoder().decode(T.self, from: d) {
            log("\(name) was \(had ? "damaged" : "missing"); using the spare copy kept at the last start.")
            if had { _ = try? FileManager.default.removeItem(at: dir.appendingPathComponent(name + ".damaged")); try? FileManager.default.moveItem(at: u, to: dir.appendingPathComponent(name + ".damaged")) }
            return v
        }
        if had { log("\(name) could not be read and there is no spare copy; starting without it.") }
        return nil
    }

    /// Makes the spare copy of the settings again from what is on disk now.
    func respare() {
        let u = dir.appendingPathComponent("settings.json"), spare = dir.appendingPathComponent("settings.json.bak")
        guard let d = try? Data(contentsOf: u), (try? JSONDecoder().decode(Settings.self, from: d)) != nil else { return }
        try? FileManager.default.removeItem(at: spare)
        _ = FileManager.default.createFile(atPath: spare.path, contents: d, attributes: [.posixPermissions: 0o600])
    }

    @discardableResult
    private func write<T: Encodable>(_ v: T, _ name: String) -> Bool {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let d = try? e.encode(v) else { return false }
        let tmp = dir.appendingPathComponent("." + name + ".tmp"), dst = dir.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: tmp)
        guard FileManager.default.createFile(atPath: tmp.path, contents: d, attributes: [.posixPermissions: 0o600]) else { log("Could not save \(name)."); return false }
        // rename() swaps the new file in in one step: the old file is there until the new one is
        if rename(tmp.path, dst.path) != 0 { log("Could not save \(name): \(String(cString: strerror(errno)))"); return false }
        return true
    }

    // saved while the lock is held, so two changes at once cannot write over each other's half-made file
    func update(_ f: (inout [Camera]) -> Void) { lock.lock(); defer { lock.unlock() }; f(&cameras); write(cameras, "cameras.json") }
    @discardableResult
    func updateSettings(_ f: (inout Settings) -> Void) -> Bool { lock.lock(); defer { lock.unlock() }; f(&settings); return write(settings, "settings.json") }
    /// As `updateSettings`, but a change that cannot be saved is not made either: a restart would undo it unseen.
    func saveSettings(_ f: (inout Settings) -> Void) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let before = settings
        f(&settings)
        if write(settings, "settings.json") { return true }
        settings = before
        return false
    }
    func all() -> [Camera] { lock.lock(); defer { lock.unlock() }; return cameras }
    func current() -> Settings { lock.lock(); defer { lock.unlock() }; return config.applying(to: settings) }
}

/// One camera's live connection. Frames are wrapped for browsers as they arrive and handed to everyone watching.
final class Feed {
    let cam: Camera
    private let q: DispatchQueue
    private var jpegInput: MotionJPEGInput?
    private var client: RTSPClient?
    private var gen = 0
    private var failures = 0
    private var stopped = false
    private let lock = NSLock()
    // guarded by `lock`
    private var track: VideoTrack?
    private var initSeg = Data()
    private var inband = [Data]()                      // the camera's sets now, when they are not the header's own
    private var fresh = [Data]()                       // sets altered since the last picture: the next picture carries them
    private var gop = [Data]()                         // every fragment since the last complete picture: a new viewer starts from here
    private var viewers = [Int: (Data) -> Void]()
    private var nextViewer = 0
    private var seq: UInt32 = 0
    private var time: UInt64 = 0
    private var lastRTP: UInt32?
    private var frames = 0
    private var lastFrameAt = 0.0
    private var lastDataAt = 0.0                       // anything at all from the camera, understood or not (for the watchdog)
    private var lastKeyAt = 0.0
    private var keyNals = [Data]()                     // the newest complete picture, for a still of the moment
    private var keyAt = 0.0
    /// The newest complete picture as the camera sent it, with what is needed to decode it; nil when there has been
    /// none for half a minute (the camera is away), so that an old picture is never passed off as the moment.
    var lastKeyframe: (codec: RTSPClient.Codec, sets: [Data], nals: [Data])? {
        lock.lock(); defer { lock.unlock() }
        let now = Date().timeIntervalSince1970
        return keyNals.isEmpty || sets.isEmpty || now - keyAt > 30 || now < keyAt ? nil : (codec, sets, keyNals)
    }
    private var keyGap = 0.0
    private var keys = KeyWatch()                      // this connection's wait for its first complete picture
    private(set) var status = "Connecting…"
    /// Where everything this camera sends is kept, when recording is on.
    private let rec: Recording?
    /// Looks at this camera's complete pictures for movement, where that is possible.
    let watcher: Watcher?
    private var sets = [Data]()
    private var codec = RTSPClient.Codec.h264
    // sound, guarded by `lock`
    private var audio: AudioFormat?
    private var listeners = [Int: (Data) -> Void]()
    private var nextListener = 0

    private let gate: RecordingGate
    init(_ cam: Camera, rec: Recording?, watcher: Watcher?, signals: RecordingSignals = RecordingSignals()) {
        gate = RecordingGate(cam.id, signals)
        self.cam = cam
        self.rec = rec
        self.watcher = watcher
        q = DispatchQueue(label: "feed." + cam.id)
    }

    struct Info { let live: Bool; let status: String; let mime: String?; let width: Int; let height: Int; let frames: Int; let trouble: String; let audio: AudioFormat? }
    var info: Info {
        lock.lock(); defer { lock.unlock() }
        let now = Date().timeIntervalSince1970
        let live = track != nil && now - lastFrameAt < 5
        // a camera that sends a complete picture only every ten seconds takes that long to start and to recover
        let gap = lastKeyAt > 0 ? max(keyGap, now - lastKeyAt) : 0
        let trouble = live ? KeyWatch.note(gap: gap.rounded(.down), waited: keys.waited) : ""
        return Info(live: live, status: live ? "Live" : status, mime: track?.mime, width: track?.width ?? 0, height: track?.height ?? 0, frames: frames, trouble: trouble,
                    audio: live ? audio : nil)
    }

    private var wantedAt = Date().timeIntervalSince1970
    /// Someone asked for this camera just now.
    func touch() { lock.lock(); wantedAt = Date().timeIntervalSince1970; lock.unlock() }
    /// Nobody is watching or listening, and nobody has asked for a while.
    var idle: Bool { lock.lock(); defer { lock.unlock() }; return viewers.isEmpty && listeners.isEmpty && Date().timeIntervalSince1970 - wantedAt > 45 }

    func start() {
        q.async { self.connect() }
        // A camera can keep its connection open and answer keep-alives while sending no pictures at all. Half a
        // minute of that is treated like a dropped connection: nothing else would ever notice.
        let w = DispatchSource.makeTimerSource(queue: q)
        w.schedule(deadline: .now() + 30, repeating: 15)
        w.setEventHandler { [weak self] in
            // while a retry is already waiting its turn (above all after a refused login, which must not be
            // hammered) this keeps out of the way
            guard let self, !self.stopped, self.client != nil, !self.waiting else { return }
            self.lock.lock(); let last = self.lastDataAt; self.lock.unlock()
            let now = Date().timeIntervalSince1970
            guard now - max(last, self.connectedAt) > 30 else { return }
            self.say("No picture: the camera stopped sending. Trying again…")
            self.connect()
        }
        w.resume()
        q.async { if self.stopped { w.cancel() } else { self.watchdog = w } }
    }
    func stop() { q.async { self.stopped = true; self.gen += 1; self.jpegInput?.stop(); self.jpegInput = nil; self.client?.stop(); self.client = nil; self.watchdog?.cancel(); self.watchdog = nil }; watcher?.stop() }
    private var watchdog: DispatchSourceTimer?
    private var connectedAt = 0.0
    private var waiting = false                        // the connection closed and the next try is already timed

    private func connect() {
        guard !stopped, let url = URL(string: cam.subURL) else { return }
        gen += 1
        let g = gen
        connectedAt = Date().timeIntervalSince1970
        waiting = false
        jpegInput?.stop(); jpegInput = nil
        client?.stop()
        gate.reset { rec?.endSegment(cam.id) }
        lock.lock(); keys.reset(); lock.unlock()
        let c = RTSPClient(url: url, credentials: cam.user.isEmpty ? nil : Credentials(user: cam.user, password: cam.password, allowPlain: cam.allowBasic == true), queue: q)
        c.onParams = { [weak self] codec, sets in
            guard let self, g == self.gen else { return }
            guard let t = FMP4.track(codec, sets) else { self.say("This camera's video could not be understood."); return }
            let rec = self.rec, id = self.cam.id
            self.gate.settings(ends: !FMP4.sameShape((self.codec, self.sets), (codec, sets)), finish: { rec?.endSegment(id) }) {
                rec?.params(id, codec, sets)
            }
            self.lock.lock()
            let altered = self.sets != sets
            if altered || self.codec != codec { self.keyNals = [] }     // a picture never goes with settings it was not sent with
            self.sets = sets; self.codec = codec               // under the lock: read by whoever asks for a still
            if let had = self.track, had.sameShape(as: t) {
                // only the sets themselves were altered (some cameras alter one every few seconds, and not only at a
                // complete picture): viewers stay. The very next picture carries the new sets, and so does each
                // complete picture after it for as long as they are not the header's own.
                self.inband = had.sets == sets ? [] : sets
                if altered { self.fresh = sets }
                self.lock.unlock()
            } else if self.track != t {
                // the picture's size or kind changed: viewers must start again from a fresh header
                self.inband = []; self.fresh = []
                self.track = t; self.initSeg = FMP4.initSegment(t); self.gop = []; self.lastRTP = nil
                let gone = self.viewers; self.viewers = [:]
                self.lock.unlock()
                for v in gone.values { v(Data()) }             // an empty piece tells a viewer to hang up and reconnect
            } else { self.lock.unlock() }
        }
        c.onFrame = { [weak self] nals, key, rtp in
            guard let self, g == self.gen else { return }
            if let rec = self.rec {
                let id = self.cam.id
                self.gate.push(key: key, bytes: nals.reduce(0) { $0 + $1.count + 4 }, finish: { rec.endSegment(id) }) {
                    rec.append(id, nals, key: key, rtp: rtp, at: $0)
                }
            }
            self.lock.lock()
            self.lastDataAt = Date().timeIntervalSince1970
            _ = self.keys.arrived(key: key, waiting: self.gop.isEmpty, now: self.lastDataAt)
            if key, let w = self.watcher, let t = self.track {
                w.keyframe(codec: self.codec, sets: self.sets, nals: nals, width: t.width, height: t.height)
            }
            if key {
                let now = Date().timeIntervalSince1970
                if self.lastKeyAt > 0 { self.keyGap = now - self.lastKeyAt }
                self.lastKeyAt = now
                self.keyNals = nals; self.keyAt = now
            }
            guard self.track != nil, key || !self.gop.isEmpty else { self.lock.unlock(); return }
            // how long this picture lasts on screen, from the camera's own clock (guarding against jumps)
            var dur: UInt32 = 3600
            if let last = self.lastRTP { let d = rtp &- last; if d > 0 && d < 90_000 { dur = d } }
            self.lastRTP = rtp
            let frag = FMP4.fragment(sequence: self.seq, time: self.time, duration: dur, nals: !self.fresh.isEmpty ? self.fresh + nals : key && !self.inband.isEmpty ? self.inband + nals : nals, key: key)
            self.fresh = []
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
        c.onAudioFormat = { [weak self] f in
            guard let self, g == self.gen else { return }
            self.lock.lock()
            let changed = self.audio != nil && self.audio != f
            self.audio = f
            let gone = changed ? self.listeners : [:]
            if changed { self.listeners = [:] }
            self.lock.unlock()
            if changed { self.gate.reset { self.rec?.endSegment(self.cam.id) } }
            for l in gone.values { l(Data()) }
        }
        c.onAudio = { [weak self] d, rtp in
            guard let self, g == self.gen else { return }
            self.lock.lock()
            guard let f = self.audio else { self.lock.unlock(); return }
            let ls = Array(self.listeners.values)
            self.lock.unlock()
            if let rec = self.rec {
                let id = self.cam.id
                self.gate.push(key: false, bytes: d.count, finish: { rec.endSegment(id) }) {
                    rec.appendAudio(id, f, d, rtp: rtp, at: $0)
                }
            }
            for l in ls { l(d) }
        }
        c.onClose = { [weak self, weak c] why in
            guard let self, g == self.gen else { return }
            self.lock.lock(); self.audio = nil; let gone = self.listeners; self.listeners = [:]; self.lock.unlock()
            for l in gone.values { l(Data()) }
            let refused = c?.loginRefused == true
            self.say(refused ? "The camera refused the login." : "No picture: \(why). Trying again…")
            self.failures += 1
            // a refused login is not hammered (cameras lock the account); anything else is retried, more slowly each time
            let wait = refused ? 60.0 : min(3.0 * Double(self.failures), 30)
            self.waiting = true
            self.q.asyncAfter(deadline: .now() + wait) { if g == self.gen { self.connect() } }
        }
        client = c
        if cam.multipart == true {
            let bridge = MotionJPEGInput(c, queue:q)
            jpegInput = bridge
            bridge.start(url, cam)
        } else { c.start() }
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

    /// Starts handing this camera's sound to one more listener, as the camera sends it. An empty piece means "hang up".
    func listen(_ sink: @escaping (Data) -> Void) -> (format: AudioFormat, id: Int)? {
        lock.lock(); defer { lock.unlock() }
        guard let a = audio else { return nil }
        nextListener += 1
        listeners[nextListener] = sink
        return (a, nextListener)
    }
    func unlisten(_ id: Int) { lock.lock(); listeners[id] = nil; lock.unlock() }
}

final class Server {
    let homeAssistant = HomeAssistant()
    let liveBoxes = LiveBoxes()
    let recordingSignals: RecordingSignals
    let store: Store
    private var feeds = [String: Feed]()
    private let lock = NSLock()
    /// Wrong passwords, counted per asker (see `asker`) and over the whole server.
    private var strikes = [String: (times: [Double], until: Double)]()
    private var allStrikes = [Double]()
    // One credential writer in addition to the two bounded sign-in lanes.
    // Never wait for this gate while holding the store lock or a sign-in lane.
    private let credentialGate = NSLock()
    private var hashWaiting = 0                     // sign-ins waiting for their password to be worked out
    private let hashTurn = DispatchSemaphore(value: 1)
    private var lastSweep = 0.0                     // when `strikes` was last swept of old counts
    private var knownWaiting = 0                    // the same, for sign-ins from a device where the owner has signed in before
    private let knownTurn = DispatchSemaphore(value: 1)
    /// Proxies whose word is taken for who is really asking (`CAMDWELL_TRUSTED_PROXIES`, addresses separated by commas, such as the
    /// machine that runs a Cloudflare tunnel; 127.0.0.1 when the proxy runs on this machine). None unless named: a proxy that passes
    /// on what the caller wrote in these headers would let any caller say they are someone else.
    static let trustedProxies: Set<String> = Set((ProcessInfo.processInfo.environment["CAMDWELL_TRUSTED_PROXIES"] ?? "")
        .split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init).filter { ipValue($0) != nil })
    /// Set to `1` when the service is reachable only through a trusted TLS-terminating proxy. Forwarded protocol
    /// headers are ignored unless the TCP peer itself is listed above.
    static let requireHTTPS = ProcessInfo.processInfo.environment["CAMDWELL_REQUIRE_HTTPS"] == "1"
    private static func isTrustedHTTPS(_ r: Request) -> Bool {
        trustedProxies.contains(r.from) && (r.headers["x-forwarded-proto"] ?? "").lowercased() == "https"
    }
    private var muxBusy = 0                         // threads feeding walls of cameras just now
    /// The newest turn-and-zoom order of each camera, and the lock that lets one at a time reach it: an older order that
    /// was overtaken while it waited is not sent at all.
    private var ptzOrder = [String: Int](), ptzGate = [String: NSLock]()
    private var rec: Recording?
    /// The picture last made of each camera for `/still/`, and when (guarded by `lock`).
    private var stills = [String: (at: Double, jpeg: Data)]()
    /// The full-quality recording, when a folder has been chosen for it, and the connections that feed it.
    private var vault: Vault?
    private var fullFeeds = [String: FullFeed]()
    private let fullLock = NSLock()
    private var finishing = false                           // guarded by `fullLock`

    /// Why a folder cannot be used, in words that say what to do. Under systemd (as installed) the service may only
    /// write to folders it has been allowed: that is the usual reason, and it is said with the exact fix.
    static func cannotWrite(_ f: String, mustExist: Bool) -> String {
        var isDir: ObjCBool = false
        let there = FileManager.default.fileExists(atPath: f, isDirectory: &isDir)
        if there, !isDir.boolValue { return "\(f) is a file, not a folder." }
        let systemd = ProcessInfo.processInfo.environment["INVOCATION_ID"] != nil
        // systemd takes a path with spaces in it only in quotes
        let unitPath = f.contains(" ") ? "\"-\(f)\"" : "-\(f)"
        let allow = "On this machine run  systemctl edit camdwell  and add the two lines  [Service]  and  ReadWritePaths=\(unitPath)  then  systemctl restart camdwell."
        if !there {
            if mustExist { return "There is no folder at \(f). Connect the disk or share first (Camdwell does not make the place a share is meant to be mounted at)." }
            return systemd ? "Camdwell cannot make a folder at \(f). Check that the disk is connected. The Camdwell service may also not be allowed to write there: \(allow)"
                           : "Camdwell cannot make a folder at \(f). Check that the disk is connected and that the account Camdwell runs as may write there."
        }
        let user = ProcessInfo.processInfo.environment["USER"] ?? "camdwell"
        if systemd {
            return "Camdwell may not write to \(f). The service is only allowed folders it has been given: \(allow) If it is already allowed, the folder itself must let the account \(user) write (check its owner and, for a network share, how the share maps users)."
        }
        return "Camdwell cannot write to \(f). Check that the account \(user) may write there."
    }

    /// Before the program stops: what each camera has in hand is written and its file closed.
    func finish() {
        fullLock.lock(); defer { fullLock.unlock() }            // not in the middle of a change of folder or cameras
        if finishing { return }
        finishing = true
        lock.lock(); let v = vault, old = fullFeeds; fullFeeds = [:]; lock.unlock()
        for f in old.values { f.stop() }
        v?.stop()
    }
    private var ptz = [String: OnvifClient]()
    private var chanPTZ = [String: RecorderPTZ]()
    let events: EventLog
    /// The server's own detector of people, vehicles and animals (see Recognise.swift).
    let recogniser: Recogniser
    /// Detections from outside: their rules' state and what has happened to them.
    let hooks = HookDesk()
    /// What is wrong, and who has been told (see Health.swift).
    let alerts: AlertDesk
    let alertPost = AlertPost()
    let startedAt = Date().timeIntervalSince1970
    private var healthTimer: DispatchSourceTimer?

    /// What the server knows of itself now, as plain values for the judging in Health.swift.
    func healthFacts() -> HealthFacts {
        let s = store.current(), now = Date().timeIntervalSince1970
        lock.lock(); let small = feeds, v = vault, fulls = fullFeeds, r = rec; lock.unlock()
        var f = HealthFacts(now: now, started: startedAt)
        let recHealth = Dictionary((r?.health() ?? []).map { ($0.camera, $0) }, uniquingKeysWith: { a, _ in a })
        let fullHealth = Dictionary((v?.health() ?? []).map { ($0.camera, $0) }, uniquingKeysWith: { a, _ in a })
        let chosen = s.fullFolder == nil ? [:] : (s.fullCameras ?? [:])
        for c in store.all() where !(c.liveOnly ?? false) {
            let i = small[c.id]?.info
            var one = HealthFacts.Cam(id: c.id, name: c.name, live: i?.live ?? false, status: i?.status ?? "")
            one.expectsContinuous = s.plans?[c.id].map { $0.mode(now) == "c" && $0.mode(now - 120) == "c" } ?? true
            if let h = recHealth[c.id] { one.recLastWrite = h.lastWrite; one.recDropped = h.dropped; one.recErrors = h.errors; one.recPauses = h.pauses }
            if chosen[c.id] != nil, URL(string: c.mainURL)?.host != nil {
                one.full = true; one.fullStatus = fulls[c.id]?.status ?? "Not connected"
                if let h = fullHealth[c.id] { one.fullLastWrite = h.lastWrite; one.fullDropped = h.dropped; one.fullErrors = h.errors; one.fullPauses = h.pauses; one.sourceJumps = h.sourceJumps; one.hevcBreaks = h.hevcBreaks; one.shortFiles = h.shortFiles }
            }
            f.cams.append(one)
        }
        if let r {
            let p = r.place
            f.rec = HealthFacts.Disk(on: true, available: r.available, notice: r.notice, free: p.freeBytes, total: p.totalBytes, reserve: Recording.reserve(total: p.totalBytes))
        }
        if let v {
            let sp = v.space
            f.full = HealthFacts.Disk(on: true, available: v.available, notice: v.notice, free: sp.free, total: sp.total, reserve: Recording.reserve(total: sp.total))
        }
        if s.recognise ?? false { f.recognition = recogniser.report.figures }
        return f
    }
    /// Their pictures, kept for a time of their own (see Snapshots.swift).
    let snaps: SnapshotLibrary

    /// The newest complete picture of a camera as it was sent, from its full-quality stream when that is being
    /// recorded and sending, otherwise from the stream the wall shows. nil when neither has sent one in half a minute.
    func keyframe(for id: String) -> (codec: RTSPClient.Codec, sets: [Data], nals: [Data])? {
        lock.lock(); let full = fullFeeds[id], small = feeds[id]; lock.unlock()
        return full?.lastKeyframe ?? small?.lastKeyframe
    }
    private var tidy: DispatchSourceTimer?
    private var idleTimer: DispatchSourceTimer?

    var detection: DetectionSettings {
        let s = store.current()
        return DetectionSettings(nvidia: store.config.nvidia, on: s.detect ?? true, sensitivity: MotionDetector.Sensitivity(rawValue: s.sensitivity ?? "") ?? .medium,
                                 detector: s.detector ?? "", minConfidence: 0.45)
    }

    private func newFeed(_ c: Camera) -> Feed {
        let id = c.id
        if c.liveOnly ?? false { return Feed(c, rec: nil, watcher: nil) }
        // a picture in which something moved is offered to the server's own detector, which takes it or leaves it at once
        let desk = recogniser, signals = recordingSignals, overlay = liveBoxes
        return Feed(c, rec: rec, watcher: Watcher(camera: c.id, events: events, began: { [weak self] time in
            guard let self, let address = self.store.current().homeWebhook else { return }
            let name = self.store.all().first { $0.id == id }?.name ?? ""
            self.homeAssistant.send(address, kind: "motion", camera: name, time: time)
        }, moved: { rgb, w, h, t, box in
            overlay.put(id, t, [Recognition.Seen(label:"Motion",score:1,box:box)])
            signals.trigger(id, t)
            desk.offer(camera: id, rgb: rgb, width: w, height: h, at: t, moved: box) }) { [weak self] in
            guard let self else { return DetectionSettings(on: false, sensitivity: .medium, detector: "", minConfidence: 0.45) }
            var d = self.detection
            d.plan = self.store.current().plans?[id]
            // a camera may have a setting of its own (a view of a busy road is better left quiet)
            if let own = self.store.all().first(where: { $0.id == id })?.detect {
                if own == "off" { d.on = false } else if let s = MotionDetector.Sensitivity(rawValue: own) { d.sensitivity = s }
            }
            return d
        }, signals: signals)
    }

    var defaultRecFolder: URL { store.dir.appendingPathComponent("recordings", isDirectory: true) }

    init(store: Store) {
        self.store = store
        recordingSignals = RecordingSignals(store.current().plans ?? [:])
        events = EventLog(folder: store.dir.appendingPathComponent("events", isDirectory: true))
        recogniser = Recogniser(folder: store.dir.appendingPathComponent("detector", isDirectory: true))
        alerts = AlertDesk(told: Server.alertsKept(store.dir), at: Date().timeIntervalSince1970)
        // sign-ins kept by earlier builds had no date: they begin their thirty days now
        store.updateSettings { s in
            guard !s.sessions.isEmpty else { return }
            let now = Date().timeIntervalSince1970
            s.logins = (s.logins ?? []) + s.sessions.map { Login(token: Self.storedSessionToken($0), made: now) }
            s.sessions = []
        }
        // Earlier releases persisted bearer cookies verbatim. Convert them once so the settings file contains only
        // one-way digests; the old cookies remain valid until their usual expiry.
        if store.current().logins?.contains(where: { !$0.token.hasPrefix("sha256:") }) == true {
            store.updateSettings { s in
                s.logins = (s.logins ?? []).map { login in
                    guard !login.token.hasPrefix("sha256:") else { return login }
                    var migrated = login
                    migrated.token = Self.storedSessionToken(login.token)
                    return migrated
                }
            }
        }
        store.respare()                 // so that the spare copy does not bring the undated ones back
        snaps = SnapshotLibrary(folder: store.dir.appendingPathComponent("snapshots", isDirectory: true), keep: { [store] in
            let s = store.current()
            return SnapshotLibrary.Keep(days: s.snapDays ?? 30, bytes: Int64((s.snapGB ?? 2) * 1e9))
        })
        let s = store.current()
        if s.record ?? true {
            let folder = s.recFolder.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? defaultRecFolder
            let r = Recording(folder: folder, usedBefore: s.recFolder != nil && s.recFolderUsed == folder.path, days: { [store] in store.current().recDays ?? 3 })
            r.onState = { ok, note in log(ok ? "Recording" + (note.isEmpty ? " is on" : ": " + note) : "Recording paused: " + note) }
            if r.markerFound { store.updateSettings { $0.recFolderUsed = folder.path } }
            rec = r
            log(r.available ? "Recording to \(folder.path), keeping \(Int(s.recDays ?? 3)) days" : "Recording paused: " + r.notice)
        } else { log("Recording is switched off") }
        recogniser.settings = { [weak self] in self?.recognition ?? RecogniseSettings() }
        recogniser.overlay = { [weak self] job, found in self?.liveBoxes.put(job.camera,job.at,found) }
        recogniser.seen = { [weak self] job, seen in self?.builtInSeen(job, seen) }
        recogniser.sync()               // fetched and opened on a thread of its own: nothing below waits for it
        for c in store.all() where !(c.liveOnly ?? false) { feeds[c.id] = newFeed(c); feeds[c.id]?.start() }
        syncFull()
        // view-only cameras are connected when someone looks at them, and let go a little after the last viewer leaves
        let it = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        it.schedule(deadline: .now() + 20, repeating: 20)
        it.setEventHandler { [weak self] in
            guard let self else { return }
            let only = Set(self.store.all().filter { $0.liveOnly ?? false }.map { $0.id })
            self.lock.lock()
            for (id, f) in self.feeds where only.contains(id) && f.idle { f.stop(); self.feeds[id] = nil }
            self.lock.unlock()
        }
        it.resume()
        idleTimer = it
        log(FFmpeg.path == nil ? "Movement detection is off: FFmpeg is not installed (apt install ffmpeg)" : "Movement detection uses \(FFmpeg.path!)")
        // events point into the recording: when the recording they point into has gone, so do they
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        t.schedule(deadline: .now() + 60, repeating: 600)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            let days = self.store.current().recDays ?? 3
            let oldest = max(self.rec?.start() ?? 0, Date().timeIntervalSince1970 - days * 86_400)
            self.events.drop(before: oldest)
        }
        t.resume()
        tidy = t
        let h = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        h.schedule(deadline: .now() + Server.healthEvery, repeating: Server.healthEvery)
        h.setEventHandler { [weak self] in self?.healthLook() }
        h.resume()
        healthTimer = h
    }

    private func feed(_ id: String) -> Feed? { lock.lock(); defer { lock.unlock() }; return feeds[id] }

    /// The feed for a camera someone wants to see now: a view-only camera is connected at this moment if it is not already.
    private func demand(_ id: String) -> Feed? {
        lock.lock(); defer { lock.unlock() }
        if let f = feeds[id] { f.touch(); return f }
        guard let c = store.all().first(where: { $0.id == id }), c.liveOnly ?? false else { return nil }
        let f = newFeed(c); feeds[id] = f; f.start()
        return f
    }

    private func sync() {
        let cams = store.all()
        lock.lock()
        let ids = Set(cams.map { $0.id })
        for (id, f) in feeds where !ids.contains(id) { f.stop(); feeds[id] = nil }
        for c in cams where feeds[c.id] == nil && !(c.liveOnly ?? false) { let f = newFeed(c); feeds[c.id] = f; f.start() }
        lock.unlock()
        syncFull()
    }

    /// Brings the full-quality recording into line with the settings: the folder, which cameras, and what is kept.
    private func syncFull() {
        fullLock.lock(); defer { fullLock.unlock() }            // one change at a time; the server's own lock is not held over the disk
        if finishing { return }
        let s = store.current(), cams = store.all()             // read once this change has its turn: never an older request's view
        lock.lock(); let had = vault; lock.unlock()
        var now = had
        if had?.folder.path != s.fullFolder {
            // the folder changed, or recording was switched off: the old connections go, and what they had in hand is written
            lock.lock(); let old = fullFeeds; fullFeeds = [:]; vault = nil; lock.unlock()
            for f in old.values { f.stop() }
            had?.stop()
            now = nil
            if let path = s.fullFolder {
                let used = (s.fullFoldersUsed ?? []) + (s.fullFolderUsed.map { [$0] } ?? [])
                // Once the folder has been found (and so marked), it is remembered as used: from then on an empty folder
                // at that path, which is what an unmounted share leaves, is never taken for it.
                let store = self.store
                let v = Vault(folder: URL(fileURLWithPath: path, isDirectory: true), usedBefore: used.contains(path), onState: { ok, note in
                    log(ok ? "Full-quality recording" + (note.isEmpty ? " is on" : ": " + note) : "Full-quality recording paused: " + note)
                    if ok, !(store.current().fullFoldersUsed ?? []).contains(path) { store.updateSettings { $0.fullFoldersUsed = ($0.fullFoldersUsed ?? []) + [path] } }
                })
                log("Full-quality recording to \(path)")         // whether the folder is there is said once it has been looked at
                now = v
            }
        }
        lock.lock(); defer { lock.unlock() }
        vault = now
        guard let v = now else { return }
        let days = s.fullDays ?? 5
        v.keepDefault = Vault.Keep(days: days)
        let rules = s.fullCameras ?? [:]
        // only cameras that are here and have a full-quality address
        let chosen = cams.filter { rules[$0.id] != nil && URL(string: $0.mainURL)?.host != nil }
        v.cameras(chosen.map { c in
            let r = rules[c.id]!
            return (id: c.id, name: c.name, keep: Vault.Keep(days: r.days ?? days, bytes: Int64((r.gb ?? 0) * 1e9)))
        })
        let ids = Set(chosen.map { $0.id })
        for (id, f) in fullFeeds where !ids.contains(id) || chosen.first(where: { $0.id == id }).map({ $0.mainURL != f.cam.mainURL || $0.user != f.cam.user || $0.password != f.cam.password }) == true {
            f.stop(); fullFeeds[id] = nil
        }
        for c in chosen where fullFeeds[c.id] == nil { let f = FullFeed(c, vault: v, signals: recordingSignals); fullFeeds[c.id] = f; f.start() }
    }

    private func fullJSON() -> [String: Any] {
        let s = store.current(), cams = store.all()
        lock.lock(); let v = vault, feeds = fullFeeds; lock.unlock()
        let rules = s.fullCameras ?? [:]
        let health = Dictionary(uniqueKeysWithValues: (v?.health() ?? []).map { ($0.camera, $0) })
        var list = [[String: Any]]()
        for c in cams where rules[c.id] != nil {
            var status = feeds[c.id]?.status ?? (URL(string: c.mainURL)?.host == nil ? "This camera has no full-quality address." : "Not connected")
            if status == "Recording", v?.available != true { status = "Paused: the recording disk is not there" }      // pictures arrive, but are not kept
            var one: [String: Any] = ["id": c.id, "name": c.name, "status": status, "scheduled": s.plans?[c.id]?.week.contains(where: { $0 != "c" }) ?? false]
            if let d = rules[c.id]?.days { one["days"] = d }
            if let g = rules[c.id]?.gb { one["gb"] = g }
            if let h = health[c.id] {
                one["pauses"] = h.pauses; one["longestPause"] = h.longestPause
                one["hevcBreaks"] = h.hevcBreaks; one["sourceJumps"] = h.sourceJumps; one["shortFiles"] = h.shortFiles
                one["files"] = h.files; one["bytes"] = h.bytes; one["oldest"] = h.oldest; one["dropped"] = h.dropped
                one["errors"] = h.errors; one["lastError"] = h.lastError; one["lastWrite"] = h.lastWrite
            }
            list.append(one)
        }
        var out: [String: Any] = ["on": s.fullFolder != nil, "days": s.fullDays ?? 5, "cameras": list, "now": Date().timeIntervalSince1970]
        if let p = s.fullFolder { out["path"] = p }
        if let v {
            out["available"] = v.available; out["notice"] = v.notice; out["usedBytes"] = v.bytesOnDisk
            let sp = v.space
            out["freeBytes"] = sp.free; out["totalBytes"] = sp.total; out["reserve"] = Recording.reserve(total: sp.total)
            // On the disk Camdwell itself lives on: fine when that is what was meant, and the one sign there is that a
            // share's folder was chosen while the share was not connected (the folder then belongs to the disk under it).
            let d = v.disk
            if d != 0, d == Vault.disk(of: store.dir) { out["sameDisk"] = true }
        }
        return out
    }

    // MARK: answering

    struct Request { let method: String; let path: String; let query: [String: String]; let headers: [String: String]; let body: Data; let fd: Int32; var from = ""; var viewer = false }

    func send(_ r: Request, _ status: String = "200 OK", type: String = "application/json", extra: [String] = [], _ body: Data) {
        // a picture that may be kept says so; anything else is never kept, and is never told both
        let keeps = extra.contains { $0.lowercased().hasPrefix("cache-control:") }
        var h = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n" + (keeps ? "" : "Cache-Control: no-store\r\n")
        h += "X-Content-Type-Options: nosniff\r\nX-Frame-Options: DENY\r\nReferrer-Policy: no-referrer\r\n"
        for e in extra { h += e + "\r\n" }
        _ = tcpWrite(r.fd, Data((h + "\r\n").utf8) + body)
    }
    func json(_ r: Request, _ o: Any, status: String = "200 OK", extra: [String] = []) {
        send(r, status, extra: extra, (try? JSONSerialization.data(withJSONObject: o)) ?? Data("{}".utf8))
    }
    func fail(_ r: Request, _ status: String, _ why: String) { json(r, ["error": why], status: status) }

    /// What a browser may do with the page: everything comes from this server (the page's own script and style are written into
    /// it), nothing may frame it, and nothing in it can be pointed at another site.
    static let pagePolicy = "Content-Security-Policy: default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; "
        + "img-src 'self' data: blob:; media-src 'self' blob:; connect-src 'self'; object-src 'none'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'"

    /// Whether a host is a numbered address on a private network: 10.x, 172.16 to 172.31, 192.168.x, the range VPNs such as
    /// Tailscale hand out (100.64 to 100.127), or this machine itself.
    static func homely(_ host: String) -> Bool {
        guard let a = ipValue(host) else { return false }
        return a >> 24 == 10 || a >> 20 == (172 << 4 | 1) || a >> 16 == (192 << 8 | 168) || a >> 22 == (100 << 2 | 1) || a >> 24 == 127
    }

    private func token(_ r: Request) -> String? {
        for part in (r.headers["cookie"] ?? "").split(separator: ";") {
            let kv = part.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
            if kv.count == 2, kv[0] == "hs" { return String(kv[1]) }
        }
        return nil
    }
    private static func storedSessionToken(_ raw: String) -> String { "sha256:" + sha256Hex(of: Data(raw.utf8)) }
    enum Role { case owner, viewer }
    /// Who is asking: nobody, the owner, or someone who signed in with the watching password. A sign-in that has
    /// run its thirty days is nobody's.
    private func role(_ r: Request) -> Role? {
        guard let t = token(r) else { return nil }
        let now = Date().timeIntervalSince1970
        var found: Role?
        // every sign-in is compared in full, so how long this takes says nothing about how close a guess was
        let digest = Self.storedSessionToken(t)
        for l in store.current().logins ?? [] where sameText(l.token, digest) && l.alive(at: now) { found = (l.viewer ?? false) ? .viewer : .owner }
        return found
    }
    private func signedIn(_ r: Request) -> Bool { role(r) != nil }

    /// Counts one try at a password from this address, before the password is worked out: five tries in five minutes, then five
    /// minutes' wait. Counting first means a burst of guesses sent at once cannot all slip past the limit. A right password
    /// wipes the count. False when the address has to wait.
    private func admit(_ who: String) -> Bool {
        let now = Date().timeIntervalSince1970
        lock.lock(); defer { lock.unlock() }
        // old counts fade after five minutes, and the table cannot grow without end: it is swept at most every ten seconds,
        // and if it is still huge then, only the askers made to wait are kept
        if strikes.count > 2000, now - lastSweep > 10 {
            lastSweep = now
            strikes = strikes.filter { $0.value.until > now || ($0.value.times.last ?? 0) > now - 300 }
            if strikes.count > 20000 { strikes = strikes.filter { $0.value.until > now } }
        }
        var e = strikes[who] ?? (times: [], until: 0)
        if now < e.until { return false }
        e.times.removeAll { $0 < now - 300 }
        // five tries already counted: this one waits five minutes, and so does every one after it until then
        if e.times.count >= 5 { e.times = []; e.until = now + 300; strikes[who] = e; return false }
        e.times.append(now)
        strikes[who] = e
        return true
    }
    /// The owner's password wipes the address's count. The watching password only takes back the one try it used, so that
    /// someone who knows it cannot wipe the count between guesses at the owner's password.
    private func rightPassword(_ who: String, owner: Bool) {
        lock.lock(); defer { lock.unlock() }
        if owner { strikes[who] = nil } else { forgetTry(who) }
    }
    /// Takes back the newest try counted for this address (one that was never worked out, or was right). Call with `lock` held.
    private func forgetTry(_ who: String) {
        guard var e = strikes[who], !e.times.isEmpty else { return }
        e.times.removeLast(); strikes[who] = e
    }
    private func refundTry(_ who: String) { lock.lock(); forgetTry(who); lock.unlock() }
    private func wrongPassword() {
        let now = Date().timeIntervalSince1970
        lock.lock(); defer { lock.unlock() }
        allStrikes.removeAll { $0 < now - 300 }
        allStrikes.append(now)
    }
    /// Works a sign-in's passwords out, one sign-in at a time, so that guesses sent together cannot keep every core busy.
    /// When wrong passwords are arriving from many addresses at once (forty in five minutes), each sign-in is also made to
    /// wait three seconds: a guesser who changes address is slowed to a crawl, and the owner can still get in. nil when
    /// too many are already waiting their turn.
    /// A sign-in from a device where the owner has signed in before (`known`) takes a lane of its own, which strangers' guesses
    /// cannot fill and which is never slowed: however many addresses guess at once, the owner's own devices still get in.
    private func workedOut<T>(known: Bool = false, _ work: () -> T) -> T? {
        let now = Date().timeIntervalSince1970
        lock.lock()
        if known {
            if knownWaiting >= 4 { lock.unlock(); return nil }
            knownWaiting += 1
            lock.unlock()
            knownTurn.wait()
            defer { knownTurn.signal(); lock.lock(); knownWaiting -= 1; lock.unlock() }
            return work()
        }
        if hashWaiting >= 8 { lock.unlock(); return nil }
        hashWaiting += 1
        allStrikes.removeAll { $0 < now - 300 }
        let slow = allStrikes.count >= 40
        lock.unlock()
        hashTurn.wait()
        defer { hashTurn.signal(); lock.lock(); hashWaiting -= 1; lock.unlock() }
        if slow { Thread.sleep(forTimeInterval: 3) }
        return work()
    }

    /// Who is asking, for counting wrong passwords. A device where the owner has signed in before is counted by its own mark,
    /// so that strangers' guesses from the same address (a household behind one router, everyone behind a tunnel) do not shut
    /// it out. Anyone else is counted by their address: the socket's own, or, when the socket is a proxy named in
    /// `CAMDWELL_TRUSTED_PROXIES`, the address that proxy says it is passing on: the last `X-Forwarded-For` (the one the proxy
    /// itself added: Cloudflare does, and nginx with `proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for`). Without
    /// it, everyone behind the proxy shares the proxy's count, as when no proxy is named. An IPv6 address counts by its first
    /// four groups, which one subscriber usually holds all of; an IPv4 address written as IPv6 counts as itself.
    func asker(_ r: Request) -> String {
        if let d = knownDevice(r) { return "device " + String(d.prefix(16)) }
        return "address " + Server.client(r)
    }
    static func client(_ r: Request) -> String {
        guard trustedProxies.contains(r.from) else { return r.from }
        let a = (r.headers["x-forwarded-for"]?.split(separator: ",").last.map(String.init) ?? "").trimmingCharacters(in: .whitespaces)
        if let v4 = ipValue(a) { return ipString(v4) }
        if let v6 = ipv6Prefix(a) { return v6 }
        return r.from
    }
    /// The first four groups of an IPv6 address written in any of its usual forms; nil for anything else.
    static func ipv6Prefix(_ s: String) -> String? {
        guard s.contains(":"), s.count <= 45, s.allSatisfy({ $0.isHexDigit || $0 == ":" || $0 == "." }) else { return nil }
        let halves = s.components(separatedBy: "::")
        guard halves.count <= 2 else { return nil }
        let head = halves[0].isEmpty ? [] : halves[0].split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        let tail = halves.count == 2 && !halves[1].isEmpty ? halves[1].split(separator: ":", omittingEmptySubsequences: false).map(String.init) : []
        // an IPv4 address carried at the end (::ffff:1.2.3.4, ::1.2.3.4, 64:ff9b::1.2.3.4) is that IPv4 address
        if let last = (tail.last ?? head.last), last.contains(".") {
            guard let v4 = ipValue(last) else { return nil }
            return ipString(v4)
        }
        let groups = halves.count == 2 ? head + Array(repeating: "0", count: max(0, 8 - head.count - tail.count)) + tail : head
        guard groups.count == 8, groups.prefix(4).allSatisfy({ !$0.isEmpty && $0.count <= 4 && $0.allSatisfy(\.isHexDigit) }) else { return nil }
        return groups.prefix(4).map { String(UInt16($0, radix: 16) ?? 0, radix: 16) }.joined(separator: ":") + "::/64"
    }

    /// The device mark this request carries, when it is one the server gave where the owner signed in: its SHA-256, as kept.
    private func knownDevice(_ r: Request) -> String? {
        var mark = ""
        for part in (r.headers["cookie"] ?? "").split(separator: ";") {
            let kv = part.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
            if kv.count == 2, kv[0] == "hd" { mark = String(kv[1]) }
        }
        guard mark.count == 48, mark.allSatisfy(\.isHexDigit) else { return nil }
        let h = sha256Hex(of: Data(mark.utf8))
        var found = false
        for d in store.current().devices ?? [] where sameText(d, h) { found = true }
        return found ? h : nil
    }
    /// After the owner's password was right: a device mark for this browser or app, unless it already has one. The newest
    /// twenty are kept. It only lets the device past strangers' guesses; it opens nothing by itself.
    private func deviceMark(_ r: Request) -> [String] {
        if knownDevice(r) != nil { return [] }
        let mark = randomHex(24), h = sha256Hex(of: Data(mark.utf8))
        store.updateSettings { $0.devices = Array((($0.devices ?? []) + [h]).suffix(20)) }
        let secure = Self.isTrustedHTTPS(r)
        return ["Set-Cookie: hd=\(mark); Path=/api/; Max-Age=31536000; HttpOnly; SameSite=Strict\(secure ? "; Secure" : "")"]
    }

    private func newSession(_ r: Request, viewer: Bool = false) -> [String] {
        let t = randomHex(32), now = Date().timeIntervalSince1970
        store.updateSettings { $0.logins = Login.adding(Login(token: Self.storedSessionToken(t), made: now, viewer: viewer ? true : nil), to: $0.logins ?? [], at: now) }
        let secure = Self.isTrustedHTTPS(r)
        return ["Set-Cookie: hs=\(t); Path=/; Max-Age=2592000; HttpOnly; SameSite=Strict\(secure ? "; Secure" : "")"]
    }

    /// The moment a request asks for (`t=`), when it is a real one: "nan", "inf" and dates far from now are not.
    private func moment(_ r: Request) -> Double? {
        guard let t = Double(r.query["t"] ?? ""), t.isFinite, t > 0, t < Date().timeIntervalSince1970 + 86_400 else { return nil }
        return t
    }

    /// How fast to play (`rate=`): a quarter to sixteen times, and plain speed for anything that is not a number.
    private func speed(_ r: Request) -> Double {
        guard let v = Double(r.query["rate"] ?? "1"), v.isFinite else { return 1 }
        return min(max(v, 0.25), 16)
    }

    func body(_ r: Request) -> [String: Any] { (try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any] ?? [:] }

    /// Whether a camera has a full-quality stream apart from the lighter one the wall shows.
    static func twoStreams(_ c: Camera) -> Bool { c.mainURL != c.subURL && URL(string: c.mainURL)?.host != nil }

    private func cameraJSON(_ c: Camera) -> [String: Any] {
        let i = feed(c.id)?.info
        let viaRecorder = c.nvrHost != nil && c.nvrTrack != nil && store.current().recorders?[c.nvrHost ?? ""] != nil
        // what the camera sends now, or what it was last heard to send
        var kind = c.audioKind ?? "", rate = c.audioRate ?? 0
        if let a = i?.audio {
            kind = a.kind == .aac ? "aac" : "pcm"; rate = a.rate
            if kind != c.audioKind || rate != c.audioRate {
                store.update { cs in if let k = cs.firstIndex(where: { $0.id == c.id }) { cs[k].audioKind = kind; cs[k].audioRate = rate } }
            }
        }
        return ["lookBack": c.liveOnly == true ? (viaRecorder || archive?.folder(ip: c.ip, name: c.name) != nil) : (rec != nil || archive?.folder(ip: c.ip, name: c.name) != nil), "recorder": c.nvrHost ?? "", "group": c.group ?? "", "liveOnly": c.liveOnly ?? false,
                "id": c.id, "name": c.name, "ip": c.ip, "maker": c.maker ?? "", "model": c.model ?? "", "live": i?.live ?? false, "status": i?.status ?? "Starting…",
                "mime": i?.mime ?? "", "width": i?.width ?? 0, "height": i?.height ?? 0, "frames": i?.frames ?? 0, "ptz": (c.ptzProfile != nil && c.ptzService != nil) || (c.ptzChannel != nil && viaRecorder),
                "trouble": i?.trouble ?? "", "detect": c.detect ?? "", "audio": kind, "audioRate": rate,
                // turn and zoom through the recorder: whether it is set up that way, and whether it could be (a Hikvision recorder whose login is saved)
                "hd": Server.twoStreams(c), "ptzRecorder": c.ptzChannel != nil, "ptzRecorderCan": viaRecorder && c.nvrVendor == "hik" && (Int(c.nvrTrack ?? "") ?? 0) >= 100]
    }

    func handle(_ r: Request) {
        if Self.requireHTTPS && !Self.isTrustedHTTPS(r) {
            fail(r, "400 Bad Request", "This server accepts requests only through its configured HTTPS proxy.")
            return
        }
        // Serialize setup and password changes from authorization through session issuance.
        // Take the snapshot after waiting so a revoked session cannot authorize a queued change.
        let writing = r.method == "POST" && ["/api/setup", "/api/password", "/api/viewer", "/api/clients"].contains(r.path)
        if writing { credentialGate.lock() }
        defer { if writing { credentialGate.unlock() } }
        let s = store.current()
        let needsSetup = s.passwordHash.isEmpty
        if !needsSetup, r.path == "/mcp" || r.path.hasPrefix("/api/v1/") { clientRequest(r); return }
        switch (r.method, r.path) {
        case ("GET", "/"): send(r, type: "text/html; charset=utf-8", extra: [Server.pagePolicy], Data(Web.page.utf8)); return
        case ("GET", "/favicon.svg"), ("GET", "/favicon.ico"): send(r, type: "image/svg+xml", extra: ["Cache-Control: public, max-age=86400"], Data(Web.icon.utf8)); return
        case ("GET", "/api/state"):
            let who = needsSetup ? nil : role(r)
            let ok = who != nil
            json(r, ["needsSetup": needsSetup, "signedIn": ok, "viewer": who == .viewer, "cameras": ok ? store.all().map(cameraJSON) : [], "version": Server.version]); return
        case ("GET", "/api/health"), ("GET", "/metrics"):
            // a monitor's door: its own key, or the owner's sign-in. Anyone else learns nothing, not even that it is here.
            guard healthKeyFits(r) || (!needsSetup && role(r) == .owner) else { fail(r, "401 Unauthorized", "This needs the health key."); return }
            if r.path == "/metrics" { metricsAnswer(r) } else { healthAnswer(r) }
            return
        case ("POST", "/api/setup"):
            // the very first visitor chooses the password; after that this door is shut
            guard needsSetup else { fail(r, "409 Conflict", "A password has already been chosen."); return }
            let p = body(r)["password"] as? String ?? ""
            guard p.count >= 8 else { fail(r, "400 Bad Request", "Choose a password of at least 8 characters."); return }
            let salt = randomHex(16)
            guard let hash = argon2idPasswordHash(p, salt: salt) else { fail(r, "503 Service Unavailable", "Secure password hashing is unavailable. Install the Argon2 runtime and restart Camdwell."); return }
            var won = false                 // decided where the settings are changed, so two first visitors at one moment cannot both win
            store.updateSettings { if $0.passwordHash.isEmpty { $0.salt = salt; $0.passwordHash = hash; $0.sessions = []; $0.logins = []; won = true } }
            guard won else { fail(r, "409 Conflict", "A password has already been chosen."); return }
            json(r, ["ok": true], extra: newSession(r) + deviceMark(r)); return
        case ("GET", _) where r.path.hasPrefix("/still/") && r.path.hasSuffix(".jpg") && stillKeyFits(r):
            // another system's door to a picture of the moment: its own key, and nothing else is opened by it
            still(r, String(r.path.dropFirst(7).dropLast(4))); return
        case (_, Server.hookPath) where r.method == "GET" || r.method == "POST":
            // the tracker's door: no session, the rule's token is the key (as with Surveillance Station)
            hookIntake(r); return
        case ("POST", "/api/signin"):
            // who is asking is worked out once: everything below counts against the same asker
            let who = asker(r), b = body(r)
            guard admit(who) else { fail(r, "429 Too Many Requests", "Too many wrong passwords. Wait five minutes and try again."); return }
            let p = b["password"] as? String ?? ""
            // both are worked out every time, so how long a wrong password takes does not say whether a watching password exists
            let vh = s.viewerHash ?? ""
            guard let fits = workedOut(known: who.hasPrefix("device "), { (passwordHashMatches(p, salt: s.salt, stored: s.passwordHash),
                                         passwordHashMatches(p, salt: s.viewerSalt ?? "none", stored: vh.isEmpty ? "-" : vh) && !vh.isEmpty) }) else {
                refundTry(who)   // the password was never looked at, so it does not count as a try
                fail(r, "429 Too Many Requests", "Too many sign-ins at once. Try again in a moment."); return
            }
            let asOwner = fits.0, asViewer = fits.1
            guard !needsSetup, asOwner || asViewer else {
                wrongPassword()
                fail(r, "401 Unauthorized", "That password is not right.")
                return
            }
            // Verification can finish after a reset. Recheck both roles under the writer
            // gate before migrating a hash, issuing a cookie or remembering a device.
            credentialGate.lock()
            defer { credentialGate.unlock() }
            let current = store.current()
            guard current.salt == s.salt, current.passwordHash == s.passwordHash,
                  current.viewerSalt == s.viewerSalt, current.viewerHash == s.viewerHash else {
                refundTry(who)
                fail(r, "409 Conflict", "Credentials changed. Please sign in again.")
                return
            }
            if asOwner {
                rightPassword(who, owner: true)
                if !s.passwordHash.hasPrefix("$argon2id$"), let upgraded = argon2idPasswordHash(p, salt: s.salt) {
                    store.updateSettings { $0.passwordHash = upgraded }
                }
                // a device mark only where it is asked for (the page and the apps ask): a script that signs in without keeping
                // cookies would otherwise push the owner's real devices off the list
                json(r, ["ok": true], extra: newSession(r) + (b["remember"] as? Bool == true ? deviceMark(r) : []))
            } else {
                rightPassword(who, owner: false)
                if !vh.hasPrefix("$argon2id$"), let upgraded = argon2idPasswordHash(p, salt: s.viewerSalt ?? "none") {
                    store.updateSettings { $0.viewerHash = upgraded }
                }
                json(r, ["ok": true, "viewer": true], extra: newSession(r, viewer: true))
            }
            return
        default: break
        }
        // `signedOut` lets the page tell an ended sign-in from a wrong password typed into a form (also a 401)
        guard !needsSetup, let who = role(r) else { json(r, ["error": "Sign in first.", "signedOut": true], status: "401 Unauthorized"); return }
        // The watching password opens what is named in `viewerMay` and nothing else: a door added later is shut to it
        // until someone decides otherwise.
        if who == .viewer, !Server.viewerMay(r.method, r.path) { fail(r, "403 Forbidden", "This sign-in can watch and look back. It cannot change anything."); return }
        var r = r; r.viewer = who == .viewer
        if r.method == "POST", ["/api/recording","/api/full","/api/detection","/api/snapshots"].contains(r.path),
           store.config.locked(r.path, body(r)) {
            fail(r, "409 Conflict", "This setting is managed by YAML. Edit the file and restart Camdwell."); return
        }
        switch (r.method, r.path) {
        case ("GET", "/api/live-boxes"):
            json(r, ["cameras":detection.on ? liveBoxes.current(store.all()) : [:]])
        case ("GET", "/api/config"):
            json(r, ["path":store.config.path, "data":store.dir.path, "present":store.config.present, "controls":store.config.controls])
        case ("GET", "/api/config/example"):
            send(r, type:"application/yaml", extra:["Content-Disposition: attachment; filename=\"config.example.yaml\""], Data(LocalConfig.example.utf8))
        case ("POST", "/api/signout"):
            if let t = token(r) {
                let digest = Self.storedSessionToken(t)
                store.updateSettings { $0.logins?.removeAll { sameText($0.token, digest) || sameText($0.token, t) } }
            }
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
            let format = b["format"] as? String ?? "auto"
            guard let u = URL(string:url), let host = u.host, ["auto","h264","h265","mjpeg"].contains(format),
                  (u.port ?? 1) > 0, (u.port ?? 1) <= 65535 else { fail(r,"400 Bad Request","Check the camera address and format."); return }
            let multipart = format == "mjpeg"
            if multipart {
                guard ["http","https"].contains(u.scheme?.lowercased() ?? ""), let address = ipValue(host), ipString(address) == host, Self.homely(host),
                      u.user == nil, u.password == nil, u.fragment == nil, FFmpeg.path != nil else {
                    fail(r,"400 Bad Request","Use a local numeric HTTP or HTTPS MJPEG address, separate login fields and an FFmpeg-enabled server."); return
                }
            } else if u.scheme?.lowercased() != "rtsp" { fail(r,"400 Bad Request","Use an RTSP address for H.264 or H.265."); return }
            guard !store.all().contains(where: { $0.mainURL == url }) else { fail(r, "409 Conflict", "That stream address is already in Camdwell."); return }
            guard u.user == nil, u.password == nil else {
                fail(r,"400 Bad Request","Remove the login from the address and use the separate username and password fields."); return
            }
            let basic = !multipart && (b["allowBasic"] as? Bool == true)
            let c = Credentials(user: b["user"] as? String ?? "", password: b["password"] as? String ?? "", allowPlain: basic)
            guard !c.user.isEmpty || c.password.isEmpty else { fail(r,"400 Bad Request","Enter the camera username."); return }
            if multipart, !c.user.isEmpty, u.scheme?.lowercased() == "http", b["allowBasic"] as? Bool != true {
                fail(r,"400 Bad Request","This address sends the login unprotected. Allow that only on a trusted camera network."); return
            }
            if !multipart {
            let probe = CameraLogin.describe(url, c.user.isEmpty ? nil : c)
            if probe.status == -401 { fail(r,"400 Bad Request","This camera requires Basic login. Enable it only on a trusted camera network."); return }
            guard probe.status == 200 else {
                fail(r, "400 Bad Request", probe.status == 401 ? "The camera refused the username or password." : probe.status == 0 ? "Nothing answered at that address." : "The camera answered \(probe.status) for that address."); return
            }
            if probe.codec == "JPEG" || (format != "auto" && probe.codec?.lowercased() != format) {
                fail(r,"400 Bad Request","The camera does not advertise this format. For MJPEG use the HTTP stream address."); return
            }
            }
            let name = (b["name"] as? String).map { String($0.trimmingCharacters(in: .whitespaces).prefix(60)) }.flatMap { $0.isEmpty ? nil : $0 } ?? "Camera " + (host.split(separator: ".").last.map(String.init) ?? host)
            store.update { $0.append(Camera(allowBasic: basic ? true : nil, multipart: multipart ? true : nil, id: UUID().uuidString, name: name, ip: host, maker: nil, model: nil, mac: nil, picture: 0, mainURL: url, subURL: url,
                                            user: c.user, password: c.password, onvif: nil, ptzService: nil, ptzProfile: nil)) }
            sync()
            json(r, ["ok": true])
        case ("POST", "/api/rename"):
            let b = body(r)
            guard let id = b["id"] as? String, let name = (b["name"] as? String)?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { fail(r, "400 Bad Request", "A name is needed."); return }
            guard store.all().contains(where: { $0.id == id }) else { fail(r, "404 Not Found", "That camera is not here."); return }
            store.update { cs in if let i = cs.firstIndex(where: { $0.id == id }) { cs[i].name = String(name.prefix(60)) } }
            json(r, ["ok": true])
        case ("POST", "/api/camera-detect"):
            let b = body(r)
            guard let id = b["id"] as? String, let level = b["level"] as? String, ["", "off", "low", "medium", "high"].contains(level) else { fail(r, "400 Bad Request", "That is not a setting."); return }
            store.update { cs in if let i = cs.firstIndex(where: { $0.id == id }) { cs[i].detect = level.isEmpty ? nil : level } }
            json(r, ["ok": true])
        case ("POST", "/api/camera-wall"):
            let b = body(r)
            guard let id = b["id"] as? String else { fail(r, "400 Bad Request", "Which camera?"); return }
            let wall = ((b["wall"] as? String) ?? "").trimmingCharacters(in: .whitespaces)
            guard wall.count <= 40 else { fail(r, "400 Bad Request", "That name is too long."); return }
            let only = b["liveOnly"] as? Bool
            guard store.all().contains(where: { $0.id == id }) else { fail(r, "404 Not Found", "That camera is not here."); return }
            store.update { cs in if let i = cs.firstIndex(where: { $0.id == id }) {
                cs[i].group = wall.isEmpty || wall == "Home" ? nil : wall
                if let only { cs[i].liveOnly = only ? true : nil }
            } }
            if only != nil { lock.lock(); feeds[id]?.stop(); feeds[id] = nil; lock.unlock(); sync() }       // recorded <-> view-only: start afresh
            json(r, ["ok": true])
        case ("POST", "/api/remove"):
            let id = body(r)["id"] as? String ?? ""
            guard store.all().contains(where: { $0.id == id }) else { fail(r, "404 Not Found", "That camera is not here."); return }
            store.update { $0.removeAll { $0.id == id } }
            sync()
            events.drop(camera: id)
            json(r, ["ok": true])
        case ("GET", _) where r.path.hasPrefix("/live/") && r.path.hasSuffix(".mp4"):
            live(r, String(r.path.dropFirst(6).dropLast(4)))
        case ("GET", _) where r.path.hasPrefix("/play/") && r.path.hasSuffix(".mp4"):
            playBack(r, String(r.path.dropFirst(6).dropLast(4)))
        case ("GET", _) where r.path.hasPrefix("/preview/") && r.path.hasSuffix(".jpg"):
            preview(r, String(r.path.dropFirst(9).dropLast(4)))
        case ("GET", _) where r.path.hasPrefix("/export/") && r.path.hasSuffix(".mp4"):
            exportClip(r, String(r.path.dropFirst(8).dropLast(4)))
        case ("GET", _) where r.path.hasPrefix("/still/") && r.path.hasSuffix(".jpg"):
            still(r, String(r.path.dropFirst(7).dropLast(4)))
        case ("POST", "/api/import-list"):
            // a camera list saved by the Mac or iPhone app: the cameras in it that need no login (those given by a
            // stream address, such as a relay's) are added with their names, walls and recorders
            guard let list = (try? JSONSerialization.jsonObject(with: r.body)) as? [[String: Any]] else { fail(r, "400 Bad Request", "That is not a Camdwell camera list."); return }
            var added = 0, skipped = 0
            store.update { cs in
                for e in list {
                    guard let main = e["mainURL"] as? String, main.lowercased().hasPrefix("rtsp://"), let host = URL(string: main)?.host,
                          [main, e["subURL"] as? String ?? main].allSatisfy({ URL(string: $0).map { (1...65535).contains($0.port ?? 554) } ?? false }) else { skipped += 1; continue }
                    if cs.contains(where: { $0.mainURL == main }) { continue }
                    var c = Camera(id: UUID().uuidString, name: String((e["name"] as? String ?? "Camera").prefix(60)), ip: host, maker: e["maker"] as? String, model: e["model"] as? String, mac: nil,
                                   picture: 0, mainURL: main, subURL: (e["subURL"] as? String) ?? main, user: "", password: "", onvif: nil, ptzService: nil, ptzProfile: nil)
                    let wall = (e["group"] as? String ?? "").trimmingCharacters(in: .whitespaces)
                    c.group = wall.isEmpty || wall == "Home" ? nil : String(wall.prefix(40))
                    c.liveOnly = (e["liveOnly"] as? Bool ?? true) ? true : nil
                    c.nvrHost = e["nvrHost"] as? String; c.nvrTrack = e["nvrTrack"] as? String; c.nvrVendor = e["nvrVendor"] as? String
                    cs.append(c); added += 1
                }
            }
            sync()
            json(r, ["ok": true, "added": added, "skipped": skipped])
        case ("POST", "/api/ptz-setup"):
            // turn and zoom for a camera shown through a relay: its own address and login, asked of the camera once
            let b = body(r)
            guard let id = b["id"] as? String, store.all().contains(where: { $0.id == id }) else { fail(r, "404 Not Found", "That camera is not here."); return }
            let address = b["address"] as? String ?? "", user = (b["user"] as? String ?? "").trimmingCharacters(in: .whitespaces), pass = b["password"] as? String ?? ""
            if b["recorder"] as? Bool == true {
                // a camera on a recorder's coax input: the recorder passes the commands on, with the login already saved for it
                guard let cam = store.all().first(where: { $0.id == id }), let host = cam.nvrHost, cam.nvrVendor == "hik", let n = Int(cam.nvrTrack ?? ""), n >= 100 else {
                    fail(r, "400 Bad Request", "This camera is not on a Hikvision recorder that Camdwell knows."); return }
                guard let login = store.current().recorders?[host], let u = login["user"], let p = login["pass"], let c = RecorderPTZ(host: host, channel: n / 100, Credentials(user: u, password: p)) else {
                    fail(r, "400 Bad Request", "Save the recorder's login first."); return }
                switch c.known() {
                case nil: fail(r, "502 Bad Gateway", "The recorder did not answer.")
                case false?: fail(r, "400 Bad Request", "The recorder cannot turn the camera on that channel.")
                case true?:
                    store.update { cs in if let i = cs.firstIndex(where: { $0.id == id }) { cs[i].ptzChannel = n / 100 } }
                    lock.lock(); chanPTZ[id] = nil; lock.unlock()
                    json(r, ["ok": true])
                }
                return
            }
            if address.isEmpty {
                store.update { cs in if let i = cs.firstIndex(where: { $0.id == id }) { cs[i].ptzChannel = nil } }
                lock.lock(); chanPTZ[id] = nil; lock.unlock()
                store.update { cs in if let i = cs.firstIndex(where: { $0.id == id }), cs[i].ptzHost != nil { cs[i].ptzHost = nil; cs[i].ptzUser = nil; cs[i].ptzPassword = nil; cs[i].onvif = nil; cs[i].ptzService = nil; cs[i].ptzProfile = nil } }
                lock.lock(); ptz[id] = nil; lock.unlock()
                json(r, ["ok": true]); return
            }
            switch PTZProbe.ask(address: address, user: user, password: pass) {
            case .found(let device, let service, let profile):
                let host = address.split(separator: ":").first.map(String.init) ?? address
                store.update { cs in if let i = cs.firstIndex(where: { $0.id == id }) {
                    cs[i].ptzHost = host; cs[i].ptzUser = user; cs[i].ptzPassword = pass; cs[i].onvif = device; cs[i].ptzService = service; cs[i].ptzProfile = profile
                } }
                lock.lock(); ptz[id] = nil; lock.unlock()
                json(r, ["ok": true])
            case .refused: fail(r, "401 Unauthorized", "The camera refused that login. Nothing was saved.")
            case .cannotMove(let why): fail(r, "400 Bad Request", why)
            case .unreachable: fail(r, "502 Bad Gateway", "No camera answered at that address from this server's network.")
            }
        case ("POST", "/api/recorder-login"):
            let b = body(r)
            lock.lock(); chanPTZ.removeAll(); lock.unlock()      // a changed login is used from the next command on
            guard let host = (b["host"] as? String)?.trimmingCharacters(in: .whitespaces), ipValue(host) != nil || host.contains(".") else { fail(r, "400 Bad Request", "Which recorder?"); return }
            let user = (b["user"] as? String ?? "").trimmingCharacters(in: .whitespaces), pass = b["password"] as? String ?? ""
            store.updateSettings { s in
                var all = s.recorders ?? [:]
                if user.isEmpty { all[host] = nil } else { all[host] = ["user": user, "pass": pass] }
                s.recorders = all.isEmpty ? nil : all
            }
            json(r, ["ok": true])
        case ("GET", "/mux"):
            mux(r)
        case ("GET", "/api/recording"):
            // someone who only watches needs the span of the recording for the timeline, not where it is kept or how the disk is
            json(r, who == .viewer ? recordingJSON().filter { ["on", "start", "now", "days"].contains($0.key) } : recordingJSON())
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
                        problem = Server.cannotWrite(f, mustExist: false)
                    } else { store.updateSettings { $0.recFolder = u.path; $0.recFolderUsed = u.path }; rec?.use(folder: u) }
                }
            }
            if !problem.isEmpty { fail(r, "400 Bad Request", problem); return }
            var out = recordingJSON()
            if restart { out["restartNeeded"] = true }
            usleep(400_000)                              // let a change of folder take hold before reporting on it
            json(r, restart ? out : recordingJSON())
        case ("GET", "/api/clients"), ("POST", "/api/clients"):
            manageClients(r)
        case ("GET", "/api/home-assistant"):
            json(r, homeAssistant.info(store.current().homeWebhook))
        case ("POST", "/api/home-assistant"):
            homeAssistantUpdate(r, body(r))
        case ("GET", "/api/record-plan"):
            let data = try? JSONEncoder().encode(store.current().plans ?? [:])
            guard let data, let plans = try? JSONSerialization.jsonObject(with: data) else {
                fail(r, "500 Internal Server Error", "Cannot read recording plans."); return
            }
            let config = store.current(), cams = store.all()
            let motion = FFmpeg.path != nil && config.detect != false
            let triggers = cams.filter { c in
                (motion && c.detect != "off") || (config.hooks ?? []).contains { $0.camera == c.id && $0.on != false }
            }.map { $0.id }
            let enabled = cams.filter { rec != nil || (config.fullFolder != nil && config.fullCameras?[$0.id] != nil) }.map { $0.id }
            var web = [String:String]()
            for c in cams {
                if let address = c.onvif, let u = URLComponents(string: address), u.host == c.ip, let scheme = u.scheme, ["http","https"].contains(scheme) {
                    var root = URLComponents()
                    root.scheme = scheme; root.host = c.ip; root.port = u.port
                    web[c.id] = root.string
                }
            }
            json(r, ["web": web, "plans": plans, "zone": TimeZone.current.identifier, "enabled": enabled, "triggers": triggers])
        case ("POST", "/api/record-plan"):
            let b = body(r)
            guard let id = b["camera"] as? String, store.all().contains(where: { $0.id == id && $0.liveOnly != true }),
                  let raw = b["plan"] as? [String:Any],
                  let data = try? JSONSerialization.data(withJSONObject: raw),
                  let plan = try? JSONDecoder().decode(RecordingPlan.self, from: data), plan.valid else {
                fail(r, "400 Bad Request", "Check the camera, schedule, buffers and zone shapes."); return
            }
            store.updateSettings { s in
                if s.plans == nil { s.plans = [:] }
                s.plans?[id] = plan
                recordingSignals.set(id, plan)
            }
            json(r, ["ok": true])
        case ("GET", "/api/full"):
            json(r, fullJSON())
        case ("POST", "/api/full"):
            // Full-quality recording: "folder" (a full path; empty switches it off), "days" (the standard number kept),
            // "cameras" (id -> {} or {"days":..,"gb":..}; the cameras named are the ones recorded).
            let b = body(r)
            var problem = ""
            if let f = (b["folder"] as? String)?.trimmingCharacters(in: .whitespaces) {
                if f.isEmpty { store.updateSettings { $0.fullFolder = nil } }
                else if !f.hasPrefix("/") { problem = "A folder is given by its full path, starting with /" }
                else {
                    // A folder used before is taken as it is, there or not (a share may be away for a moment). A new
                    // one must be there already: Camdwell does not make the place a share is meant to be mounted at.
                    let u = URL(fileURLWithPath: f, isDirectory: true)
                    var isDir: ObjCBool = false
                    let there = FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir) && isDir.boolValue
                    let cur = store.current()
                    if (cur.fullFoldersUsed ?? []).contains(u.path) || cur.fullFolderUsed == u.path { store.updateSettings { $0.fullFolder = u.path } }
                    else if !there || !FileManager.default.isWritableFile(atPath: u.path) {
                        problem = Server.cannotWrite(f, mustExist: true)
                    } else { store.updateSettings { $0.fullFolder = u.path } }
                }
            }
            if let d = b["days"] as? Double, d >= 1, d <= 365 { store.updateSettings { $0.fullDays = d } }
            if let cs = b["cameras"] as? [String: Any] {
                let known = Set(store.all().map { $0.id })
                var rules = [String: FullRule]()
                for (id, v) in cs where known.contains(id) {
                    let o = v as? [String: Any] ?? [:]
                    var rule = FullRule()
                    if let d = o["days"] as? Double, d >= 1, d <= 365 { rule.days = d }
                    if let g = o["gb"] as? Double, g >= 1, g <= 100_000 { rule.gb = g }
                    rules[id] = rule
                }
                store.updateSettings { $0.fullCameras = rules }
            }
            if !problem.isEmpty { fail(r, "400 Bad Request", problem); return }
            syncFull()
            json(r, fullJSON())
        case ("POST", "/api/recording/delete"):
            rec?.wipe()
            events.wipe()
            json(r, recordingJSON())
        case ("GET", "/api/detection"):
            json(r, detectionJSON())
        case ("POST", "/api/detection"):
            let b = body(r)
            if let on = b["on"] as? Bool { store.updateSettings { $0.detect = on } }
            if let v = b["sensitivity"] as? String, MotionDetector.Sensitivity(rawValue: v) != nil { store.updateSettings { $0.sensitivity = v } }
            if let d = (b["detector"] as? String)?.trimmingCharacters(in: .whitespaces) {
                guard d.count <= 200, d.isEmpty || !d.lowercased().hasPrefix("https://") else { fail(r, "400 Bad Request", "Only http:// addresses on your own network are supported."); return }
                store.updateSettings { $0.detector = d.isEmpty ? nil : d }
            }
            if let why = recognisePOST(b) { fail(r, "400 Bad Request", why); return }
            var out = detectionJSON()
            if b["test"] as? Bool == true { out["test"] = testDetector() }
            json(r, out)
        case ("GET", "/api/footage"):
            // where there is footage to look back at: for each camera, the stretches recorded, in full quality and small
            let now = Date().timeIntervalSince1970
            let from = Double(r.query["from"] ?? "") ?? now - 86_400, to = Double(r.query["to"] ?? "") ?? now + 60
            lock.lock(); let v = vault; lock.unlock()
            var cams = [[String: Any]]()
            if from.isFinite, to.isFinite {
                for c in store.all() {
                    var one: [String: Any] = ["id": c.id]
                    if let s = v?.spans(c.id, from: from, to: to), !s.isEmpty { one["full"] = s.suffix(2000).map { [$0.start, $0.end] } }
                    if let s = rec?.spans(c.id, from: from, to: to), !s.isEmpty { one["small"] = s.suffix(2000).map { [$0.start, $0.end] } }
                    if one.count > 1 { cams.append(one) }
                }
            }
            json(r, ["now": now, "cameras": cams])
        case ("GET", "/api/recordings"):
            // what is recorded, as rows for a table: each camera's recording between two moments, in the ten-minute
            // pieces it is kept in, and when each camera's events began, so that the page can count them to a row
            let now = Date().timeIntervalSince1970
            let from = Double(r.query["from"] ?? "") ?? now - 86_400, to = Double(r.query["to"] ?? "") ?? now + 60
            guard from.isFinite, to.isFinite, to > from else { fail(r, "400 Bad Request", "Say from when to when."); return }
            guard to - from <= 32 * 86_400 else { fail(r, "400 Bad Request", "Choose a month or less at a time."); return }
            let only = r.query["camera"].flatMap { $0.isEmpty ? nil : $0 }
            lock.lock(); let v = vault; lock.unlock()
            var rows = [(start: Double, row: [String: Any])](), began = [String: [Double]]()
            for c in store.all() where only == nil || c.id == only {
                for (quality, list) in [("full", v?.pieces(c.id, from: from, to: to) ?? []), ("small", rec?.pieces(c.id, from: from, to: to) ?? [])] {
                    for p in list where p.end > from && p.start < to {
                        rows.append((p.start, ["camera": c.id, "quality": quality, "start": p.start, "end": p.end, "bytes": Int(clamping: p.bytes)]))
                    }
                }
                let e = events.list(from: from, to: to, camera: c.id, limit: 100_000).map(\.start)
                if !e.isEmpty { began[c.id] = e }
            }
            // the newest are kept when there are more than a page can hold
            rows.sort { $0.start < $1.start }
            let most = 20_000
            json(r, ["now": now, "rows": rows.suffix(most).map(\.row), "more": rows.count > most, "events": began])
        case ("GET", "/api/hooks"):
            json(r, hooksJSON())
        case ("POST", "/api/hooks"):
            hooksPOST(r)
        case ("GET", "/api/snapshots"):
            snapshotsGET(r)
        case ("POST", "/api/snapshots"):
            snapshotsPOST(r)
        case ("GET", _) where r.path.hasPrefix("/snapshot/") && r.path.hasSuffix(".jpg"):
            // only a name that is exactly one of the library's, and in it now, is ever looked up on disk
            let id = String(r.path.dropFirst(10).dropLast(4))
            guard let u = snaps.file(id), let d = try? Data(contentsOf: u) else { fail(r, "404 Not Found", "There is no picture for that."); return }
            send(r, type: "image/jpeg", extra: ["Cache-Control: private, max-age=86400"], d)
        case ("GET", "/api/events"):
            let now = Date().timeIntervalSince1970
            let from = Double(r.query["from"] ?? "") ?? now - 86_400, to = Double(r.query["to"] ?? "") ?? now + 60
            let cam = r.query["camera"].flatMap { $0.isEmpty ? nil : $0 }
            json(r, ["events": events.list(from: from, to: to, camera: cam, limit: 400).map { e in
                // `source` says who recognised what is in it: "built-in", "outside", or "movement" when nobody did
                var o: [String: Any] = ["id": e.id, "camera": e.camera, "start": e.start, "end": e.end, "peak": e.peak, "labels": e.labels, "picture": e.hasPicture, "source": e.origin]
                if let b = e.box { o["box"] = b }
                return o
            }])
        case ("GET", _) where r.path.hasPrefix("/event/") && r.path.hasSuffix(".jpg"):
            let id = String(r.path.dropFirst(7).dropLast(4))
            // an event's name is sixteen letters and digits: nothing else is ever looked up on disk
            guard id.count == 16, id.allSatisfy({ $0.isHexDigit }), let d = try? Data(contentsOf: events.pictureURL(id)) else { fail(r, "404 Not Found", "There is no picture for that."); return }
            send(r, type: "image/jpeg", extra: ["Cache-Control: private, max-age=3600"], d)
        case ("GET", _) where r.path.hasPrefix("/audio/"):
            sound(r, String(r.path.dropFirst(7)))
        case ("POST", "/api/password"):
            let b = body(r), cur = store.current()
            // a stolen session must not be able to guess the password here either
            let who = asker(r)
            guard admit(who) else { fail(r, "429 Too Many Requests", "Too many wrong passwords. Wait five minutes and try again."); return }
            guard passwordHashMatches(b["old"] as? String ?? "", salt: cur.salt, stored: cur.passwordHash) else { wrongPassword(); fail(r, "401 Unauthorized", "The current password is not right."); return }
            rightPassword(who, owner: true)
            guard let n = b["new"] as? String, n.count >= 8 else { fail(r, "400 Bad Request", "Choose a password of at least 8 characters."); return }
            let salt = randomHex(16)
            guard !passwordHashMatches(n, salt: cur.viewerSalt ?? "", stored: cur.viewerHash ?? "-") else { fail(r, "400 Bad Request", "That is the watching password. Choose another."); return }
            guard let hash = argon2idPasswordHash(n, salt: salt) else { fail(r, "503 Service Unavailable", "Secure password hashing is unavailable. Install the Argon2 runtime and restart Camdwell."); return }
            guard store.saveSettings({ $0.salt = salt; $0.passwordHash = hash; $0.sessions = []; $0.logins = []; $0.devices = []; $0.clients = [] }) else {
                fail(r, "500 Internal Server Error", "The new password could not be saved, so the old one still counts. Check that the server's disk has room, then try again."); return
            }
            // every browser is signed out, its device mark forgotten and every token ended
            store.respare()                     // the spare copy must not bring any of them back
            json(r, ["ok": true], extra: newSession(r) + deviceMark(r))
        case ("POST", "/api/viewer"):
            // The watching password: {"current": the owner's password, "password": the new one, or "" for none}.
            // Whoever watched with the old one is signed out.
            let b = body(r), cur = store.current()
            let who = asker(r)
            guard admit(who) else { fail(r, "429 Too Many Requests", "Too many wrong passwords. Wait five minutes and try again."); return }
            guard passwordHashMatches(b["current"] as? String ?? "", salt: cur.salt, stored: cur.passwordHash) else { wrongPassword(); fail(r, "401 Unauthorized", "The current password is not right."); return }
            rightPassword(who, owner: true)
            let n = b["password"] as? String ?? ""
            if n.isEmpty {
                store.updateSettings { $0.viewerSalt = nil; $0.viewerHash = nil; $0.logins?.removeAll { $0.viewer ?? false } }
            } else {
                guard n.count >= 8 else { fail(r, "400 Bad Request", "Choose a password of at least 8 characters."); return }
                guard !passwordHashMatches(n, salt: cur.salt, stored: cur.passwordHash) else { fail(r, "400 Bad Request", "That is your own password. The watching password must be a different one."); return }
                let salt = randomHex(16)
                guard let hash = argon2idPasswordHash(n, salt: salt) else { fail(r, "503 Service Unavailable", "Secure password hashing is unavailable. Install the Argon2 runtime and restart Camdwell."); return }
                store.updateSettings { $0.viewerSalt = salt; $0.viewerHash = hash; $0.logins?.removeAll { $0.viewer ?? false } }
            }
            json(r, ["ok": true, "viewer": !n.isEmpty])
        case ("GET", "/api/alerts"):
            json(r, alertsJSON())
        case ("POST", "/api/alerts"):
            alertsPOST(r)
        case ("GET", "/api/ptz"):
            if let c = chanPTZFor(r.query["id"] ?? "") { json(r, ["presets": c.presets().map { ["id": $0.id, "name": $0.name] }]); return }
            guard let (c, cam, svc, profile) = ptzFor(r.query["id"] ?? "") else { fail(r, "404 Not Found", "That camera cannot turn."); return }
            _ = cam
            json(r, ["presets": c.presets(service: svc, profile: profile).map { ["id": $0.id, "name": $0.name] }])
        case ("POST", "/api/ptz"):
            let b = body(r)
            if let c = chanPTZFor(b["id"] as? String ?? "") {
                func v(_ k: String) -> Double { min(max((b[k] as? Double) ?? 0, -1), 1) }
                let ok = ptzOnce(b["id"] as? String ?? "") { (b["preset"] as? String).map { c.goto(preset: $0) } ?? (b["stop"] as? Bool == true ? c.stop() : c.move(pan: v("pan"), tilt: v("tilt"), zoom: v("zoom"))) }
                if ok { json(r, ["ok": true]) } else { fail(r, "502 Bad Gateway", "The recorder did not accept that.") }
                return
            }
            guard let (c, _, svc, profile) = ptzFor(b["id"] as? String ?? "") else { fail(r, "404 Not Found", "That camera cannot turn."); return }
            func v(_ k: String) -> Double { min(max((b[k] as? Double) ?? 0, -1), 1) }
            // the page sends the order again every few seconds while a button is held: five seconds each, so a page
            // that goes away leaves the camera moving for a few seconds at most
            let ok = ptzOnce(b["id"] as? String ?? "") {
                if let p = b["preset"] as? String { return c.goto(service: svc, profile: profile, preset: p) }
                if b["stop"] as? Bool == true { return c.stop(service: svc, profile: profile) }
                return c.move(service: svc, profile: profile, pan: v("pan"), tilt: v("tilt"), zoom: v("zoom"), timeout: 5)
            }
            if ok { json(r, ["ok": true]) } else { fail(r, "502 Bad Gateway", "The camera did not accept that.") }
        default:
            fail(r, "404 Not Found", "There is nothing at that address.")
        }
    }

    /// Sends one turn-and-zoom order, one at a time per camera, in the order they arrived. An order that a newer one overtook
    /// while it waited is dropped (a move that a stop has already followed must not start the camera again).
    private func ptzOnce(_ id: String, _ send: () -> Bool) -> Bool {
        lock.lock()
        let mine = (ptzOrder[id] ?? 0) + 1; ptzOrder[id] = mine
        let gate = ptzGate[id] ?? NSLock(); ptzGate[id] = gate
        lock.unlock()
        gate.lock(); defer { gate.unlock() }
        lock.lock(); let newest = ptzOrder[id] == mine; lock.unlock()
        return newest ? send() : true
    }

    /// The way to turn a camera through its recorder, for a camera set up that way.
    private func chanPTZFor(_ id: String) -> RecorderPTZ? {
        guard let cam = store.all().first(where: { $0.id == id }), let n = cam.ptzChannel, let host = cam.nvrHost,
              let login = store.current().recorders?[host], let u = login["user"], let p = login["pass"] else { return nil }
        lock.lock(); defer { lock.unlock() }
        if let c = chanPTZ[id] { return c }
        let c = RecorderPTZ(host: host, channel: n, Credentials(user: u, password: p))
        chanPTZ[id] = c
        return c
    }

    private func ptzFor(_ id: String) -> (OnvifClient, Camera, URL, String)? {
        guard let cam = store.all().first(where: { $0.id == id }), let svc = cam.ptzService.flatMap({ URL(string: $0) }), let profile = cam.ptzProfile else { return nil }
        lock.lock(); defer { lock.unlock() }
        if let c = ptz[id] { return (c, cam, svc, profile) }
        guard let c = OnvifClient(ip: cam.ptzHost ?? cam.ip, onvif: cam.onvif, Credentials(user: cam.ptzUser ?? cam.user, password: cam.ptzPassword ?? cam.password)) else { return nil }
        ptz[id] = c
        return (c, cam, svc, profile)
    }

    private func detectionJSON() -> [String: Any] {
        let d = detection
        lock.lock(); let ws = feeds.values.compactMap { $0.watcher }; lock.unlock()
        let reports = ws.map { $0.report() }
        let acceleration: [String:Any] = ["requested":d.nvidia, "active":reports.filter { $0.gpu }.count,
                                           "fallback":reports.filter { $0.fallback }.count]
        return ["acceleration":acceleration, "available": FFmpeg.path != nil, "on": d.on, "sensitivity": d.sensitivity.rawValue, "detector": d.detector,
                "looked": reports.reduce(0) { $0 + $1.looked }, "problem": reports.first { !$0.problem.isEmpty }?.problem ?? "", "recognise": recogniseJSON()]
    }

    /// Sends the detector a plain grey picture, to tell the user whether it answers at all.
    private func testDetector() -> String {
        let d = detection
        guard !d.detector.isEmpty else { return "No detector address is set." }
        guard let j = FFmpeg.jpeg(rgb: Data(repeating: 128, count: 320 * 180 * 3), width: 320, height: 180) else { return "FFmpeg is needed to prepare pictures for the detector, and it is not installed." }
        switch ObjectDetector.detect(address: d.detector, jpeg: j, minConfidence: d.minConfidence, timeout: 6) {
        case .ok: return "ok"
        case .failed(let why): return why
        }
    }

    /// A camera's sound for a browser. Live, or from the recording when `t` is given.
    /// G.711 is sent as plain 16-bit samples ("<id>.pcm"); AAC is sent wrapped for the browser's own player ("<id>.m4a").
    private func sound(_ r: Request, _ name: String) {
        // "<id>.snd" takes whichever kind the camera has: the answer's content type says which it is
        let either = name.hasSuffix(".snd")
        var aac = name.hasSuffix(".m4a")
        guard aac || either || name.hasSuffix(".pcm") else { fail(r, "404 Not Found", "There is nothing at that address."); return }
        let id = String(name.dropLast(4))
        guard let cam = store.all().first(where: { $0.id == id }) else { fail(r, "404 Not Found", "That camera is not here."); return }
        var seq: UInt32 = 0, time: UInt64 = 0
        var sentHead = false
        // "enh=noise,echo,voice,loudness,rumble" (each 0 to 100): the sound enhancer, for sound sent as plain samples.
        // It is the apps' own enhancer, run here so that every browser hears the same thing.
        let amounts = (r.query["enh"] ?? "").split(separator: ",").compactMap { Double($0) }.map { $0.isFinite ? min(max($0, 0), 100) / 100 : 0 }
        var enhancer: Enhancer?
        func enhanced(_ pcm: Data, _ rate: Int) -> Data {
            guard amounts.count == 5, pcm.count >= 2 else { return pcm }
            if enhancer == nil {
                var set = EnhancerSettings()
                set.on = true; set.noise = amounts[0]; set.echo = amounts[1]; set.voice = amounts[2]; set.boost = amounts[3]; set.rumble = amounts[4]
                enhancer = Enhancer(rate: max(rate, 4000), settings: set)
            }
            let n = pcm.count / 2
            var x = [Float](repeating: 0, count: n)
            pcm.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
                for i in 0..<n { x[i] = Float(Int16(bitPattern: UInt16(b[i * 2]) | UInt16(b[i * 2 + 1]) << 8)) / 32768 }
            }
            enhancer?.process(&x)
            var out = Data(count: n * 2)
            out.withUnsafeMutableBytes { (o: UnsafeMutableRawBufferPointer) in
                for i in 0..<n {
                    let v = UInt16(bitPattern: Int16(max(-1, min(1, x[i])) * 32767))
                    o[i * 2] = UInt8(v & 0xff); o[i * 2 + 1] = UInt8(v >> 8)
                }
            }
            return out
        }
        // one packet of sound, in the form this listener asked for; false when the browser has gone
        func write(_ f: AudioFormat, _ d: Data) -> Bool {
            if either, !sentHead { aac = f.kind == .aac }
            guard (f.kind == .aac) == aac else { return false }
            var out = Data()
            if !sentHead {
                let type = aac ? "audio/mp4" : "application/octet-stream"
                out.append(Data("HTTP/1.1 200 OK\r\nContent-Type: \(type)\r\nConnection: close\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nX-Rate: \(f.rate)\r\nX-Channels: \(f.channels)\r\n\r\n".utf8))
                if aac { out.append(FMP4.audioInit(f)) }
                sentHead = true
            }
            if aac { out.append(FMP4.audioFragment(sequence: seq, time: time, frames: [d])); seq &+= 1; time += 1024 }
            else { out.append(enhanced(G711.pcm(d, alaw: f.kind == .pcma), f.rate)) }
            return tcpWrite(r.fd, out)
        }
        if let t = moment(r), cam.liveOnly == true, cam.nvrHost != nil {
            // footage a recorder keeps: its sound is asked of the recorder too, alone, beside the picture's own connection
            switch recorderSource(cam, t, zone: Int(r.query["tz"] ?? "").flatMap { TimeZone(secondsFromGMT: $0) } ?? .current) {
            case .failure(let why): fail(r, "404 Not Found", why.message)
            case .success(let src):
                defer { if let b = src.borrowed { StreamRelay.remove(host: b.host, name: b.name) } }
                let q = DispatchQueue(label: "recorder.sound")
                let over = DispatchSemaphore(value: 0)
                var alive = true, format: AudioFormat?
                let c = RTSPClient(url: src.url, credentials: src.creds, queue: q)
                c.soundOnly = true
                c.onAudioFormat = { format = $0 }
                c.onAudio = { d, _ in
                    guard alive, let f = format else { return }
                    if !write(f, d) { alive = false; over.signal() }
                }
                c.onClose = { _ in alive = false; over.signal() }
                c.start()
                // a recorder with no sound for this camera is not kept waiting on: ten seconds, then the listener is told
                if over.wait(timeout: .now() + 10) == .timedOut, q.sync(execute: { sentHead }) { _ = over.wait(timeout: .now() + 7300) }
                q.sync { alive = false; c.stop() }
                if !sentHead { fail(r, "404 Not Found", "The recorder has no sound for that camera then.") }
            }
            return
        }
        if let t = moment(r) {
            // a moment the small recording does not hold: the sound kept in the full-quality recording
            lock.lock(); let v = vault; lock.unlock()
            if rec?.keyframe(id, atOrBefore: t).map({ t - $0.t <= 15 }) != true, let v, let snd = VaultSound(v, id, at: t) {
                let began = Date().timeIntervalSince1970
                var idle = 0
                while idle < 150 {
                    let batch = snd.next(until: t + (Date().timeIntervalSince1970 - began) + 0.3)
                    if batch.isEmpty { idle += 1 } else { idle = 0 }
                    for d in batch { if !write(snd.format, d) { return } }
                    usleep(200_000)
                }
                if !sentHead { fail(r, "404 Not Found", "No sound was recorded then.") }
                return
            }
            // a moment this server did not record itself: the sound kept with the archived picture
            if rec?.keyframe(id, atOrBefore: t).map({ t - $0.t <= 15 }) != true, let a = archive, let folder = a.folder(ip: cam.ip, name: cam.name),
               let snd = ArchiveSound(a, folder: folder, at: t) {
                let began = Date().timeIntervalSince1970
                var idle = 0
                while idle < 150 {
                    let batch = snd.next(until: t + (Date().timeIntervalSince1970 - began) + 0.3)
                    if batch.isEmpty { idle += 1 } else { idle = 0 }
                    for d in batch { if !write(snd.format, d) { return } }
                    usleep(200_000)
                }
                if !sentHead { fail(r, "404 Not Found", "No sound was recorded then.") }
                return
            }
            guard let rec else { fail(r, "404 Not Found", "There is no recording."); return }
            let reader = rec.soundReader(id, from: t)
            let began = Date().timeIntervalSince1970
            var idle = 0
            while idle < 150 {                                          // gives up after 30 s with nothing to send
                let upTo = t + (Date().timeIntervalSince1970 - began) + 0.3
                let batch = reader.next(until: upTo)
                if batch.isEmpty { idle += 1 } else { idle = 0 }
                for s in batch { if !write(s.format, s.data) { return } }
                usleep(200_000)
            }
            if !sentHead { fail(r, "404 Not Found", "No sound was recorded then.") }
            return
        }
        guard let f = demand(id) else { fail(r, "404 Not Found", "That camera is not here."); return }
        let cond = NSCondition()
        var queue = [Data](), queued = 0, over = false
        guard let l = f.listen({ d in
            cond.lock()
            if d.isEmpty || queued > 2_000_000 { over = true } else { queue.append(d); queued += d.count }
            cond.signal(); cond.unlock()
        }) else { fail(r, "404 Not Found", "This camera sends no sound."); return }
        defer { f.unlisten(l.id) }
        while true {
            cond.lock()
            while queue.isEmpty && !over { if !cond.wait(until: Date().addingTimeInterval(20)) { over = true } }
            let batch = queue; queue = []; queued = 0
            let stop = over
            cond.unlock()
            for d in batch { if !write(l.format, d) { return } }
            if stop { return }
        }
    }

    private func recordingJSON() -> [String: Any] {
        let s = store.current()
        guard let rec else { return ["on": false, "days": s.recDays ?? 3, "path": s.recFolder ?? defaultRecFolder.path, "default": s.recFolder == nil] }
        let p = rec.place
        return ["on": true, "days": s.recDays ?? 3, "path": p.path, "volume": p.volume, "network": p.network, "available": rec.available, "notice": rec.notice,
                "freeBytes": p.freeBytes, "totalBytes": p.totalBytes, "usedBytes": rec.bytesOnDisk, "perDay": rec.bytesPerDay() ?? -1,
                "reserve": Recording.reserve(total: p.totalBytes), "start": rec.start(), "now": Date().timeIntervalSince1970, "default": s.recFolder == nil,
                // how each camera's recording is going: frames let go because the disk was slow, writes the disk refused
                "health": rec.health().map { ["camera": $0.camera, "scheduled": s.plans?[$0.camera]?.week.contains(where: { $0 != "c" }) ?? false, "dropped": $0.dropped, "errors": $0.errors, "lastError": $0.lastError,
                                              "lastErrorAt": $0.lastErrorAt, "lastWrite": $0.lastWrite, "pauses": $0.pauses, "longestPause": $0.longestPause] as [String: Any] }]
    }

    /// Plays one camera's recording to a browser from the moment asked for, at the speed asked for, until the browser
    /// leaves or the recording runs out. Pictures are sent a little ahead of when they are due, never in a flood.
    private func playBack(_ r: Request, _ id: String) {
        // only a camera that is really here: the name goes into a folder path, and must not be able to point elsewhere
        guard let cam = store.all().first(where: { $0.id == id }) else { fail(r, "404 Not Found", "That camera is not here."); return }
        if cam.liveOnly == true, cam.nvrHost != nil, let t = moment(r) { recorderPlay(r, cam, t, lighter: r.query["q"] == "sd"); return }
        let rate = speed(r)
        // a moment this server did not record itself may be in the recordings another recorder keeps
        // Camdwell's own full-quality recording is played when it is asked for by name (`q=full`), and when the small
        // recording does not reach that far back
        let small = moment(r).flatMap { t in rec?.keyframe(id, atOrBefore: t).map { t - $0.t <= 15 } } == true
        // (`q=hd` asks for the best there is, `q=sd` or nothing for the small recording first; the answer says which it is)
        if let t = moment(r), r.query["q"] == "full" || r.query["q"] == "hd" || !small, let cur = fullAt(id, t) { archivePlay(r, cur, rate); return }
        if let t = moment(r), !small, let cur = archived(cam, t) {
            archivePlay(r, cur, rate); return
        }
        guard let rec, let t = moment(r) else { fail(r, "404 Not Found", "There is no recording."); return }
        guard let k = rec.keyframe(id, atOrBefore: t), t - k.t <= 15, let p = rec.paramSet(id, k.pv), let track = FMP4.track(p.0, p.1) else {
            fail(r, "404 Not Found", "Nothing was recorded then."); return
        }
        let head = "HTTP/1.1 200 OK\r\nContent-Type: video/mp4\r\nConnection: close\r\nCache-Control: no-store\r\nX-Start: \(k.t)\r\nX-Quality: sd\r\nX-Mime: \(track.mime)\r\n\r\n"
        guard tcpWrite(r.fd, Data(head.utf8) + FMP4.initSegment(track)) else { return }
        let whole = PictureLength.wantsWhole(r.query[PictureLength.asking])              // a viewer that keeps its own clock is told how long each break was, when it asks
        var f = k, seq: UInt32 = 0, time: UInt64 = 0
        let began = Date().timeIntervalSince1970
        let reader = rec.frameReader(id)                                                    // one open file for this viewer, not one for every picture
        while true {
            guard f.pv == k.pv, let nals = reader.read(f) else { return }                  // the picture's settings changed: the page asks again from here
            var next = rec.next(id, after: f)
            if next == nil { for _ in 0..<20 { usleep(100_000); next = rec.next(id, after: f); if next != nil { break } } }     // caught up with now: wait a moment
            let dur = next.map { PictureLength.ticks(gap: $0.t - f.t, whole: whole) } ?? 3600
            guard tcpWrite(r.fd, FMP4.fragment(sequence: seq, time: time, duration: dur, nals: nals, key: f.key)) else { return }
            seq &+= 1; time += UInt64(dur)
            guard let n = next, n.t - f.t <= 15 else { return }                              // the end of this stretch of recording
            f = n
            // no more than a second ahead of the viewer
            while (f.t - k.t) / rate - (Date().timeIntervalSince1970 - began) > 1.0 { usleep(40_000) }
        }
    }

    /// A picture of a camera as it is now, as a JPEG: from its full-quality stream when that is being recorded,
    /// otherwise from the stream the wall shows. A camera that is only connected while someone watches is connected
    /// for this, and given a few seconds to send its first complete picture.
    // A drag must never open another recorder stream or queue an unbounded number of decodes.
    private let previewSlot = DispatchSemaphore(value: 2)
    private func preview(_ r: Request, _ id: String) {
        guard let t = moment(r), t <= Date().timeIntervalSince1970 else {
            fail(r, "400 Bad Request", "Choose a recorded time."); return
        }
        guard let cam = store.all().first(where: { $0.id == id }) else {
            fail(r, "404 Not Found", "That camera is not here."); return
        }
        guard previewSlot.wait(timeout: .now() + 0.5) == .success else {
            fail(r, "503 Service Unavailable", "Preview busy."); return
        }
        defer { previewSlot.signal() }
        let frame: (RTSPClient.Codec, [Data], [Data], Double)
        if r.query["q"] != "full", let rec, let k = rec.keyframe(id, atOrBefore: t), t - k.t <= 15,
           let p = rec.paramSet(id, k.pv), let data = rec.frameReader(id).read(k) {
            frame = (p.0, p.1, data, k.t)
        } else if let cur = fullAt(id, t), cur.key, cur.t <= t, t - cur.t <= 15, let data = cur.read() {
            frame = (cur.codec, cur.sets, data, cur.t)
        } else if let cur = archived(cam, t), let data = cur.read() {
            frame = (cur.codec, cur.sets, data, cur.t)
        } else {
            fail(r, "404 Not Found", "No recording near this time."); return
        }
        guard FFmpeg.path != nil else {
            fail(r, "503 Service Unavailable", "Pictures need FFmpeg, which is not installed on this server."); return
        }
        guard let jpeg = FFmpeg.jpeg(codec: frame.0, sets: frame.1, nals: frame.2, thumbnail: true) else {
            fail(r, "500 Internal Server Error", "Preview unavailable."); return
        }
        send(r, type: "image/jpeg", extra: ["X-Start: \(frame.3)", "X-Frame-Time: \(Int(frame.3))"], jpeg)
    }

    private func still(_ r: Request, _ id: String) {
        guard store.all().contains(where: { $0.id == id }) else { fail(r, "404 Not Found", "That camera is not here."); return }
        guard FFmpeg.path != nil else { fail(r, "503 Service Unavailable", "Pictures need FFmpeg, which is not installed on this server."); return }
        let now = Date().timeIntervalSince1970
        // a picture made in the last second is given again: a system that asks many times a second starts no crowd of decoders
        lock.lock(); let kept = stills[id]; lock.unlock()
        if let kept, now - kept.at < 1, now >= kept.at { send(r, type: "image/jpeg", kept.jpeg); return }
        var k = keyframe(for: id)
        if k == nil, demand(id) != nil { for _ in 0..<32 where k == nil { usleep(250_000); k = keyframe(for: id) } }
        guard let k else { fail(r, "503 Service Unavailable", "This camera has no picture now."); return }
        // at most two are being made at once, as for a detection's picture; a third waits its turn for a while
        guard hooks.pictures.wait(timeout: .now() + 10) == .success else { fail(r, "503 Service Unavailable", "Too many pictures are being made. Ask again in a moment."); return }
        let j = FFmpeg.jpeg(codec: k.codec, sets: k.sets, nals: k.nals)
        hooks.pictures.signal()
        guard let j else { fail(r, "503 Service Unavailable", "The picture could not be made."); return }
        lock.lock()
        if stills.count > 500 { stills = [:] }
        stills[id] = (Date().timeIntervalSince1970, j)
        lock.unlock()
        send(r, type: "image/jpeg", j)
    }

    /// The folder of recordings another recorder keeps (a Synology Surveillance Station's shared folder, read only).
    private var archive: RecordedArchive? {
        archiveLock.lock(); defer { archiveLock.unlock() }      // asked for by many browsers at once: made once, under a lock
        if let made = archiveMade { return made }
        let a = RecordedArchive(root: store.current().archive ?? "/mnt/surveillance")
        archiveMade = .some(a)
        return a
    }
    private var archiveMade: RecordedArchive??
    private let archiveLock = NSLock()

    /// A place in Camdwell's own full-quality recording of a camera, when it holds that moment.
    private func fullAt(_ id: String, _ t: Double) -> VaultCursor? {
        lock.lock(); let v = vault; lock.unlock()
        guard let c = v?.cursor(id, at: t), t - c.reach <= 15 else { return nil }
        return c
    }

    /// On to the next picture. Full-quality recording reaches its files a run of pictures at a time, so a viewer who
    /// has caught up with the present waits a little for the next run rather than being told that is the end.
    private func step(_ cur: FootageCursor) -> Bool {
        if cur.advance() { return true }
        guard cur is VaultCursor, Date().timeIntervalSince1970 - cur.t < 120 else { return false }
        for _ in 0..<60 { usleep(100_000); if cur.advance() { return true } }
        return false
    }

    /// Sends a stretch of a camera's full-quality recording as one MP4 file to keep: the pictures as the camera made
    /// them and the sound with them, from the complete picture at or before `from` to `to`, as fast as the viewer
    /// takes them. Where one file ends and the recording has a break, the clip goes straight on to what was recorded next.
    private func exportClip(_ r: Request, _ id: String) {
        guard let cam = store.all().first(where: { $0.id == id }) else { fail(r, "404 Not Found", "That camera is not here."); return }
        guard let from = Double(r.query["from"] ?? ""), let to = Double(r.query["to"] ?? ""), from.isFinite, to.isFinite, to > from else {
            fail(r, "400 Bad Request", "Say from when to when."); return
        }
        guard to - from <= 3600 else { fail(r, "400 Bad Request", "A clip can be an hour long at most."); return }
        lock.lock(); let v = vault; lock.unlock()
        // from the moment asked for when it was recorded, else from the first thing recorded after it
        var cur = v?.cursor(id, at: from)
        if cur.map({ from - $0.reach > 15 }) != false, let next = v?.spans(id, from: from, to: to).first(where: { $0.start >= from }) {
            cur = v?.cursor(id, at: next.start + 0.5)
        }
        guard let cur, cur.t < to, to - cur.reach < to - from + 15, FMP4.track(cur.codec, cur.sets) != nil else {
            fail(r, "404 Not Found", "There is no full-quality recording of that time."); return
        }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH.mm.ss"; f.locale = Locale(identifier: "en_US_POSIX")
        let plain = String(cam.name.unicodeScalars.map { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || " -_".unicodeScalars.contains($0)) ? Character($0) : "_" })
        let name = "\(plain.isEmpty ? "Camera" : plain) \(f.string(from: Date(timeIntervalSince1970: cur.t))).mp4"
        let head = "HTTP/1.1 200 OK\r\nContent-Type: video/mp4\r\nContent-Disposition: attachment; filename=\"\(name)\"\r\nConnection: close\r\nCache-Control: no-store\r\nX-Start: \(cur.t)\r\n\r\n"
        // the file's own beginning, and then its pieces whole, as they were recorded: the pictures and the sound
        // stay exactly as far apart as the recording has them
        guard let begin = cur.beginning() else { fail(r, "404 Not Found", "That recording cannot be read."); return }
        if let requested = r.query["format"] {
            guard let choice = VideoChoice(rawValue:requested) else { fail(r,"400 Bad Request","Unknown export format."); return }
            if r.query["check"] == "1" {
                if let why = VideoChoice.refusal(r) { fail(r, "503 Service Unavailable", why) } else { json(r, ["ok": true]) }
                return
            }
            choice.convert(self,r,download:String(name.dropLast(4))) { emit in
                if emit(begin) { self.clipParts(cur,begin,to,emit) }
            }
            return
        }
        guard tcpWrite(r.fd, Data(head.utf8) + begin) else { return }
        clipParts(cur,begin,to) { tcpWrite(r.fd,$0) }
    }

    private func clipParts(_ cur:VaultCursor, _ begin:Data, _ to:Double, _ emit:(Data)->Bool) {
        let scale = VaultCursor.soundScale(begin)
        var seq: UInt32 = 0, written: UInt64 = 0, move: Int64 = 0, source: URL?
        while true {
            let fresh = cur.source != source
            // a file with other settings (the camera was changed) cannot go into the same clip
            if fresh, source != nil, cur.beginning() != begin { break }
            source = cur.source
            // each file counts its time from its own start: the clip counts on from what it already holds
            guard let p = cur.whole(sequence: seq, shift: { stood in
                if fresh { move = Int64(clamping: written) - Int64(clamping: stood) }
                return move
            }, soundScale: scale) else { break }
            guard emit(p.data) else { return }
            seq &+= 1; written = UInt64(max(0, Int64(clamping: p.at) + move)) + p.length
            guard cur.nextPiece(), cur.t < to else { break }
        }
    }

    /// A place in the archived recording of a camera, when the archive has that camera and that moment.
    private func archived(_ cam: Camera, _ t: Double) -> ArchiveCursor? {
        guard let a = archive, let folder = a.folder(ip: cam.ip, name: cam.name) else { return nil }
        return ArchiveCursor(a, folder: folder, at: t)
    }

    /// Plays archived footage to one viewer, paced like the server's own recording.
    private func archivePlay(_ r: Request, _ cur: FootageCursor, _ rate: Double) {
        guard let track = FMP4.track(cur.codec, cur.sets) else { fail(r, "404 Not Found", "That recording is in a form Camdwell cannot play."); return }
        let first = cur.t
        let head = "HTTP/1.1 200 OK\r\nContent-Type: video/mp4\r\nConnection: close\r\nCache-Control: no-store\r\nX-Start: \(first)\r\nX-Quality: hd\r\nX-Mime: \(track.mime)\r\n\r\n"
        guard tcpWrite(r.fd, Data(head.utf8) + FMP4.initSegment(track)) else { return }
        let whole = PictureLength.wantsWhole(r.query[PictureLength.asking])
        var seq: UInt32 = 0, time: UInt64 = 0
        let began = Date().timeIntervalSince1970
        while true {
            guard let nals = cur.read() else { return }
            let was = cur.t, key = cur.key
            let more = step(cur)
            let dur = more ? PictureLength.ticks(gap: cur.t - was, whole: whole) : 3600
            guard tcpWrite(r.fd, FMP4.fragment(sequence: seq, time: time, duration: dur, nals: nals, key: key)) else { return }
            seq &+= 1; time += UInt64(dur)
            guard more, cur.t - was <= 15 else { return }
            while (cur.t - first) / rate - (Date().timeIntervalSince1970 - began) > 1.0 { usleep(40_000) }
        }
    }

    /// Footage from the recorder that keeps a view-only camera, passed on as it arrives. The recorder is asked directly;
    /// when it sits on a network this machine cannot reach, the relay that carries the camera's live picture is asked
    /// to fetch it instead. `tz` in the request is the viewer's offset from GMT in seconds: some recorders take the
    /// moment in their own local time.
    struct RecorderSource { let url: URL; let creds: Credentials?; let borrowed: (host: String, name: String)? }
    struct RecorderProblem: Error { let status: String; let message: String }

    /// Where a recorder's footage of a camera from a moment on is fetched from: the recorder itself, or, when it sits on
    /// a network this machine cannot reach, the relay that carries the camera's live picture (asked to fetch it for a while).
    private func recorderSource(_ cam: Camera, _ t: Double, zone: TimeZone, lighter: Bool = false) -> Result<RecorderSource, RecorderProblem> {
        guard let host = cam.nvrHost, let main = cam.nvrTrack, let login = store.current().recorders?[host], let user = login["user"], let pass = login["pass"] else {
            return .failure(RecorderProblem(status: "404 Not Found", message: "No login is saved for this camera's recorder."))
        }
        let track = lighter ? RecorderPlayback.lighterTrack(vendor: cam.nvrVendor, track: main) ?? main : main
        guard let direct = RecorderPlayback.url(host: host, vendor: cam.nvrVendor, track: track, from: Date(timeIntervalSince1970: t), span: 7200, zone: zone) else {
            return .failure(RecorderProblem(status: "404 Not Found", message: "That camera's recorder is not described well enough to ask it."))
        }
        if StreamRelay.answers(host: host) { return .success(RecorderSource(url: direct, creds: Credentials(user: user, password: pass, allowPlain: true), borrowed: nil)) }
        // the recorder's login is handed to the relay, so the relay has to be a machine on a private network (home, or a VPN's
        // own addresses): a camera list from elsewhere cannot name some other machine and be sent the login
        guard let live = URL(string: cam.subURL), let relay = live.host, Server.homely(relay), StreamRelay.isRelay(relay), var c = URLComponents(url: direct, resolvingAgainstBaseURL: false) else {
            return .failure(RecorderProblem(status: "502 Bad Gateway", message: "The recorder cannot be reached from this server."))
        }
        c.user = user; c.password = pass
        let name = "camdwell_pb_" + randomHex(6)
        guard let src = c.string, StreamRelay.add(host: relay, name: name, source: src), let u = URL(string: "rtsp://\(relay):\(live.port ?? 8554)/\(name)") else {
            return .failure(RecorderProblem(status: "502 Bad Gateway", message: "The relay would not fetch the recorder's footage."))
        }
        return .success(RecorderSource(url: u, creds: nil, borrowed: (relay, name)))
    }

    /// Recorders that sent nothing when asked for lighter footage, and when: asked again after half an hour.
    private var noLighter = [String: Double]()
    private func lighterMissing(_ host: String) -> Bool { lock.lock(); defer { lock.unlock() }; return noLighter[host].map { Date().timeIntervalSince1970 - $0 < 1800 } ?? false }
    private func lighterIsMissing(_ host: String) { lock.lock(); noLighter[host] = Date().timeIntervalSince1970; lock.unlock() }

    private func recorderPlay(_ r: Request, _ cam: Camera, _ t: Double, lighter: Bool = false) {
        let zone = Int(r.query["tz"] ?? "").flatMap { TimeZone(secondsFromGMT: $0) } ?? .current
        // the lighter stream is tried first when it is asked for; many recorders keep only the full-quality one, and
        // then that is what is played
        // (a recorder found to send none is not asked for it again while the server runs)
        let sd = lighter && !lighterMissing(cam.nvrHost ?? "") && cam.nvrTrack.flatMap({ RecorderPlayback.lighterTrack(vendor: cam.nvrVendor, track: $0) }) != nil
        for light in (sd ? [true, false] : [false]) {
            let src: RecorderSource
            switch recorderSource(cam, t, zone: zone, lighter: light) {
            case .failure(let why): fail(r, why.status, why.message); return
            case .success(let s): src = s
            }
            defer { if let b = src.borrowed { StreamRelay.remove(host: b.host, name: b.name) } }
            var first = true
            if forward(src.url, src.creds, limit: 7300, patience: light ? 8 : nil, opening: { tr in
                [Data("HTTP/1.1 200 OK\r\nContent-Type: video/mp4\r\nConnection: close\r\nCache-Control: no-store\r\nX-Start: \(t)\r\nX-Quality: \(light ? "sd" : "hd")\r\nX-Mime: \(tr.mime)\r\n\r\n".utf8) + FMP4.initSegment(tr)]
            }, write: { d in
                // the lighter stream sent nothing and the full one plays: this recorder keeps no lighter stream
                if first { first = false; if !light && sd, let host = cam.nvrHost { self.lighterIsMissing(host) } }
                return tcpWrite(r.fd, d)
            }) { return }
        }
        fail(r, "404 Not Found", "The recorder sent nothing for that time.")
    }

    /// A camera's full-quality stream, live, for one viewer: a connection of its own to the camera for as long as the
    /// viewer stays. (The wall and the recording share the lighter stream; this one is asked for by name, `q=hd`.)
    private func liveFull(_ r: Request, _ cam: Camera) {
        guard let url = URL(string: cam.mainURL) else { fail(r, "404 Not Found", "This camera has no full-quality stream."); return }
        if !pass(r, url, cam.user.isEmpty ? nil : Credentials(user: cam.user, password: cam.password, allowPlain: cam.allowBasic == true), head: "X-Quality: hd\r\nX-Content-Type-Options: nosniff\r\n", limit: 86_400, patience: 12) {
            fail(r, "503 Service Unavailable", "This camera's full-quality picture did not arrive.")
        }
    }

    /// Passes a stream on to one viewer as it arrives, until either side leaves or `limit` seconds are up. False when
    /// nothing was sent at all, so the caller can say why. `patience`: how long to wait for the stream's first word.
    /// The camera's side only queues what arrives; this, the viewer's own thread, does the writing. A viewer who
    /// cannot keep up falls behind by at most `backlog` bytes, and is then let go rather than held in memory.
    private func pass(_ r: Request, _ url: URL, _ creds: Credentials?, head extra: String, limit: Double, patience: Double? = nil,
                      backlog: Int = 16_000_000) -> Bool {
        forward(url, creds, limit: limit, patience: patience, backlog: backlog, opening: { tr in
            [Data("HTTP/1.1 200 OK\r\nContent-Type: video/mp4\r\nConnection: close\r\nCache-Control: no-store\r\n\(extra)X-Mime: \(tr.mime)\r\n\r\n".utf8) + FMP4.initSegment(tr)]
        }, write: { tcpWrite(r.fd, $0) })
    }

    /// The heart of `pass`: a stream turned into pieces a browser can play, written one by one with `write` (false when
    /// the viewer has gone). `opening` gives what goes before the first picture, once the stream's format is known.
    private func forward(_ url: URL, _ creds: Credentials?, limit: Double, patience: Double? = nil, backlog: Int = 16_000_000,
                         opening: @escaping (VideoTrack) -> [Data], write: (Data) -> Bool) -> Bool {
        let q = DispatchQueue(label: "stream.pass")
        let cond = NSCondition()
        var out = [Data](), queued = 0, ended = false, behind = false   // under `cond`
        var sentHead = false, started = false                     // on `q`
        var seq: UInt32 = 0, time: UInt64 = 0, lastRTP: UInt32?
        func put(_ d: Data) -> Bool {
            cond.lock(); defer { cond.signal(); cond.unlock() }
            if ended { return false }
            if queued + d.count > backlog { ended = true; behind = true; return false }
            out.append(d); queued += d.count
            return true
        }
        let c = RTSPClient(url: url, credentials: creds, queue: q)
        c.onParams = { codec, sets in
            guard !sentHead, let tr = FMP4.track(codec, sets) else { return }
            sentHead = true
            for d in opening(tr) { _ = put(d) }
        }
        c.onFrame = { nals, key, rtp in
            guard sentHead else { return }
            if !started { if !key { return }; started = true }
            var dur: UInt32 = 3600
            if let last = lastRTP { let d = rtp &- last; if d > 0 && d < 90_000 { dur = d } }
            lastRTP = rtp
            guard put(FMP4.fragment(sequence: seq, time: time, duration: dur, nals: nals, key: key)) else { return }
            seq &+= 1; time += UInt64(dur)
        }
        c.onClose = { _ in cond.lock(); ended = true; cond.signal(); cond.unlock() }
        c.start()
        let begun = Date(), end = begun.addingTimeInterval(limit)
        // a live stream that has said nothing after a fair wait is given up, so the viewer can be shown the lighter one
        let firstWord = begun.addingTimeInterval(min(patience ?? limit, limit))
        var wrote = false
        while true {
            cond.lock()
            let until = wrote ? end : firstWord
            while out.isEmpty && !ended && Date() < until { _ = cond.wait(until: until) }
            // one piece at a time, so a viewer found too far behind is let go at once, not after what was already queued
            let next = behind || out.isEmpty ? nil : out.removeFirst()
            if let next { queued -= next.count }
            cond.unlock()
            guard let next else { break }                         // the stream ended, the viewer fell behind, or the time is up
            wrote = true
            if !write(next) || Date() >= end { break }
        }
        cond.lock(); ended = true; cond.unlock()
        q.sync { c.stop() }
        // (what was written, not what arrived: a head that came just as the wait ran out was never sent)
        return wrote
    }

    /// Recorders play only so many cameras at once (four on some, eight on others); asked for one more, they send
    /// nothing, as they do for a time they have no footage of. One wall's count of the tiles playing from each
    /// recorder, and of the tiles in a row that got nothing: after two, the tiles that follow are told so without the
    /// recorder being asked. (Each wall asks afresh, so nothing wrong is remembered.)
    /// The tiles take their turn in the order they have on the wall, so the ones that play are the first ones.
    final class RecorderTurn {
        private let lock = NSCondition()
        private var playing = [String: Int](), misses = [String: Int](), waiting = [String: [Int]]()
        func state(_ host: String) -> (playing: Int, over: Bool) { lock.lock(); defer { lock.unlock() }; return (playing[host, default: 0], misses[host, default: 0] >= 2) }
        func started(_ host: String) { lock.lock(); playing[host, default: 0] += 1; misses[host] = 0; lock.unlock() }
        func missed(_ host: String) { lock.lock(); misses[host, default: 0] += 1; lock.unlock() }
        /// Before the tiles start: tile `place` will ask `host`.
        func enlist(_ host: String, _ place: Int) { lock.lock(); waiting[host, default: []].append(place); waiting[host]?.sort(); lock.unlock() }
        /// Waits until every tile before this one on the wall has had its turn with `host`.
        func await(_ host: String, _ place: Int) { lock.lock(); while let w = waiting[host], w.contains(place), w.first != place { lock.wait() }; lock.unlock() }
        func done(_ host: String, _ place: Int) { lock.lock(); waiting[host]?.removeAll { $0 == place }; lock.broadcast(); lock.unlock() }
    }

    /// Wall tiles start one at a time on each recorder, so that a refusal means what it says: a recorder asked for
    /// many at the same moment answers none.
    private var recorderGate = [String: DispatchSemaphore]()
    private func recorderGateFor(_ host: String) -> DispatchSemaphore {
        lock.lock(); defer { lock.unlock() }
        if let g = recorderGate[host] { return g }
        let g = DispatchSemaphore(value: 1); recorderGate[host] = g; return g
    }

    /// What a tile says when its recorder sent it nothing: with others of its cameras playing, that it has no room.
    private static func recorderQuietWords(_ n: Int) -> String {
        n > 0 ? "Its recorder plays only \(n) camera\(n == 1 ? "" : "s") at once: open this camera to look back"
              : "The recorder sent nothing for that time"
    }

    /// A wall tile looking back through the recorder that keeps a view-only camera, in the lighter stream where the
    /// recorder keeps one. Recorders play at their own pace, so the footage comes at plain speed whatever `rate` is.
    private func recorderPlayTo(_ cam: Camera, _ t: Double, zone: TimeZone, turn: RecorderTurn, place: Int, _ emit: @escaping (UInt8, Data) -> Bool) {
        guard let host = cam.nvrHost else { return }
        // the next tile waits until this one's footage arrives or fails
        turn.await(host, place)
        let gate = recorderGateFor(host)
        gate.wait()
        var holding = true
        func letGo() { if holding { holding = false; gate.signal(); turn.done(host, place) } }
        defer { letGo() }
        guard emit(9, Data()) else { return }                    // the viewer left while it waited
        let before = turn.state(host)
        if before.over { _ = emit(2, Data(Server.recorderQuietWords(before.playing).utf8)); return }
        let sd = !lighterMissing(host) && cam.nvrTrack.flatMap({ RecorderPlayback.lighterTrack(vendor: cam.nvrVendor, track: $0) }) != nil
        for light in (sd ? [true, false] : [false]) {
            let src: RecorderSource
            switch recorderSource(cam, t, zone: zone, lighter: light) {
            case .failure(let why): _ = emit(2, Data(why.message.utf8)); return
            case .success(let s): src = s
            }
            defer { if let b = src.borrowed { StreamRelay.remove(host: b.host, name: b.name) } }
            // the opening's three pieces are the format (kind 1), the moment the footage starts (kind 3) and the video's
            // own opening (kind 0); every piece after them is video
            var n = 0, viewerGone = false
            let sent = forward(src.url, src.creds, limit: 7300, patience: light ? 8 : 10, opening: { tr in
                [Data(tr.mime.utf8), Data("\(t)".utf8), FMP4.initSegment(tr)]
            }, write: { d in
                // (the lighter stream sent nothing and the full one plays: this recorder keeps no lighter stream, and the
                // tiles waiting their turn need not ask for it)
                if n == 0 { if !light && sd { self.lighterIsMissing(host) }; turn.started(host); letGo() }
                let kind: UInt8 = n == 0 ? 1 : n == 1 ? 3 : 0
                n += 1
                if !emit(kind, d) { viewerGone = true; return false }
                return true
            })
            if viewerGone { return }
            if sent { _ = emit(2, Data()); return }
            // other tiles of this wall are playing its lighter stream: the recorder keeps one, and the full-quality
            // stream would fare no better
            if light, before.playing > 0 { break }
        }
        turn.missed(host)
        _ = emit(2, Data(Server.recorderQuietWords(turn.state(host).playing).utf8))
    }

    /// Every camera on the wall down one connection. A browser opens at most six connections to a site, so a wall of
    /// six cameras with a connection each would leave none for anything else. Each piece is labelled:
    /// kind (1 byte), which camera (1 byte), length (4 bytes), then the piece itself.
    /// Kinds: 1 = this camera starts, the piece is the video format; 0 = video; 2 = this camera stopped, the piece is
    /// a sentence to show (or empty); 3 = the moment the recording being played began; 4 = there is no such camera (the
    /// sentence says so, and the camera list the page holds is out of date); 9 = nothing, still here.
    private func mux(_ r: Request) {
        let known = Set(store.all().map { $0.id })
        // a camera that is not here keeps its place (the page matches pieces to tiles by position) and is told so
        let ids = Array((r.query["ids"] ?? "").split(separator: ",", omittingEmptySubsequences: false).map(String.init).prefix(64))
        guard !ids.isEmpty, ids != [""] else { fail(r, "404 Not Found", "No cameras were asked for."); return }
        // every camera in a wall has a thread of its own: all the walls together may have 600, so that one sign-in cannot start thousands
        lock.lock(); let room = muxBusy + ids.count <= 600; if room { muxBusy += ids.count }; lock.unlock()
        guard room else { fail(r, "503 Service Unavailable", "Too many cameras are being watched at once."); return }
        defer { lock.lock(); muxBusy -= ids.count; lock.unlock() }
        let t = moment(r), rate = speed(r), full = r.query["q"] == "full"
        // the viewer's offset from GMT, for recorders that take the moment in their own local time
        let zone = Int(r.query["tz"] ?? "").flatMap { TimeZone(secondsFromGMT: $0) } ?? .current
        guard tcpWrite(r.fd, Data("HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nConnection: close\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n\r\n".utf8)) else { return }
        let wl = NSLock()
        var dead = false
        func emit(_ kind: UInt8, _ i: Int, _ d: Data) -> Bool {
            var o = Data([kind, UInt8(i), UInt8(d.count >> 24 & 255), UInt8(d.count >> 16 & 255), UInt8(d.count >> 8 & 255), UInt8(d.count & 255)])
            o.append(d)
            wl.lock(); defer { wl.unlock() }
            if dead { return false }
            if !tcpWrite(r.fd, o) { dead = true }
            return !dead
        }
        let g = DispatchGroup(), turn = RecorderTurn()
        // (looking back: the tiles that ask a recorder do so in the order they have on the wall)
        if t != nil {
            let all = store.all()
            for (i, id) in ids.enumerated() { if let c = all.first(where: { $0.id == id }), c.liveOnly == true, let host = c.nvrHost { turn.enlist(host, i) } }
        }
        for (i, id) in ids.enumerated() {
            guard known.contains(id) else { _ = emit(4, i, Data("This camera is not on this server any more.".utf8)); continue }
            g.enter()
            Thread.detachNewThread { [self] in
                defer { g.leave() }
                if let t { playTo(id, t, rate, full: full, zone: zone, turn: turn, place: i) { emit($0, i, $1) } } else { liveTo(id) { emit($0, i, $1) } }
            }
        }
        // the only way to learn that a quiet browser has gone is to write to it now and then
        while emit(9, 0, Data()) { sleep(5) }
        g.wait()
    }

    private func liveTo(_ id: String, _ emit: (UInt8, Data) -> Bool) {
        var said = ""
        while true {
            guard let f = demand(id) else { _ = emit(2, Data("This camera was removed.".utf8)); return }
            let cond = NSCondition()
            var queue = [Data](), queued = 0, over = false
            guard let s = f.watch({ d in
                cond.lock()
                if d.isEmpty || queued > 8_000_000 { over = true } else { queue.append(d); queued += d.count }
                cond.signal(); cond.unlock()
            }) else {
                // no picture yet: say why (once), and look again shortly
                let why = f.info.status
                if why != said { said = why; if !emit(2, Data(why.utf8)) { return } } else if !emit(9, Data()) { return }
                usleep(700_000)
                continue
            }
            said = ""
            var ok = emit(1, Data((f.info.mime ?? "").utf8))
            for d in s.first where ok { ok = emit(0, d) }
            while ok {
                cond.lock()
                while queue.isEmpty && !over { if !cond.wait(until: Date().addingTimeInterval(20)) { over = true } }
                let batch = queue; queue = []; queued = 0
                let stop = over
                cond.unlock()
                for d in batch where ok { ok = emit(0, d) }
                if stop { break }
            }
            f.unwatch(s.id)
            guard ok, emit(2, Data()) else { return }
            usleep(500_000)
        }
    }

    private func playTo(_ id: String, _ t: Double, _ rate: Double, full: Bool = false, zone: TimeZone = .current, turn: RecorderTurn = RecorderTurn(), place: Int = 0, _ emit: @escaping (UInt8, Data) -> Bool) {
        // a view-only camera is not recorded here: its own recorder is asked, as when the camera is opened on its own
        if let cam = store.all().first(where: { $0.id == id }), cam.liveOnly == true, cam.nvrHost != nil {
            recorderPlayTo(cam, t, zone: zone, turn: turn, place: place, emit); return
        }
        let small = rec?.keyframe(id, atOrBefore: t).map({ t - $0.t <= 15 }) == true
        var other: FootageCursor? = full || !small ? fullAt(id, t) : nil
        // just inside a break (cameras come back seconds apart after a restart): start from what was recorded next
        if other == nil, !small {
            lock.lock(); let v = vault; lock.unlock()
            if let next = v?.spans(id, from: t, to: t + 20).first(where: { $0.start >= t }) { other = fullAt(id, next.start + 0.5) }
        }
        if other == nil, !small, let cam = store.all().first(where: { $0.id == id }) { other = archived(cam, t) }
        if let cur = other, let track = FMP4.track(cur.codec, cur.sets) {
            let first = cur.t
            guard emit(1, Data(track.mime.utf8)), emit(3, Data("\(first)".utf8)), emit(0, FMP4.initSegment(track)) else { return }
            var seq: UInt32 = 0, time: UInt64 = 0
            let began = Date().timeIntervalSince1970
            while true {
                guard let nals = cur.read() else { break }
                let was = cur.t, key = cur.key
                let more = step(cur)
                let dur = more ? PictureLength.ticks(gap: cur.t - was, whole: false) : 3600
                guard emit(0, FMP4.fragment(sequence: seq, time: time, duration: dur, nals: nals, key: key)) else { return }
                seq &+= 1; time += UInt64(dur)
                guard more, cur.t - was <= 15 else { break }
                while (cur.t - first) / rate - (Date().timeIntervalSince1970 - began) > 1.0 { usleep(40_000) }
            }
            _ = emit(2, Data()); return
        }
        guard let rec, let k = rec.keyframe(id, atOrBefore: t), t - k.t <= 15, let p = rec.paramSet(id, k.pv), let track = FMP4.track(p.0, p.1) else {
            _ = emit(2, Data("Nothing was recorded then".utf8)); return
        }
        guard emit(1, Data(track.mime.utf8)), emit(3, Data("\(k.t)".utf8)), emit(0, FMP4.initSegment(track)) else { return }
        var f = k, seq: UInt32 = 0, time: UInt64 = 0
        let began = Date().timeIntervalSince1970
        let reader = rec.frameReader(id)
        while true {
            guard f.pv == k.pv, let nals = reader.read(f) else { break }
            var next = rec.next(id, after: f)
            if next == nil { for _ in 0..<20 { usleep(100_000); next = rec.next(id, after: f); if next != nil { break } } }
            let dur = next.map { PictureLength.ticks(gap: $0.t - f.t, whole: false) } ?? 3600
            guard emit(0, FMP4.fragment(sequence: seq, time: time, duration: dur, nals: nals, key: f.key)) else { return }
            seq &+= 1; time += UInt64(dur)
            guard let n = next, n.t - f.t <= 15 else { break }
            f = n
            while (f.t - k.t) / rate - (Date().timeIntervalSince1970 - began) > 1.0 { usleep(40_000) }
        }
        _ = emit(2, Data())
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
            // a device logged into again keeps everything the person set up on its cameras (wall, view-only, movement,
            // turn and zoom, recorder); only what the login itself finds is replaced
            store.update { cs in
                let old = cs
                cs.removeAll { ips.contains($0.ip) }
                cs += added.sorted { ($0.ip, $0.picture) < ($1.ip, $1.picture) }.map { n in
                    guard var m = old.first(where: { $0.ip == n.ip && $0.picture == n.picture }) else { return n }
                    m.maker = n.maker; m.model = n.model; m.mac = n.mac; m.mainURL = n.mainURL; m.subURL = n.subURL
                    m.user = n.user; m.password = n.password
                    // these went with the address and login that are now replaced
                    m.allowBasic = nil; m.multipart = nil
                    // turn and zoom set up through a relay's own address is not found by this login: it stays
                    if m.ptzHost == nil { m.onvif = n.onvif; m.ptzService = n.ptzService; m.ptzProfile = n.ptzProfile }
                    return m
                }
            }
            // a login or address may have changed: restart those feeds
            lock.lock(); for c in added { feeds[c.id]?.stop(); feeds[c.id] = nil }; lock.unlock()
            sync()
        }
        json(r, ["results": results])
    }

    /// Streams one camera to a browser for as long as the browser stays. The connection's own thread does the writing.
    private func live(_ r: Request, _ id: String) {
        if let requested = r.query["format"] {
            guard let choice = VideoChoice(rawValue:requested), demand(id) != nil else { fail(r,"400 Bad Request","Check the camera and video format."); return }
            let saving = r.query["record"] == "10"
            if r.query["check"] == "1" {
                if let why = VideoChoice.refusal(r) { fail(r, "503 Service Unavailable", why); return }
                // a camera that connects only when watched may need a moment
                for _ in 0..<32 {
                    if let f = demand(id), let s = f.watch({ _ in }) { f.unwatch(s.id); json(r, ["ok": true]); return }
                    usleep(250_000)
                }
                fail(r, "503 Service Unavailable", "This camera has no picture yet."); return
            }
            choice.convert(self,r,download:saving ? "Camdwell" : nil,seconds:saving ? 10 : nil) { emit in
                let deadline = Date().addingTimeInterval(12)
                var began = false
                self.liveTo(id) { kind, data in
                    if kind == 0 { return emit(data) }
                    if kind == 1 { began = true; return true }
                    return !began && Date() < deadline
                }
            }
            return
        }
        if r.query["q"] == "hd", let cam = store.all().first(where: { $0.id == id }), Server.twoStreams(cam) { liveFull(r, cam); return }
        guard let f = demand(id) else { fail(r, "404 Not Found", "That camera is not here."); return }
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
        let head = "HTTP/1.1 200 OK\r\nContent-Type: video/mp4\r\nConnection: close\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nX-Quality: \(store.all().first(where: { $0.id == id }).map { Server.twoStreams($0) } == true ? "sd" : "")\r\nX-Mime: \(f.info.mime ?? "")\r\n\r\n"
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
        guard l >= 0 else { log("Port \(port) is already in use. Is Camdwell running twice?"); exit(1) }
        log("Camdwell is serving on port \(port)")
        let cl = NSLock()
        var open = 0
        var asking = [String: Int]()        // connections whose request has not fully arrived yet, by address
        while let c = acceptTCP(l) {
            // a flood of connections must not be able to exhaust the machine: beyond 150 at once, new ones are turned away,
            // and so is an address that already has 24 requests it has not finished sending
            cl.lock(); let busy = open >= 150 || (asking[c.from] ?? 0) >= 24; if !busy { open += 1; asking[c.from, default: 0] += 1 }; cl.unlock()
            if busy { _ = tcpWrite(c.fd, Data("HTTP/1.1 503 Service Unavailable\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".utf8)); tcpClose(c.fd); continue }
            Thread.detachNewThread { [self] in
                var arrived = false
                func hasArrived() {
                    if arrived { return }
                    arrived = true
                    cl.lock(); if let n = asking[c.from] { asking[c.from] = n > 1 ? n - 1 : nil }; cl.unlock()
                }
                defer { hasArrived(); tcpClose(c.fd); cl.lock(); open -= 1; cl.unlock() }
                // the whole request has to arrive in time (ten seconds for its head, twenty more for what follows), however
                // slowly its bytes are sent: a caller that dribbles them cannot hold a place for hours
                var by = Date().timeIntervalSince1970 + 10
                func more() -> Data? {
                    let left = by - Date().timeIntervalSince1970
                    return left > 0 ? tcpRead(c.fd, timeout: min(15, left)) : nil
                }
                var buf = Data()
                let sep = Data("\r\n\r\n".utf8)
                var headEnd: Range<Data.Index>?
                while headEnd == nil, buf.count < 65536 {
                    guard let d = more() else { return }
                    buf.append(d); headEnd = buf.range(of: sep)
                }
                guard let he = headEnd else { return }
                let lines = String(decoding: buf[..<he.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                var headers = [String: String]()
                for line in lines.dropFirst() { if let i = line.firstIndex(of: ":") { headers[line[..<i].lowercased()] = line[line.index(after: i)...].trimmingCharacters(in: .whitespaces) } }
                // a length below nothing must not get through: it would stop the whole program when the body is cut to it
                let need = max(0, min(Int(headers["content-length"] ?? "0") ?? 0, 1_000_000))
                var body = Data(buf[he.upperBound...])
                // a minute for the body: a camera list sent from a phone on a weak signal still arrives
                by = Date().timeIntervalSince1970 + 60
                while body.count < need { guard let d = more() else { return }; body.append(d) }
                hasArrived()
                let parts = (lines.first ?? "").split(separator: " ")
                guard parts.count >= 2 else { return }
                let target = String(parts[1]).split(separator: "?", maxSplits: 1)
                var query = [String: String]()
                if target.count > 1 { for kv in target[1].split(separator: "&") { let p = kv.split(separator: "=", maxSplits: 1); if p.count == 2 { query[String(p[0])] = String(p[1]).removingPercentEncoding ?? "" } } }
                // a web page on another site must not be able to give orders to this server through the visitor's browser
                if parts[0] != "GET", let o = headers["origin"], let host = headers["host"], !o.hasSuffix("//" + host) { _ = tcpWrite(c.fd, Data("HTTP/1.1 403 Forbidden\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".utf8)); return }
                self.handle(Request(method: String(parts[0]), path: String(target.first ?? "/"), query: query, headers: headers, body: body.prefix(need), fd: c.fd, from: c.from))
            }
        }
    }
}

// Owner-issued, metadata-only credentials. Separate namespace from session cookies, still and health keys.
struct ClientKey: Codable {
    let id: String, name: String, digest: String, expires: Double
    var summary: [String:Any] { ["id":id, "name":name, "expires":expires] }
}

extension Server {
    func manageClients(_ r: Request) {
        let now = Date().timeIntervalSince1970
        var result = [String:Any]()
        if r.method == "POST" {
            let b = body(r)
            if let id = b["revoke"] as? String {
                guard store.saveSettings({ $0.clients?.removeAll { $0.id == id } }) else {
                    fail(r, "500 Internal Server Error", "The change could not be saved, so the token still works. Check that the server's disk has room, then try again."); return
                }
                store.respare()                 // the spare copy must not bring it back
            } else {
                guard let name = (b["name"] as? String)?.trimmingCharacters(in:.whitespacesAndNewlines),
                      !name.isEmpty, name.count <= 48, let days = b["days"] as? Int, [1,7,30,90].contains(days) else {
                    fail(r, "400 Bad Request", "Choose a name and expiry."); return
                }
                let secret = "cdw_" + randomHex(32)
                let key = ClientKey(id:randomHex(12), name:name, digest:Self.storedSessionToken(secret), expires:now+Double(days)*86400)
                var added = false
                store.updateSettings { s in
                    var keys = (s.clients ?? []).filter { $0.expires > now }
                    if keys.count < 20 { keys.append(key); s.clients = keys; added = true }
                }
                guard added else { fail(r, "400 Bad Request", "Revoke an unused token first."); return }
                result["token"] = secret
            }
        }
        result["clients"] = (store.current().clients ?? []).filter { $0.expires > now }.map { $0.summary }
        json(r, result)
    }

    private func clientData(_ name: String) -> [String:Any]? {
        let now = Date().timeIntervalSince1970
        switch name {
        case "cameras":
            lock.lock(); let current = feeds; lock.unlock()
            return ["cameras":store.all().map { c -> [String:Any] in
                ["id":c.id, "name":c.name, "live":current[c.id]?.info.live ?? false, "liveOnly":c.liveOnly ?? false]
            }]
        case "events":
            return ["events":events.list(from:now-86400,to:now,camera:nil,limit:50).map { e -> [String:Any] in
                ["camera":e.camera,"start":e.start,"end":e.end,"labels":e.labels,"source":e.origin]
            }]
        case "recordings":
            lock.lock(); let v = vault, small = rec; lock.unlock()
            return ["recordings":store.all().map { c -> [String:Any] in
                let full = v?.spans(c.id, from:now-86400,to:now).suffix(20).map { [$0.start,$0.end] } ?? []
                let wall = small?.spans(c.id, from:now-86400,to:now).suffix(20).map { [$0.start,$0.end] } ?? []
                return ["camera":c.id,"full":full,"standard":wall]
            }]
        default: return nil
        }
    }

    func clientRequest(_ r: Request) {
        guard r.headers["origin"] == nil, r.query.isEmpty else { fail(r,"403 Forbidden","Use a direct client and authorization header."); return }
        let auth = r.headers["authorization"] ?? ""
        let now = Date().timeIntervalSince1970
        let digest = Self.storedSessionToken(String(auth.dropFirst(7)))
        guard auth.lowercased().hasPrefix("bearer cdw_"), (store.current().clients ?? []).contains(where: { sameText($0.digest,digest) && $0.expires > now }) else {
            json(r, ["error":"API token required"],status:"401 Unauthorized",extra:["WWW-Authenticate: Bearer"]); return
        }
        if r.path != "/mcp" {
            guard r.method == "GET", let data = clientData(String(r.path.dropFirst("/api/v1/".count))) else {
                fail(r,"403 Forbidden","Only camera, event and recording metadata are available."); return
            }
            json(r,data); return
        }
        guard r.method == "POST" else { json(r,[:],status:"405 Method Not Allowed",extra:["Allow: POST"]); return }
        let input = body(r), id: Any = input["id"] ?? NSNull()
        func error(_ code: Int, _ message: String) { json(r,["jsonrpc":"2.0","id":id,"error":["code":code,"message":message]]) }
        func reply(_ obj: [String:Any]) { json(r,["jsonrpc":"2.0","id":id,"result":obj]) }
        guard input["jsonrpc"] as? String == "2.0", let method = input["method"] as? String else {
            error(-32600,"Invalid request"); return
        }
        if input["id"] == nil, method.hasPrefix("notifications/") { send(r,"202 Accepted",Data()); return }
        guard id is Int || id is String else { error(-32600,"Invalid id"); return }
        let params = input["params"] as? [String:Any] ?? [:]
        switch method {
        case "initialize":
            reply(["protocolVersion":"2025-06-18","capabilities":["tools":[:]] as [String:[String:Bool]],
                   "serverInfo":["name":"camdwell","version":Server.version]])
        case "ping": reply([:])
        case "tools/list":
            let tools = [("cameras","Camera names and live status"),("events","Up to 50 events in the last day"),("recordings","Latest 20 recording spans per camera and quality in the last day, Unix seconds")]
            reply(["tools":tools.map { name,details -> [String:Any] in
                ["name":name, "description":details, "inputSchema":["type":"object","properties":[String:String](),"additionalProperties":false] as [String:Any],
                 "annotations":["readOnlyHint":true,"destructiveHint":false]]
            }])
        case "tools/call":
            guard let name = params["name"] as? String, (params["arguments"] as? [String:Any] ?? [:]).isEmpty,
                  let data = clientData(name), let encoded = try? JSONSerialization.data(withJSONObject:data) else {
                error(-32602,"Unknown tool or arguments"); return
            }
            reply(["content":[["type":"text","text":String(decoding:encoded,as:UTF8.self)]]])
        default: error(-32601,"Method not found")
        }
    }
}
