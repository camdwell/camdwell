import SwiftUI
import AVFoundation
import CoreMedia
import QuartzCore
import CamKit
import OSLog

/// Plays one camera stream into a video layer, straight from the camera or through a Camdwell server's web address.
/// Reconnects by itself.
final class LivePlayer: ObservableObject {
    @Published var live = false
    /// What to tell the user while there is no picture.
    @Published var status = "Connecting…"
    /// Something the user should know about a stream that is playing, in plain words; empty when all is well.
    @Published var trouble = ""
    /// The camera refused this player because it has no room for another viewer; cleared when a picture arrives.
    @Published var full = false
    private var keys = KeyWatch()
    /// Asks this stream's recorder to send a complete picture now; nil for a stream that has nobody to ask.
    private var askKey: (() -> Void)?
    // the newest complete picture as the camera sent it, kept for still images (remote viewing)
    private var keyCodec = RTSPClient.Codec.h264
    private var keySets = [Data]()
    private var keyNals = [Data]()

    func newestKeyframe() -> (codec: RTSPClient.Codec, sets: [Data], nals: [Data])? {
        lock.lock(); defer { lock.unlock() }
        return keyNals.isEmpty || keySets.isEmpty ? nil : (keyCodec, keySets, keyNals)
    }
    let layer = AVSampleBufferDisplayLayer()
    /// True once the camera has sent sound in a form that can be played.
    @Published var hasSound = false
    /// Switched on by the enlarged view's speaker button (main thread); read on the player's queue.
    var soundOn = false { didSet { if !soundOn { sound.stop() }; q.async { if !self.soundOn { self.serverAudio?.stop(); self.serverAudio = nil; self.sound.stop() }; self.serverSound() } } }
    /// Recorded sound is only played at normal speed.
    var replaySound = true
    private let sound = SoundPlayer()
    /// The camera whose own sound-enhancer amounts apply to what this player plays.
    var enhanceFor: String? { get { sound.camera } set { sound.camera = newValue } }
    private var audioFormat: AudioFormat?
    private var rSound: Recording.SoundReader?

    private let q = DispatchQueue(label: "player", qos: .userInteractive)
    private var client: RTSPClient?
    /// The same camera reached through a Camdwell server's web address, when that is how it is watched.
    private var server: ServerStream?
    private var serverAudio: ServerSound?
    /// What a server said about this camera's sound ("aac", "pcm" or nothing), from its address or asked once the picture is up.
    private var serverSoundKind = ""
    private var serverSoundRate = 8000
    /// Set when a server refused the saved password: nothing more is asked until it is saved again (Settings, Camdwell Server).
    private var refusedLogin = false
    /// Which stream a Camdwell server says it is sending: "hd", "sd", or nothing when it did not say.
    @Published var served = ""
    /// Recorded footage from a server played to its end.
    @Published var ended = false
    /// What to tell the user when a server's sound is not arriving; empty when all is well.
    @Published var soundNote = ""
    private var format: CMVideoFormatDescription?
    private var waitKey = true
    private var gen = 0
    private var url: URL?
    private var creds: Credentials?
    private let lock = NSLock()
    private var count = 0
    private var failures = 0
    /// Set for wall tiles: everything this player receives is kept in the rolling recording under this name.
    var recordAs: String?
    /// For the enlarged view: look back through the recording a wall tile made, without recording anything itself.
    var replayAs: String?
    private var replayCount = 0
    /// Recorded frames shown since launch (for the tests).
    var replayed: Int { lock.lock(); defer { lock.unlock() }; return replayCount }
    // looking back: while `replaying`, the layer shows the recording and live frames are only recorded
    private var replaying = false
    /// Evens out live frames that arrive in clumps. Used on `q` only.
    private var pacer = Pacer()
    private var seekGen = 0
    private var rCur: Recorder.Frame?
    private var rPV: Int16 = -1
    private var rFormat: CMVideoFormatDescription?
    private var rFH: FileHandle?
    private var rChunk: Int32 = -1
    private var rLastT = 0.0
    private static let gap = 15.0            // longest hole in the recording still shown as one continuous picture
    /// Live pictures actually put on screen since this player last connected.
    var drawn: Int { lock.lock(); defer { lock.unlock() }; return drawnCount }
    private var drawnCount = 0
    /// Frames shown since the stream started (for the health read-out and the tests).
    var frames: Int { lock.lock(); defer { lock.unlock() }; return count }

