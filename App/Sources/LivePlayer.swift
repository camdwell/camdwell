import SwiftUI
import AVFoundation
import CoreMedia
import QuartzCore
import Combine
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
    #if STORE
    private var demo: DemoStream?
    private var idle: Bool { client == nil && server == nil && demo == nil }
    #else
    private var idle: Bool { client == nil && server == nil }
    #endif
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
    /// A recording is held at the picture on screen (paused, or stepped through one picture at a time): there is no
    /// stream, and the picture is not one to cover with "Connecting…".
    @Published var held = false
    /// For a recording played from a Camdwell server: the moment the picture on screen was recorded (seconds since
    /// 1970). Nil when that is not known (live pictures, a recorder's own footage, nothing shown yet).
    var shownAt: Double? { lock.lock(); defer { lock.unlock() }; return shownTime }
    private var shownTime: Double?
    /// When the complete picture that the one on screen hangs on was recorded.
    private var shownKeyTime: Double?
    /// How much footage a server sends before `moment` when asked to play from it: it can only begin at the complete
    /// picture before, which is known while that moment is in the stretch on screen. Nil when it is not known.
    func leadIn(to moment: Double) -> Double? {
        lock.lock(); defer { lock.unlock() }
        guard let k = shownKeyTime, let s = shownTime, moment >= k - StepTime.slack, moment <= s + 0.5 else { return nil }
        return max(0, moment - k)
    }
    /// The moment the picture stepped to was recorded; nil until a recording is stepped through one picture at a
    /// time, and again once it plays on.
    @Published var stepTime: Double?
    /// True while the pictures for a step are being fetched.
    @Published var stepBusy = false
    /// Why a step could not be made, when it could not.
    @Published var stepNote = ""
    /// Why nothing more is asked for by itself, when that is so: a paired server, asked because the recorder could
    /// not be reached, could not play the recording either.
    @Published var gaveUp = ""
    /// What is asked for is a paired server's recording, in place of a recorder's that could not be reached.
    private var usingFallback = false
    /// Says that a recorder asked for footage could not be reached at all (the number is the request's, see `play`).
    let recorderUnreachable = PassthroughSubject<Int, Never>()
    private var recorderRequest: Int?
    /// The exact moment a server's recording is to carry on from (see `play`). On the player's queue.
    private var showFrom: Double?
    /// A server's recording stopped coming. That may be its end, a link that failed, or a server that was shut down,
    /// and these cannot always be told apart. So it is asked for once more from its last picture, and is at its end
    /// only when nothing further comes. This sends the moment of the last picture shown (seconds since 1970), so
    /// that it can be asked for from there.
    let stopped = PassthroughSubject<Double, Never>()
    /// How many times `play` has been called (under `lock`): the news that a recording stopped is dropped if
    /// something else was asked for since.
    private var asks = 0
    /// The latest call to `play` that the player's queue has taken up, by its number in `asks`: the stream that is
    /// coming answers that call, whether it was begun for it or was already the one asked for. On the player's queue.
    private var streamAsk = 0
    /// The moment of the last picture shown when the recording last stopped coming (see `stopped`). Cleared by
    /// `play`, unless what it asks for is that recording once more. On the player's queue.
    private var stopAt: Double?
    /// The recording now asked for is one that stopped coming, asked for once more from its last picture. On the
    /// player's queue.
    private var afterStop = false
    /// The picture on screen as the server sent it: a step knows it again by its bytes. On the player's queue.
    fileprivate var lastShown: [Data]?
    // Stepping through a recording one picture at a time (see the extension at the end). All on the player's queue.
    /// The pictures held around the one on screen, and the form they are in.
    fileprivate var window: StepWindow<[Data]>?
    fileprivate var stepFormat: CMVideoFormatDescription?
    /// The recording they belong to (its address without moment and speed), and about when it was held.
    fileprivate var stepBase: URL?
    fileprivate var stepFrom = 0.0
    /// The answer now being read, and which one it is: an answer that is no longer the current one is dropped.
    fileprivate var stepStream: ServerStream?
    fileprivate var stepRun = 0
    /// Steps asked for and not yet made: forward counts up, backward down.
    fileprivate var stepsOwed = 0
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
    /// `recorderRequest`: for a recorder's own footage, the number `recorderUnreachable` sends if it cannot be reached.
    /// `usingFallback`: a paired server's recording asked for in its place; if that fails too, it is not asked again.
    /// `showFrom`: for a server's recording, the exact moment (seconds since 1970) the picture is to carry on from:
    /// what the server sends before it is decoded without being shown.
    /// `afterStop`: this is the recording that stopped coming, asked for once more from its last picture (see `stopped`).
    func play(_ url: URL, _ creds: Credentials?, recorderRequest: Int? = nil, usingFallback: Bool = false, showFrom: Double? = nil, afterStop: Bool = false, askKey: (() -> Void)? = nil) {
        lock.lock(); asks += 1; let mine = asks; lock.unlock()
        q.async {
            self.streamAsk = mine
            self.askKey = askKey
            self.showFrom = showFrom
            self.afterStop = afterStop
            if !afterStop { self.stopAt = nil }
            self.recorderRequest = recorderRequest
            self.usingFallback = usingFallback
            // the same stream with a changed login is a new request
            guard url != self.url || creds != self.creds || self.idle else { return }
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
            self.letGo()
            self.endStepping()
            self.lastShown = nil
            self.lock.lock(); self.shownTime = nil; self.shownKeyTime = nil; self.lock.unlock()
            DispatchQueue.main.async { self.live = false; if self.held { self.held = false } }
        }
    }

    /// Holds a recording at the picture on screen: nothing more is asked for, and the picture stays. (With no
    /// picture yet, there is none to keep in view: what is said in its place stays.)
    func hold() {
        q.async {
            self.letGo()
            let has = self.drawn > 0 || self.window != nil
            DispatchQueue.main.async { self.live = false; if self.held != has { self.held = has } }
        }
    }

    /// Whatever is playing is let go; the picture on screen stays. On the player's queue.
    private func letGo() {
        gen += 1
        recorderRequest = nil; usingFallback = false
        client?.stop(); client = nil; url = nil
        #if STORE
        demo?.stop(); demo = nil
        #endif
        server?.stop(); server = nil
        serverAudio?.stop(); serverAudio = nil
        sound.stop(); rSound = nil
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
    private static let connecting = "Connecting…"
    private func say(_ s: String, live: Bool) {
        let host = url?.host ?? ""
        DispatchQueue.main.async {
            // every change of a stream's state is kept in the system log (no logins in it): what a camera answered is
            // otherwise gone the moment the picture comes back
            if self.status != s { LivePlayer.log.notice("\(host, privacy: .public) \(self.recordAs == nil ? "view" : "wall", privacy: .public): \(s, privacy: .public)") }
            if self.status != s { self.status = s }
            if self.live != live { self.live = live }
            // a held picture stays in view while the recording is asked for again, until there is something else to show or say
            if self.held, s != LivePlayer.connecting { self.held = false }
            if live { self.downSince = nil } else if self.downSince == nil { self.downSince = Date().timeIntervalSince1970 }
        }
    }

    private func connect() {
        gen += 1
        let g = gen
        client?.stop(); client = nil
        #if STORE
        demo?.stop(); demo = nil
        #endif
        server?.stop(); server = nil
        serverAudio?.stop(); serverAudio = nil
        format = nil; waitKey = true; keys.reset()
        lock.lock(); drawnCount = 0; shownTime = nil; shownKeyTime = nil; lock.unlock()
        lastShown = nil
        endStepping()
        meter.reset()
        // what the last address served, and what it said about sound, are not carried over to the next
        // (a recording that carries on from a held picture keeps that picture in view until its next one comes)
        let carrying = showFrom != nil
        DispatchQueue.main.async {
            self.kbps = 0
            if !self.served.isEmpty { self.served = "" }; if !self.soundNote.isEmpty { self.soundNote = "" }; if !self.gaveUp.isEmpty { self.gaveUp = "" }
            if self.ended { self.ended = false }; if self.held, !carrying { self.held = false }
        }
        guard let url else { return }
        if url.scheme == "http" || url.scheme == "https" {
            guard !refusedLogin else { return }
            say(LivePlayer.connecting, live: false)
            connectServer(url, g)
            return
        }
        #if STORE
        if url.scheme == "demo" { connectDemo(url, g); return }
        #endif
        let loginKey = LivePlayer.key(url, creds)
        let rest = LivePlayer.holdOff(loginKey)
        if rest > 0 {
            say("The camera refused its login. The password may have been changed.", live: false)
            q.asyncAfter(deadline: .now() + rest) { if g == self.gen { self.connect() } }
            return
        }
        say(LivePlayer.connecting, live: false)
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
            if first || !self.live { self.recorderRequest = nil; self.failures = 0; LivePlayer.clearRefused(loginKey); self.say("Live", live: true); DispatchQueue.main.async { if self.full { self.full = false } } }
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
            self.say(refused ? "The camera refused its login. The password may have been changed." : "No picture: \(LivePlayer.bare(why)). Trying again…", live: false)
            // A refused login is asked again only rarely: cameras count wrong passwords and lock the account, and one
            // try every half hour stays under every count we know of. Anything else is retried, less and less often.
            if !refused, c?.initialConnectionFailed == true, let request = self.recorderRequest {
                DispatchQueue.main.async { [weak self] in self?.recorderUnreachable.send(request) }
            }
            self.failures += 1
            let wait = refused ? LivePlayer.noteRefused(loginKey) : min(3.0 * Double(self.failures), 30)
            self.q.asyncAfter(deadline: .now() + wait) { if g == self.gen { self.connect() } }
        }
        client = c
        c.start()
    }

    #if STORE
    /// A demonstration camera: a clip inside the app, shown and recorded as a real camera's stream is.
    private func connectDemo(_ url: URL, _ g: Int) {
        let c = DemoStream(url: url, queue: q)
        let heard = AudioFormat(kind: .pcmu, rate: 8000, channels: 1)
        c.onParams = { [weak self] codec, sets in
            guard let self, g == self.gen else { return }
            self.format = LivePlayer.describe(codec, sets)
            self.waitKey = true
            if let id = self.recordAs { Recorder.shared.params(id, codec, sets) }
            self.lock.lock(); self.keyCodec = codec; self.keySets = sets; self.keyNals = []; self.lock.unlock()
        }
        c.onAU = { [weak self] nals, key in
            guard let self, g == self.gen, let fmt = self.format else { return }
            self.tally(nals.reduce(0) { $0 + $1.count }, fmt)
            if let id = self.recordAs { Recorder.shared.append(id, nals, key: key) }
            if key { self.lock.lock(); self.keyNals = nals; let sets = self.keySets, codec = self.keyCodec; self.lock.unlock()
                if let id = self.recordAs { Detection.shared.keyframe(id, codec: codec, sets: sets, nals: nals) } }
            self.lock.lock(); self.count += 1; let first = self.count == 1; self.lock.unlock()
            if first || !self.live { self.say("Live", live: true) }
            if self.replaying { return }
            if self.waitKey { if !key { return }; self.waitKey = false }
            guard let sb = LivePlayer.sample(nals, key: key, fmt) else { return }
            let r = self.layer.sampleBufferRenderer
            if r.status == .failed || r.requiresFlushToResumeDecoding { r.flush(); self.waitKey = true; return }
            r.enqueue(sb)
            self.lock.lock(); self.drawnCount += 1; self.lock.unlock()
        }
        c.onSound = { [weak self] d in
            guard let self, g == self.gen else { return }
            if let id = self.recordAs { Recorder.shared.appendAudio(id, heard, d) }
            if self.soundOn, !self.replaying { self.sound.live = true; self.sound.feed(heard, d) }
        }
        c.onClose = { [weak self] why in
            guard let self, g == self.gen else { return }
            self.say("No picture: \(why).", live: false)
        }
        demo = c
        if c.hasSound { audioFormat = heard; DispatchQueue.main.async { if !self.hasSound { self.hasSound = true } } }
        c.start()
    }
    #endif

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
        // `at`: for recorded footage, the moment the picture was recorded
        let show: ([Data], Bool, Double?) -> Void = { [weak self] nals, key, at in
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
            self.lastShown = nals
            self.lock.lock(); self.drawnCount += 1; let firstDrawn = self.drawnCount == 1; if let at { self.shownTime = at; if key { self.shownKeyTime = at } }; self.lock.unlock()
            if firstDrawn { self.serverSound() }
        }
        c.onAU = { show($0, $1, nil) }
        c.onPicture = show
        if url.path.hasPrefix("/play/"), let from = showFrom {
            c.showFrom = from
            // the pictures before the moment wanted: decoded so that the first one shown can be, and not shown
            c.onLeadIn = { [weak self] nals, key, at in
                guard let self, g == self.gen, let fmt = self.format, !self.replaying else { return }
                if key { self.lock.lock(); self.shownKeyTime = at; self.lock.unlock() }
                if self.waitKey { if !key { return }; self.waitKey = false }
                guard let sb = LivePlayer.sample(nals, key: key, fmt, hidden: true) else { return }
                let r = self.layer.sampleBufferRenderer
                if r.status == .failed { r.flush(); self.waitKey = true; return }
                r.enqueue(sb)
            }
        }
        c.onClose = { [weak self, weak c] why in
            guard let self, g == self.gen else { return }
            let refused = c?.loginRefused == true
            // a paired server asked in a recorder's place, that cannot play the recording either, is not asked again and again
            if self.usingFallback, !refused, self.drawn == 0 {
                self.server = nil
                let words = "Your Camdwell server could not play this recording either: \(LivePlayer.bare(why))."
                self.say(words, live: false)
                DispatchQueue.main.async { self.gaveUp = words }
                return
            }
            // A recording that stops coming is asked for once more from its last picture (see `stopped`): it has
            // played to its end only when nothing further comes.
            if !refused, url.path.hasPrefix("/play/") {
                let broke = c?.cutOff == true
                if self.drawn > 0, let at = self.shownAt, at > (self.stopAt ?? -.infinity) + 1 {
                    self.stopAt = at
                    self.server = nil
                    let ask = self.streamAsk
                    // a link known to have failed is said; otherwise the last picture is held in view while it is asked
                    if broke { self.say("No picture: \(LivePlayer.bare(why)). Trying again…", live: false) }
                    DispatchQueue.main.async {
                        if !broke, !self.held { self.held = true }
                        self.lock.lock(); let now = self.asks; self.lock.unlock()
                        if now == ask { self.stopped.send(at) }
                    }
                    return
                }
                // asked once more and nothing further came (the server sent no picture past the last one, or
                // answered that it has none): recorded footage that has run out is not asked for again and again
                if self.drawn > 0 || (self.afterStop && !broke && (c?.status == 200 || c?.status == 404)) {
                    self.server = nil                           // so that the same moment can be asked for again
                    if broke, self.drawn > 0 {
                        // the link failed twice at the same picture: said as what it is, and left there
                        let words = "This recording broke off: \(LivePlayer.bare(why))."
                        self.say(words, live: false)
                        DispatchQueue.main.async { self.gaveUp = words }
                        return
                    }
                    self.say("This recording has played to its end.", live: false)
                    DispatchQueue.main.async { self.ended = true }
                    return
                }
            }
            self.say(refused ? (why == ServerStream.refusedNote ? why : "No picture: \(LivePlayer.bare(why)).") : "No picture: \(LivePlayer.bare(why)). Trying again…", live: false)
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
            // Sound has one speed. Faster or slower footage plays without it, and says so when the speaker is on.
            let rate = PlaybackSpeed.rate(of: url)
            if rate != 1 {
                serverAudio?.stop(); serverAudio = nil
                let words = soundOn ? "Sound plays at 1× only. It is off at \(PlaybackSpeed.label(rate))." : ""
                DispatchQueue.main.async { if self.soundNote != words { self.soundNote = words } }
                return
            }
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
            // (pictures held for stepping through a server's recording belong to what the layer showed before)
            if !self.replaying { self.replaying = true; self.endStepping(); self.layer.sampleBufferRenderer.flush() }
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
    /// `hidden`: the frame is decoded and not shown (the frames a later one depends on, when stepping through a recording).
    static func sample(_ nals: [Data], key: Bool, _ fmt: CMVideoFormatDescription, at pts: CMTime? = nil, hidden: Bool = false) -> CMSampleBuffer? {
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
            if hidden { CFDictionarySetValue(d, Unmanaged.passUnretained(kCMSampleAttachmentKey_DoNotDisplay).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()) }
        }
        return sb
    }
}