    init() {
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = NSColor.black.cgColor
        LivePlayer.hostTimebase(layer)
    }

    /// Makes the layer keep the host clock's time, so a frame stamped with a moment on that clock is shown then.
    static func hostTimebase(_ layer: AVSampleBufferDisplayLayer) {
        var tb: CMTimebase?
        guard CMTimebaseCreateWithSourceClock(allocator: nil, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &tb) == noErr, let tb else { return }
        CMTimebaseSetTime(tb, time: CMClockGetTime(CMClockGetHostTimeClock()))
        CMTimebaseSetRate(tb, rate: 1)
        layer.controlTimebase = tb
    }


    /// How much video is arriving (kilobits a second, measured two seconds at a time) and the size of its picture.
    @Published var kbps = 0
    @Published var picture = ""
    private var meter = RateMeter()

    /// Called on the player's queue for every picture that arrives.
    private func tally(_ bytes: Int, _ fmt: CMVideoFormatDescription) {
        guard let k = meter.add(bytes) else { return }
        let d = CMVideoFormatDescriptionGetDimensions(fmt), size = d.width > 0 ? "\(d.width)×\(d.height)" : ""
        DispatchQueue.main.async { if self.kbps != k { self.kbps = k }; if self.picture != size { self.picture = size } }
    }

    /// Logins the camera refused, remembered across players: stepping to another camera, pressing HD or SD, or a new tile all make
    /// a new player, and each must not offer the same wrong password again before the back-off has passed.
    private static var refused = [String: (at: Date, count: Int)]()
    private static let refusedLock = NSLock()
    private static func key(_ url: URL, _ c: Credentials?) -> String { "\(url.host ?? "")|\(url.port ?? 0)|\(c?.user ?? "")|\(c?.password.hashValue ?? 0)" }
    /// How long a refused login must still rest: the first refusal ten minutes, every later one half an hour.
    private static func wait(_ count: Int) -> Double { count <= 1 ? 600 : 1800 }
    private static func holdOff(_ k: String) -> Double {
        refusedLock.lock(); defer { refusedLock.unlock() }
        guard let r = refused[k] else { return 0 }
        return max(wait(r.count) - Date().timeIntervalSince(r.at), 0)
    }
    /// Notes a refusal and says how long to wait. A second player refused while the back-off still runs does not count as another try.
    private static func noteRefused(_ k: String) -> Double {
        refusedLock.lock(); defer { refusedLock.unlock() }
        if let r = refused[k], wait(r.count) - Date().timeIntervalSince(r.at) > 0 { return wait(r.count) - Date().timeIntervalSince(r.at) }
        let n = (refused[k]?.count ?? 0) + 1
        refused[k] = (Date(), n)
        return wait(n)
    }
    private static func clearRefused(_ k: String) { refusedLock.lock(); refused[k] = nil; refusedLock.unlock() }

    /// `askKey`: for a camera on a recorder that can be asked for a complete picture (see `KeyWatch`).
    func play(_ url: URL, _ creds: Credentials?, askKey: (() -> Void)? = nil) {
        q.async {
            self.askKey = askKey
            // the same stream with a changed login is a new request
            guard url != self.url || creds != self.creds || (self.client == nil && self.server == nil) else { return }
            // what another stream sent says nothing about this one (a new try at the same stream keeps what is known,
            // so the sound buttons do not come and go with every reconnection)
            if url != self.url { self.audioFormat = nil; DispatchQueue.main.async { if self.hasSound { self.hasSound = false } } }
            DispatchQueue.main.async { if self.ended { self.ended = false } }
            self.url = url; self.creds = creds
            self.refusedLogin = false; self.failures = 0
            self.connect()
        }
    }

    func stop() {
        q.async {
            self.gen += 1
            self.client?.stop(); self.client = nil; self.url = nil
            self.server?.stop(); self.server = nil
            self.serverAudio?.stop(); self.serverAudio = nil
            self.sound.stop(); self.rSound = nil
            DispatchQueue.main.async { self.live = false }
        }
    }