// MARK: one picture at a time

/// Stepping through a recording kept by a Camdwell server, one picture forward or back, as on the iPhone.
///
/// A picture can only be decoded after those before it, back to the last complete one. So the pictures around the one
/// on screen are fetched once (the server sends a stretch from the complete picture before the moment asked for) and
/// held; a step decodes what it needs from them without showing it, then shows the one picture. More is fetched only
/// at either end of what is held.
extension LivePlayer {
    /// The recording a `/play/` address is of: the address without the moment and the speed asked for.
    static func stepBase(_ url: URL) -> URL {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        c.queryItems = (c.queryItems ?? []).filter { $0.name != "t" && $0.name != "rate" }
        return c.url ?? url
    }

    /// Shows the picture `by` places from the one on screen (1 the next, -1 the one before) of the recording at `url`
    /// (a server's `/play/` address), which is held at about `time`. Whatever was playing is held first. Steps asked
    /// for while pictures are being fetched are made after, in order.
    func step(_ by: Int, in url: URL, at time: Double) {
        q.async {
            guard url.path.hasPrefix("/play/"), by != 0, !self.replaying else { return }
            // Whatever was playing is held, and so is a recording that had run out.
            if self.server != nil || self.client != nil || self.url != nil {
                self.letGo()
                DispatchQueue.main.async { self.live = false }
            }
            DispatchQueue.main.async { if !self.held { self.held = true } }
            let base = LivePlayer.stepBase(url)
            if self.stepBase != base {
                self.endStepping()
                self.stepBase = base
                // the player's own word for the picture on screen is exact; the caller's is to the nearest moment it knew
                self.stepFrom = self.shownAt ?? time
            }
            self.stepsOwed = max(-12, min(12, self.stepsOwed + by))
            if self.stepStream == nil { self.makeSteps() }
        }
    }