    /// Another try now (a server's password saved afresh), also after a refusal.
    func retry() {
        q.async {
            guard self.url != nil else { return }
            self.refusedLogin = false; self.failures = 0; self.connect()
        }
    }

    /// The same, if what is playing comes from this server (its password has just been accepted).
    func retry(server base: String) {
        q.async { if let u = self.url, u.scheme != "rtsp", ServerLink.base(of: u) == base { self.refusedLogin = false; self.failures = 0; self.connect() } }
    }

    /// When the picture was lost, if it is lost now (main thread only).
    private(set) var downSince: Double?

    private static let log = Logger(subsystem: "com.stephentemkin.camdwell", category: "stream")
    private func say(_ s: String, live: Bool) {
        let host = url?.host ?? ""
        DispatchQueue.main.async {
            // every change of a stream's state is kept in the system log (no logins in it): what a camera answered is
            // otherwise gone the moment the picture comes back
            if self.status != s { LivePlayer.log.notice("\(host, privacy: .public) \(self.recordAs == nil ? "view" : "wall", privacy: .public): \(s, privacy: .public)") }
            if self.status != s { self.status = s }
            if self.live != live { self.live = live }
            if live { self.downSince = nil } else if self.downSince == nil { self.downSince = Date().timeIntervalSince1970 }
        }
    }

    private func connect() {
        gen += 1
        let g = gen
        client?.stop(); client = nil
        server?.stop(); server = nil
        serverAudio?.stop(); serverAudio = nil
        format = nil; waitKey = true; keys.reset()
        lock.lock(); drawnCount = 0; lock.unlock()
        meter.reset()
        // what the last address served, and what it said about sound, are not carried over to the next
        DispatchQueue.main.async { self.kbps = 0; if !self.served.isEmpty { self.served = "" }; if !self.soundNote.isEmpty { self.soundNote = "" }; if self.ended { self.ended = false } }
        guard let url else { return }
        if url.scheme == "http" || url.scheme == "https" {
            guard !refusedLogin else { return }
            say("Connecting…", live: false)
            connectServer(url, g)
            return
        }
        let loginKey = LivePlayer.key(url, creds)
        let rest = LivePlayer.holdOff(loginKey)
        if rest > 0 {
            say("The camera refused its login. The password may have been changed.", live: false)
            q.asyncAfter(deadline: .now() + rest) { if g == self.gen { self.connect() } }
            return
        }
        say("Connecting…", live: false)
        let c = RTSPClient(url: url, credentials: creds, queue: q)
        c.onParams = { [weak self] codec, sets in
            guard let self, g == self.gen else { return }
            self.format = LivePlayer.describe(codec, sets)
            self.waitKey = true
            if let id = self.recordAs { Recorder.shared.params(id, codec, sets) }
            self.lock.lock(); self.keyCodec = codec; self.keySets = sets; self.keyNals = []; self.lock.unlock()
        }
        c.onAudioFormat = { [weak self] f in
            guard let self, g == self.gen else { return }
            self.audioFormat = f
            DispatchQueue.main.async { if !self.hasSound { self.hasSound = true } }
        }
        c.onAudio = { [weak self] d, _ in
            guard let self, g == self.gen, let f = self.audioFormat else { return }
            if let id = self.recordAs { Recorder.shared.appendAudio(id, f, d) }
            if self.soundOn, !self.replaying { self.sound.live = true; self.sound.feed(f, d) }
        }
        self.pacer.reset()
        c.onFrame = { [weak self] nals, key, ts in
            guard let self, g == self.gen else { return }
            // A recorder that sends a full picture only every twelve seconds leaves a viewer who joins in the middle, or
            // whose picture broke, with nothing to show until the next: it is asked to send one now. This comes before
            // anything that needs the picture's settings: a relay may pass those on only with a full picture, so a
            // viewer who joins in the middle has none yet, and that is the very viewer who must ask.
            let ask = self.keys.arrived(key: key, waiting: self.waitKey && !self.replaying, now: CACurrentMediaTime())
            if ask, let a = self.askKey {
                LivePlayer.log.notice("\(url.host ?? "", privacy: .public): waiting for a full picture, asking the recorder for one")
                a()
            }
            guard let fmt = self.format else { return }
            self.tally(nals.reduce(0) { $0 + $1.count }, fmt)
            if let id = self.recordAs { Recorder.shared.append(id, nals, key: key) }
            if key { self.lock.lock(); self.keyNals = nals; let sets = self.keySets, codec = self.keyCodec; self.lock.unlock()
                if let id = self.recordAs { Detection.shared.keyframe(id, codec: codec, sets: sets, nals: nals) } }
            if key, self.keys.gap > 0 { let t = self.keys.note; DispatchQueue.main.async { if self.trouble != t { self.trouble = t } } }
            self.lock.lock(); self.count += 1; let first = self.count == 1; self.lock.unlock()
            if first || !self.live { self.failures = 0; LivePlayer.clearRefused(loginKey); self.say("Live", live: true); DispatchQueue.main.async { if self.full { self.full = false } } }
            if self.replaying { return }
            if self.waitKey { if !key { return }; self.waitKey = false }
            // shown at the camera's own pace, a moment behind, so frames that arrive in clumps do not freeze and rush
            let now = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
            let due = self.pacer.due(ts: ts, now: now)
            // a frame that is already due is shown the moment it is decoded: given a time that has passed by then,
            // the layer would throw it away as late, and a run of those is a picture that moves in steps
            guard let sb = LivePlayer.sample(nals, key: key, fmt, at: due - now > 0.012 ? CMTime(seconds: due, preferredTimescale: 90000) : nil) else { return }
            let r = self.layer.sampleBufferRenderer
            if r.status == .failed { r.flush(); self.waitKey = true; self.pacer.reset(); return }
            r.enqueue(sb)
            self.lock.lock(); self.drawnCount += 1; self.lock.unlock()
        }
        c.onClose = { [weak self, weak c] why in
            guard let self, g == self.gen else { return }
            let refused = c?.loginRefused == true, noRoom = c?.refusedViewer == true
            DispatchQueue.main.async { if self.full != noRoom { self.full = noRoom } }
            LivePlayer.log.notice("\(url.host ?? "", privacy: .public) steps: \((c?.trail ?? []).joined(separator: "; "), privacy: .public)")
            self.say(refused ? "The camera refused its login. The password may have been changed." : "No picture: \(why). Trying again…", live: false)
            // A refused login is asked again only rarely: cameras count wrong passwords and lock the account, and one
            // try every half hour stays under every count we know of. Anything else is retried, less and less often.
            self.failures += 1
            let wait = refused ? LivePlayer.noteRefused(loginKey) : min(3.0 * Double(self.failures), 30)
            self.q.asyncAfter(deadline: .now() + wait) { if g == self.gen { self.connect() } }
        }
        client = c
        c.start()
    }

    // MARK: through a Camdwell server