    /// Makes the steps owed from the pictures held, fetching more where they run out. On the player's queue.
    fileprivate func makeSteps() {
        while stepsOwed != 0 {
            let dir = stepsOwed > 0 ? 1 : -1
            guard let w = window else {
                // the first step: the pictures around the one on screen, which is known again by its bytes
                fetch(.around(time: stepFrom), same: lastShown)
                return
            }
            switch w.step(dir) {
            case .decode(let hidden, let show):
                guard put(hidden, show) else { stepsOwed = 0; tellStep(note: "That picture could not be shown."); return }
                stepsOwed -= dir
            case .later(let after): fetch(.later(after: after), same: w.pictures.last?.payload); return
            case .earlier(let before): fetch(.earlier(before: before), same: w.pictures.first?.payload); return
            }
        }
        tellStep(note: "")
    }

    /// Decodes pictures `hidden` of the window without showing them, then shows picture `show`.
    @discardableResult fileprivate func put(_ hidden: Range<Int>, _ show: Int) -> Bool {
        guard let w = window, let fmt = stepFormat, w.pictures.indices.contains(show) else { return false }
        let r = layer.sampleBufferRenderer
        let keyAt = w.pictures[...show].lastIndex { $0.key } ?? 0
        var from = hidden.lowerBound
        // a decoder that failed, or was flushed, starts again from the complete picture
        if r.status == .failed || r.requiresFlushToResumeDecoding { r.flush(); from = keyAt }
        for i in from..<show {
            guard let sb = LivePlayer.sample(w.pictures[i].payload, key: w.pictures[i].key, fmt, hidden: true) else { return false }
            r.enqueue(sb)
        }
        let p = w.pictures[show]
        guard let sb = LivePlayer.sample(p.payload, key: p.key, fmt) else { return false }
        r.enqueue(sb)
        window?.shown(show)
        lastShown = p.payload
        lock.lock(); shownTime = p.time; shownKeyTime = w.pictures[keyAt].time; lock.unlock()
        return true
    }

    /// Asks the server for a stretch of the recording and gathers its pictures as fast as they come. `same`: the
    /// picture the answer is measured from (on screen, or at the end of those held), known again by its bytes.
    fileprivate func fetch(_ want: StepCollector<[Data]>.Want, same: [Data]?) {
        guard let base = stepBase, var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else { stepsOwed = 0; tellStep(note: ""); return }
        // stepping on past what is held asks for more at a time: each answer begins again at the complete picture
        var ahead = 40
        if case .later = want { ahead = 100 }
        var collector = StepCollector<[Data]>(want, same: same.map { held in { $0 == held } }, ahead: ahead)
        parts.queryItems = (parts.queryItems ?? []) + [URLQueryItem(name: "t", value: String(format: "%.3f", collector.ask)),
                                                       URLQueryItem(name: "rate", value: String(Int(PlaybackSpeed.fastest)))]
        guard let url = parts.url else { stepsOwed = 0; tellStep(note: ""); return }
        stepRun += 1
        let run = stepRun
        let c = ServerStream(url: url, queue: q, unpaced: true)
        var fmt: CMVideoFormatDescription?
        var finished = false
        let began = CFAbsoluteTimeGetCurrent()
        var heard = began
        // every callback is on the player's queue
        let finish: (String?) -> Void = { [weak self, weak c] problem in
            guard let self, run == self.stepRun, !finished else { return }
            finished = true
            c?.stop(); self.stepStream = nil
            collector.ended()
            let answer = collector
            collector = StepCollector<[Data]>(want)             // the pictures are not kept by this closure after
            self.took(answer, fmt, problem)
        }
        c.onParams = { codec, sets in fmt = LivePlayer.describe(codec, sets) }
        c.onPicture = { [weak self] nals, key, at in
            guard let self, run == self.stepRun, !finished, let at else { return }
            heard = CFAbsoluteTimeGetCurrent()
            if collector.arrived(StepPicture(time: at, key: key, payload: nals)) { finish(nil) }
        }
        c.onClose = { why in finish(why) }
        stepStream = c
        DispatchQueue.main.async { if !self.stepBusy { self.stepBusy = true } }
        // Given up when nothing has come for a while (a slow link that is still delivering is waited for), or after
        // half a minute whatever comes.
        func watch() {
            q.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, run == self.stepRun, !finished else { return }
                let now = CFAbsoluteTimeGetCurrent()
                if now - heard >= 6 || now - began >= 30 { finish(LivePlayer.stepTooLong) } else { watch() }
            }
        }
        watch()
        c.start()
    }

    /// An answer is in: its pictures join those held, and the steps owed go on.
    fileprivate func took(_ c: StepCollector<[Data]>, _ fmt: CMVideoFormatDescription?, _ problem: String?) {
        let forward = stepsOwed > 0
        var added = 0, first = false
        // The recording stopping here is one thing; an answer that never came, or stopped part way, is another.
        let low = problem?.lowercased() ?? ""
        let ended = problem == nil || low.contains("end of this stretch") || low.contains("recorded") || low.contains("no recording")
        // An answer cut off before it reached the picture it is measured from is not used: what it holds would be
        // joined on in the wrong place, and a step would then skip pictures without saying so.
        let usable = !c.cutShort || ended
        switch usable ? c.want : nil {
        case nil: if case .around = c.want { first = true }
        case .around:
            first = true
            if let fmt, let a = c.anchor, let w = StepWindow(pictures: c.pictures, index: a) { window = w; stepFormat = fmt; added = c.pictures.count }
        case .later:
            if let fmt, let held = stepFormat, CMFormatDescriptionEqual(fmt, otherFormatDescription: held) { added = window?.append(c.fresh) ?? 0 }
        case .earlier:
            if let fmt, let held = stepFormat, CMFormatDescriptionEqual(fmt, otherFormatDescription: held) { added = window?.prepend(c.fresh) ?? 0 }
        }
        #if DEVTOOLS
        print(String(format: "dev: step fetch got=%d added=%d anchor=%@ from=%.3f first=%.3f last=%.3f window=%d index=%d problem=%@", c.pictures.count, added,
                     "\(c.anchor.map(String.init) ?? "-")", stepFrom, c.pictures.first?.time ?? 0, c.pictures.last?.time ?? 0, window?.pictures.count ?? 0, window?.index ?? -1, problem ?? "-")); fflush(stdout)
        #endif
        guard added == 0 else { makeSteps(); return }
        stepsOwed = 0
        if !ended, let problem { tellStep(note: "The picture could not be fetched: \(LivePlayer.bare(problem)).") }
        else if first { tellStep(note: "There is no recording at this moment to step through.") }
        else { tellStep(note: forward ? "This is the last picture of this stretch of the recording." : "This is the first picture of this stretch of the recording.") }
    }

    static let stepTooLong = "the server took too long to answer"

    /// A reason as it goes into a sentence: without the full stop a server ends its own words with.
    static func bare(_ why: String) -> String {
        var w = why.trimmingCharacters(in: .whitespaces)
        while w.hasSuffix(".") { w.removeLast() }
        return w
    }

    /// Says on the main thread where stepping stands: no longer fetching, why not when a step failed, and the moment
    /// of the picture now on screen.
    fileprivate func tellStep(note: String) {
        let t = window?.time
        #if DEVTOOLS
        print(String(format: "dev: step at=%.3f index=%d of %d note=%@", t ?? 0, window?.index ?? -1, window?.pictures.count ?? 0, note)); fflush(stdout)
        #endif
        DispatchQueue.main.async {
            if self.stepBusy { self.stepBusy = false }
            if self.stepNote != note { self.stepNote = note }
            if let t, self.stepTime != t { self.stepTime = t }
        }
    }

    /// The recording plays on, or is let go: the pictures held for stepping are too. On the player's queue.
    fileprivate func endStepping() {
        stepRun += 1
        stepStream?.stop(); stepStream = nil
        let had = window != nil || stepBase != nil
        window = nil; stepFormat = nil; stepBase = nil; stepsOwed = 0
        guard had else { return }
        DispatchQueue.main.async {
            if self.stepBusy { self.stepBusy = false }
            if !self.stepNote.isEmpty { self.stepNote = "" }
            if self.stepTime != nil { self.stepTime = nil }
        }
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