    /// The picture comes from a Camdwell server over its web address: live (`/live/`) or recorded footage (`/play/`).
    private func connectServer(_ url: URL, _ g: Int) {
        let c = ServerStream(url: url, queue: q)
        c.onQuality = { [weak self] s in
            guard let self, g == self.gen else { return }
            DispatchQueue.main.async { if self.served != s { self.served = s } }
        }
        c.onParams = { [weak self] codec, sets in
            guard let self, g == self.gen else { return }
            self.format = LivePlayer.describe(codec, sets)
            self.waitKey = true
            self.lock.lock(); self.keyCodec = codec; self.keySets = sets; self.keyNals = []; self.lock.unlock()
        }
        c.onAU = { [weak self] nals, key in
            guard let self, g == self.gen, let fmt = self.format else { return }
            self.tally(nals.reduce(0) { $0 + $1.count }, fmt)
            if key { self.lock.lock(); self.keyNals = nals; self.lock.unlock() }
            self.lock.lock(); self.count += 1; let first = self.count == 1; self.lock.unlock()
            if first || !self.live { self.failures = 0; self.say("Live", live: true) }
            if self.replaying { return }
            if self.waitKey { if !key { return }; self.waitKey = false }
            // the server has already evened out recorded footage; live pictures are shown as they come
            guard let sb = LivePlayer.sample(nals, key: key, fmt) else { return }
            let r = self.layer.sampleBufferRenderer
            if r.status == .failed { r.flush(); self.waitKey = true; return }
            r.enqueue(sb)
            self.lock.lock(); self.drawnCount += 1; let firstDrawn = self.drawnCount == 1; self.lock.unlock()
            if firstDrawn { self.serverSound() }
        }
        c.onClose = { [weak self, weak c] why in
            guard let self, g == self.gen else { return }
            let refused = c?.loginRefused == true
            // recorded footage that has run out is not asked for again and again
            if !refused, url.path.hasPrefix("/play/"), self.drawn > 0 {
                self.say("This recording has played to its end.", live: false)
                self.server = nil                               // so that the same moment can be asked for again
                DispatchQueue.main.async { self.ended = true }
                return
            }
            self.say(refused ? (why == ServerStream.refusedNote ? why : "No picture: \(why).") : "No picture: \(why). Trying again…", live: false)
            // a refused sign-in is not tried again by itself: a server shuts everyone out after a few wrong passwords
            if refused { self.refusedLogin = true; return }
            self.failures += 1
            let wait = min(3.0 * Double(self.failures), 30)
            self.q.asyncAfter(deadline: .now() + wait) { if g == self.gen { self.connect() } }
        }
        server = c
        // the address says whether the camera sends sound (see Library.syncServer)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        serverSoundKind = items.first { $0.name == "a" }?.value ?? ""
        serverSoundRate = Int(items.first { $0.name == "r" }?.value ?? "") ?? 8000
        let has = !serverSoundKind.isEmpty
        // recorded footage may carry sound whatever the live picture's address says: the speaker button is offered
        let recorded = url.path.hasPrefix("/play/")
        sound.live = !recorded
        DispatchQueue.main.async { if recorded { self.hasSound = true } else if self.hasSound != has { self.hasSound = has }; self.soundNote = "" }
        // A camera the server connects only while someone watches may not have been heard yet when the walls were
        // brought in: once its picture is up, the server is asked again what sound it sends.
        if !has, url.path.hasPrefix("/live/") {
            let base = ServerLink.base(of: url), id = url.deletingPathExtension().lastPathComponent
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 6) { [weak self] in
                let (r, list) = ServerLink.shared.cameras(base)
                guard r == .ok, let e = list.first(where: { ($0["id"] as? String) == id }), let kind = e["audio"] as? String, !kind.isEmpty else { return }
                let rate = e["audioRate"] as? Int ?? 8000
                self?.q.async {
                    guard let self, g == self.gen else { return }
                    self.serverSoundKind = kind; self.serverSoundRate = rate
                    DispatchQueue.main.async { self.hasSound = true }
                    self.serverSound()
                }
            }
        }
        c.start()
    }

    /// Starts or stops the server's sound for this camera, to match the speaker button. On the player's queue.
    private func serverSound() {
        guard let url, let server else { return }
        if url.path.hasPrefix("/play/") {
            // recorded footage: its sound is asked for from the moment the first picture was recorded
            if soundOn, drawn > 0 {
                if serverAudio == nil, let t = server.startTime ?? items(url)["t"].flatMap({ Double($0) }),
                   let a = ServerSound(play: url, from: t, into: sound) {
                    a.onNote = { [weak self] note in DispatchQueue.main.async { self?.soundNote = note } }
                    serverAudio = a; a.start()
                }
            } else { serverAudio?.stop(); serverAudio = nil }
            return
        }
        guard url.path.hasPrefix("/live/") else { return }
        if soundOn, !serverSoundKind.isEmpty, drawn > 0 {
            if serverAudio == nil, let a = ServerSound(live: url, kind: serverSoundKind, rate: serverSoundRate, into: sound) {
                a.onNote = { [weak self] note in DispatchQueue.main.async { self?.soundNote = note } }
                serverAudio = a; a.start()
            }
        } else {
            serverAudio?.stop(); serverAudio = nil
            DispatchQueue.main.async { if !self.soundNote.isEmpty { self.soundNote = "" } }
        }
    }

    private func items(_ u: URL) -> [String: String] {
        var out = [String: String]()
        for i in URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems ?? [] { out[i.name] = i.value }
        return out
    }

    // MARK: looking back

    private func feedRecorded(_ e: Recorder.Frame, _ id: String) {
        if e.pv != rPV || rFormat == nil {
            guard e.key, let p = Recorder.shared.paramSet(id, e.pv) else { return }
            rFormat = LivePlayer.describe(p.0, p.1)
            rPV = e.pv
        }
        if e.chunk != rChunk {
            try? rFH?.close()
            rFH = try? FileHandle(forReadingFrom: Recorder.shared.url(id, e.chunk))
            rChunk = e.chunk
        }
        guard let fmt = rFormat, let fh = rFH, (try? fh.seek(toOffset: UInt64(e.off))) != nil,
              let d = try? fh.read(upToCount: Int(e.size)), d.count == Int(e.size) else { return }
        rLastT = e.t
        tally(d.count, fmt)
        guard let sb = LivePlayer.sample(LivePlayer.split(d), key: e.key, fmt) else { return }
        let r = layer.sampleBufferRenderer
        if r.status == .failed { r.flush(); rPV = -1; return }
        r.enqueue(sb)
        lock.lock(); replayCount += 1; lock.unlock()
    }

    /// A stored frame (each part prefixed with its length) back into its parts.
    static func split(_ d: Data) -> [Data] {
        var nals = [Data]()
        var i = 0
        while i + 4 <= d.count {
            let n = Int(d[d.startIndex + i]) << 24 | Int(d[d.startIndex + i + 1]) << 16 | Int(d[d.startIndex + i + 2]) << 8 | Int(d[d.startIndex + i + 3])
            i += 4
            guard n > 0, i + n <= d.count else { break }
            nals.append(d.subdata(in: (d.startIndex + i)..<(d.startIndex + i + n)))
            i += n
        }
        return nals
    }

    private func blank() { layer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil) }

    /// Shows the recording at `t`. `exact` plays forward from the keyframe to that very frame; otherwise the keyframe alone (while dragging).
    func seek(_ t: Double, exact: Bool) {
        lock.lock(); seekGen += 1; let g = seekGen; lock.unlock()
        q.async {
            self.lock.lock(); let cur = self.seekGen; self.lock.unlock()
            guard cur == g, let id = self.replayAs ?? self.recordAs else { return }
            if !self.replaying { self.replaying = true; self.layer.sampleBufferRenderer.flush() }
            self.sound.flush()
            self.rSound = exact ? Recorder.shared.soundReader(id, from: t) : nil
            guard let k = Recorder.shared.keyframe(id, atOrBefore: t), t - k.t <= LivePlayer.gap else {
                self.blank(); self.rCur = nil          // nothing was recorded around then
                return
            }
            self.feedRecorded(k, id)
            self.rCur = k
            if exact {
                var n = 0
                while n < 300, let c = self.rCur, let x = Recorder.shared.next(id, after: c), x.t <= t { self.feedRecorded(x, id); self.rCur = x; n += 1 }
            }
        }
    }

    /// Plays the recording on up to `t`.
    func advance(_ t: Double) {
        lock.lock(); let g = seekGen; lock.unlock()
        q.async {
            self.lock.lock(); let cur = self.seekGen; self.lock.unlock()
            guard cur == g, self.replaying, let id = self.replayAs ?? self.recordAs else { return }
            if self.rCur == nil {                      // playing through a hole: pick up where the recording resumes
                guard let k = Recorder.shared.keyframe(id, atOrBefore: t), t - k.t <= LivePlayer.gap else { return }
                self.feedRecorded(k, id); self.rCur = k
            }
            var n = 0
            while n < 60, let c = self.rCur, let x = Recorder.shared.next(id, after: c), x.t <= t { self.feedRecorded(x, id); self.rCur = x; n += 1 }
            if t - self.rLastT > LivePlayer.gap { self.blank(); self.rCur = nil }
            if self.soundOn, self.replaySound {
                if self.rSound == nil { self.rSound = Recorder.shared.soundReader(id, from: t) }
                self.sound.live = false
                for s in self.rSound?.next(until: t + 0.25) ?? [] { self.sound.feed(s.format, s.data) }
            } else if self.rSound != nil { self.rSound = nil; self.sound.flush() }
        }
    }

    /// Back to the live picture (it appears with the camera's next keyframe).
    func showLive() {
        lock.lock(); seekGen += 1; lock.unlock()
        q.async {
            guard self.replaying else { return }
            self.replaying = false
            self.rCur = nil; self.rPV = -1; self.rFormat = nil
            try? self.rFH?.close(); self.rFH = nil; self.rChunk = -1
            self.rSound = nil; self.sound.flush()
            self.layer.sampleBufferRenderer.flush()
            self.pacer.reset()
            self.waitKey = true
        }
    }

    static func describe(_ codec: RTSPClient.Codec, _ sets: [Data]) -> CMVideoFormatDescription? {
        let ptrs: [UnsafeMutablePointer<UInt8>] = sets.map { d in
            let p = UnsafeMutablePointer<UInt8>.allocate(capacity: d.count)
            d.copyBytes(to: p, count: d.count)
            return p
        }
        defer { ptrs.forEach { $0.deallocate() } }
        let cptrs = ptrs.map { UnsafePointer<UInt8>($0) }
        let sizes = sets.map { $0.count }
        var fmt: CMFormatDescription?
        if codec == .h265 {
            CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: nil, parameterSetCount: sets.count, parameterSetPointers: cptrs,
                                                                parameterSetSizes: sizes, nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &fmt)
        } else {
            CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: sets.count, parameterSetPointers: cptrs,
                                                                parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &fmt)
        }
        // a recorder's squeezed picture (960×1080 of a 16:9 camera) is marked with its true shape
        return fmt.map { FMP4.shaped($0) }
    }

    /// One compressed frame wrapped for the video layer, marked to be shown as soon as it is decoded.
    /// With `at`, the frame is shown at that moment on the host clock instead (live pictures, evened out by `Pacer`).
    static func sample(_ nals: [Data], key: Bool, _ fmt: CMVideoFormatDescription, at pts: CMTime? = nil) -> CMSampleBuffer? {
        var total = 0
        for n in nals { total += 4 + n.count }
        var bb: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: total, blockAllocator: nil, customBlockSource: nil,
                                                 offsetToData: 0, dataLength: total, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &bb) == noErr, let bb else { return nil }
        var off = 0
        for n in nals {
            var be = UInt32(n.count).bigEndian
            CMBlockBufferReplaceDataBytes(with: &be, blockBuffer: bb, offsetIntoDestination: off, dataLength: 4)
            n.withUnsafeBytes { raw in _ = CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: bb, offsetIntoDestination: off + 4, dataLength: n.count) }
            off += 4 + n.count
        }
        var sb: CMSampleBuffer?
        var size = total
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: pts ?? CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: bb, formatDescription: fmt, sampleCount: 1, sampleTimingEntryCount: 1,
                                        sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sb) == noErr, let sb else { return nil }
        if let arr = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true), CFArrayGetCount(arr) > 0 {
            let d = unsafeBitCast(CFArrayGetValueAtIndex(arr, 0), to: CFMutableDictionary.self)
            if pts == nil { CFDictionarySetValue(d, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()) }
            if !key { CFDictionarySetValue(d, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()) }
        }
        return sb
    }
}

/// Every player on screen, so the tests can ask how each one is doing.
enum Players {
    /// One player per camera on the wall. They run (and record) whether or not their tile is on screen.
    static var wall = [UUID: LivePlayer]()
    static var all: [UUID: () -> LivePlayer?] { wall.mapValues { p in { p } } }
    /// The enlarged view's player, when one is open.
    static var enlarged: (() -> LivePlayer?)?
}

final class VideoHostView: NSView {
    let video: AVSampleBufferDisplayLayer
    init(_ v: AVSampleBufferDisplayLayer) {
        video = v
        super.init(frame: .zero)
        wantsLayer = true
        layer = CALayer()
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(v)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        video.frame = bounds
        CATransaction.commit()
    }
}

struct StreamView: NSViewRepresentable {
    let player: LivePlayer
    func makeNSView(context: Context) -> VideoHostView { VideoHostView(player.layer) }
    func updateNSView(_ v: VideoHostView, context: Context) {}
}
