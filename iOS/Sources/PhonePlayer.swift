import SwiftUI
import Combine
import AVFoundation
import CoreMedia
import QuartzCore
import VideoToolbox
import CamKit

/// Plays one camera stream straight from the camera into a video layer. Reconnects by itself.
/// The phone and tablet app's player: it shows and plays sound, and records nothing.
final class LivePlayer: ObservableObject {
    @Published var live = false
    /// What to tell the user while there is no picture.
    @Published var status = "Connecting…"
    /// Something the user should know about a stream that is playing, in plain words; empty when all is well.
    @Published var trouble = ""
    /// The camera refused this player because it has no room for another viewer; cleared when a picture arrives.
    @Published var full = false
    /// True when the player has stopped asking and waits for the user (a refused or missing login): no spinner then.
    @Published var halted = false
    /// True once the camera has sent sound in a form that can be played.
    @Published var hasSound = false
    /// What to tell the user when a server's sound is not arriving; empty when all is well.
    @Published var soundNote = ""
    /// What a server said about this camera's sound, from its address or asked once the picture is up.
    private var serverSoundKind = ""
    private var serverSoundRate = 8000
    var heard = [Int: Int](), notPlayed = [String: Int]()
    /// For the tests: what the camera or recorder said while the stream was set up.
    var trail: [String] { q.sync { client?.trail ?? [] } }
    let layer = AVSampleBufferDisplayLayer()
    /// Evens out live frames that arrive in clumps. Used on `q` only.
    private var pacer = Pacer()
    /// Switched on by the enlarged view's speaker button (main thread); read on the player's queue.
    var soundOn = false { didSet { if soundOn { LivePlayer.speakers() }; q.async { self.sound.audible = self.soundOn; if !self.soundOn, self.clip == nil, self.pendingClipAudio == nil { self.sound.stop() }; self.serverSound() } } }
    /// Present so the shared camera list can set it; nothing is recorded on a phone.
    var recordAs: String?
    /// When the picture was lost, if it is lost now (main thread only).
    private(set) var downSince: Double?
    /// Live pictures put on screen since this player last connected.
    var drawn: Int { lock.lock(); defer { lock.unlock() }; return drawnCount }

    private let sound = SoundPlayer()
    /// The camera whose own sound-enhancer amounts apply to what this player plays.
    var enhanceFor: String? { get { sound.camera } set { sound.camera = newValue } }
    private var audioFormat: AudioFormat?
    private let q = DispatchQueue(label: "player", qos: .userInteractive)
    private var client: RTSPClient?
    /// The same camera reached through a Camdwell server's web address, when that is how it is watched.
    private var server: ServerStream?
    private var serverAudio: ServerSound?
    private var pendingClipAudio: Int?

    /// A marked clip begins at a keyframe. Ask for recorded sound with the
    /// first picture so muted clips do not restart sound at an earlier time.
    func prepareClipAudio(_ request: Int, active: Bool) {
        q.async {
            guard active || self.pendingClipAudio == request else { return }
            self.pendingClipAudio = active ? request : nil
            self.serverSound()
        }
    }
    private var demo: DemoStream?
    private var format: CMVideoFormatDescription?
    private var waitKey = true
    private var gen = 0
    // Only recorded RTSP requests carry an identifier. The view owns route
    // selection and validates the identifier again on the main thread.
    let recorderUnreachable = PassthroughSubject<Int, Never>()
    private var recorderRequest: Int?
    private var usingFallback = false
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
    /// A recording stopped coming and is being asked for once more: its last picture stays in view, with nothing said
    /// over it, until the next picture comes or anything but "Connecting…" is said.
    @Published var keeping = false
    private var url: URL?
    private var creds: Credentials?
    private let lock = NSLock()
    private var drawnCount = 0
    private var failures = 0
    private var keys = KeyWatch()
    /// Asks this stream's recorder to send a complete picture now; nil for a stream that has nobody to ask.
    private var askKey: (() -> Void)?

    init() {
        // the layer keeps the host clock's time, so a frame stamped with a moment on that clock is shown then
        var tb: CMTimebase?
        if CMTimebaseCreateWithSourceClock(allocator: nil, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &tb) == noErr, let tb {
            CMTimebaseSetTime(tb, time: CMClockGetTime(CMClockGetHostTimeClock()))
            CMTimebaseSetRate(tb, rate: 1)
            layer.controlTimebase = tb
        }
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = UIColor.black.cgColor
    }

    /// Sound should play even with the ring switch set to silent: the user pressed a speaker button to hear a camera.
    private static func speakers() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
    }


    /// How much video is arriving (kilobits a second, measured two seconds at a time) and the size of its picture.
    @Published var kbps = 0
    @Published var picture = ""
    private var meter = RateMeter()

    /// Called on the player's queue for every picture that arrives.
    private func tally(_ bytes: Int, _ fmt: CMVideoFormatDescription) {
        lastPicture = CACurrentMediaTime()
        guard let k = meter.add(bytes) else { return }
        let d = CMVideoFormatDescriptionGetDimensions(fmt), size = d.width > 0 ? "\(d.width)×\(d.height)" : ""
        DispatchQueue.main.async { if self.kbps != k { self.kbps = k }; if self.picture != size { self.picture = size } }
    }
    /// True when recorded footage from a server played to its end.
    @Published var ended = false
    /// Which stream a Camdwell server says it is sending: "hd", "sd", or nothing when it did not say.
    @Published var served = ""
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

    /// False for a wall tile: its sound is never played, so it is not asked of the camera (which saves data).
    var listens = true
    /// Set when the camera or server refused the login: nothing more is asked until the login changes or the user
    /// asks, because a device counts wrong passwords and locks the account. (Player's queue.)
    private var refusedLogin = false
    /// Logins that were refused, remembered across players: a wall tile gets a new player each time it scrolls back
    /// into view, and that must not offer the same wrong password again.
    private static var refusedKeys = Set<String>()
    private static let refusedLock = NSLock()
    private static func key(_ url: URL, _ c: Credentials?) -> String { "\(url.host ?? "")|\(url.port ?? 0)|\(c?.user ?? "")|\(c?.password.hashValue ?? 0)" }
    private static func refused(_ k: String) -> Bool { refusedLock.lock(); defer { refusedLock.unlock() }; return refusedKeys.contains(k) }
    private static func setRefused(_ k: String, _ on: Bool) { refusedLock.lock(); if on { refusedKeys.insert(k) } else { refusedKeys.remove(k) }; refusedLock.unlock() }
    /// When the last picture arrived (player's queue).
    private var lastPicture = 0.0

    /// `askKey`: for a camera on a recorder that can be asked for a complete picture (see `KeyWatch`).
    /// `showFrom`: for a server's recording, the exact moment (seconds since 1970) the picture is to carry on from:
    /// what the server sends before it is decoded without being shown.
    /// `afterStop`: this is the recording that stopped coming, asked for once more from its last picture (see `stopped`).
    func play(_ url: URL, _ creds: Credentials?, recorderRequest: Int? = nil, usingFallback: Bool = false, showFrom: Double? = nil, afterStop: Bool = false, askKey: (() -> Void)? = nil) {
        lock.lock(); asks += 1; let mine = asks; lock.unlock()
        q.async {
            self.streamAsk = mine
            self.showFrom = showFrom
            self.afterStop = afterStop
            if !afterStop { self.stopAt = nil }
            self.askKey = askKey
            self.recorderRequest = recorderRequest
            self.usingFallback = usingFallback
            // the same stream with a changed login is a new request: that is how Change Login takes effect
            let same = url == self.url && creds == self.creds
            // a login that was refused is not offered again by itself: only a changed one, or Try Again
            if same, self.refusedLogin { return }
            guard !same || (self.client == nil && self.server == nil && self.demo == nil) else { return }
            self.url = url; self.creds = creds; self.refusedLogin = false
            // a direct camera that has already refused this very login is not asked again by another tile
            if url.scheme == "rtsp", LivePlayer.refused(LivePlayer.key(url, creds)) {
                self.refusedLogin = true
                self.gen += 1                                   // whatever this player was showing is let go
                self.client?.stop(); self.client = nil; self.server?.stop(); self.server = nil; self.demo?.stop(); self.demo = nil
                self.say("The camera refused its login. The password may have been changed.", live: false, halted: true)
                return
            }
            self.connect()
        }
    }

    /// The user asked for another try (Try Again, or a login saved afresh): one attempt, also after a refusal.
    func retry() {
        q.async {
            guard let u = self.url else { return }
            LivePlayer.setRefused(LivePlayer.key(u, self.creds), false)
            self.refusedLogin = false; self.failures = 0; self.connect()
        }
    }

    /// The same, if what is playing comes from this server (its password has just been accepted).
    func retry(server base: String) {
        q.async { if let u = self.url, u.scheme != "rtsp", ServerLink.base(of: u) == base { self.refusedLogin = false; self.failures = 0; self.connect() } }
    }

    /// `keepPicture`: the last pictures stay, so that a paused recording can still be saved as a snapshot.
    func stop(keepPicture: Bool) {
        q.async {
            self.gen += 1
            self.recorderRequest = nil
            self.usingFallback = false
            self.client?.stop(); self.client = nil; self.url = nil
            self.server?.stop(); self.server = nil
            self.demo?.stop(); self.demo = nil
            self.serverAudio?.stop(); self.serverAudio = nil
            if self.clip != nil { self.endClip(nil) }
            self.endStepping()
            if !keepPicture { self.gop = []; self.gopFormat = nil; self.lock.lock(); self.shownTime = nil; self.shownKeyTime = nil; self.lock.unlock() }
            self.sound.stop()
            DispatchQueue.main.async { self.live = false; if self.keeping { self.keeping = false } }
        }
    }

    func stop() { stop(keepPicture: false) }

    /// Gives up this player's place at the camera without forgetting what it plays: a camera with room for few viewers
    /// can then serve the large view of the same camera. `resume` takes the place back.
    func yield() {
        q.async {
            self.gen += 1
            self.client?.stop(); self.client = nil
            self.sound.stop()
            DispatchQueue.main.async { self.live = false }
        }
    }
    func resume() {
        q.async { if self.client == nil, self.server == nil, self.demo == nil, self.url != nil { self.failures = 0; self.connect() } }
    }

    /// Lets go of the camera while the app is not in front and nobody can see this picture, without forgetting what
    /// it plays: `wake` connects again. A video being saved ends here and is kept.
    func rest() {
        q.async {
            // pictures being fetched for a step are let go; the pictures already held stay
            if self.stepStream != nil { self.stepRun += 1; self.stepStream?.stop(); self.stepStream = nil; self.stepsOwed = 0; self.tellStep(note: "") }
            guard self.url != nil, !self.asleep else { return }
            self.asleep = true
            self.gen += 1
            self.client?.stop(); self.client = nil
            self.server?.stop(); self.server = nil
            self.demo?.stop(); self.demo = nil
            self.serverAudio?.stop(); self.serverAudio = nil
            if self.clip != nil { self.endClip(nil) }
            self.sound.stop()
            DispatchQueue.main.async { self.live = false }
        }
    }
    /// Set by `rest` until the next connection (player's queue).
    private var asleep = false

    /// Connects again at once (the app came back to the front: its connections were cut while it was away).
    /// A picture that is still arriving is left alone (the app was only covered for a moment), and so is a refused login.
    func wake() {
        q.async {
            // a recording held at a stepped picture: the system may have dropped it from the screen while the app was away
            if self.url == nil, let w = self.window { _ = self.put(w.index..<w.index, w.index, fromKey: true) }
            guard let u = self.url, self.asleep || CACurrentMediaTime() - self.lastPicture > 3 else { return }
            // a refusal stands until the login is seen to work elsewhere (Try Again in the large view, a changed login)
            if self.refusedLogin {
                guard u.scheme == "rtsp", !LivePlayer.refused(LivePlayer.key(u, self.creds)) else { return }
                self.refusedLogin = false
            }
            self.failures = 0; self.connect()
        }
    }

    /// Says why there will be no picture until the user does something about it.
    func halt(_ why: String) { DispatchQueue.main.async { self.status = why; self.halted = true; self.live = false } }

    /// A camera's own words for a failure, put the way a person would say it.
    static func plain(_ why: String) -> String {
        let w = why.lowercased()
        if w.contains("no h.264/h.265") || w.contains("video track") { return "this camera sends a kind of video Camdwell cannot show" }
        if w.contains("as many viewers") { return bare(why) }
        if w.contains("timed out") || w.contains("no answer") { return "the camera did not answer" }
        if w.contains("refused") && w.contains("connection") { return "the camera is not accepting connections" }
        return bare(why)
    }

    /// Words without the full stop they came with: the sentence they are put into ends with its own.
    static func bare(_ why: String) -> String {
        var w = why.trimmingCharacters(in: .whitespaces)
        while w.hasSuffix(".") { w.removeLast() }
        return w
    }

    private func say(_ s: String, live: Bool, halted: Bool = false) {
        DispatchQueue.main.async {
            if self.halted != halted { self.halted = halted }
            if self.status != s { self.status = s }
            if self.keeping, s != "Connecting…" { self.keeping = false }
            if self.live != live { self.live = live }
            if live { self.downSince = nil } else if self.downSince == nil { self.downSince = Date().timeIntervalSince1970 }
        }
    }

    private func connect() {
        gen += 1
        asleep = false
        let g = gen
        client?.stop(); client = nil
        server?.stop(); server = nil
        serverAudio?.stop(); serverAudio = nil
        demo?.stop(); demo = nil
        audioFormat = nil
        serverSoundKind = ""
        format = nil; waitKey = true; keys.reset()
        lock.lock(); drawnCount = 0; shownTime = nil; shownKeyTime = nil; lock.unlock()
        endStepping()
        meter.reset()
        // (a recording that carries on from an exact moment keeps its picture in view until its next one comes)
        let carrying = showFrom != nil
        DispatchQueue.main.async {
            self.kbps = 0; self.served = ""
            if self.ended { self.ended = false }; if self.keeping, !carrying { self.keeping = false }
        }
        guard let url else { return }
        say("Connecting…", live: false)
        if url.scheme?.hasPrefix("http") == true { connectServer(url, g); return }
        if url.scheme == "demo" { connectDemo(url, g); return }
        // what the last stream sent says nothing about this one: the speaker button comes back when this one has sound
        DispatchQueue.main.async { if self.hasSound { self.hasSound = false }; if !self.soundNote.isEmpty { self.soundNote = "" } }
        // a recorder playing its footage back is not live (see RecorderPlayback for the two forms its address takes)
        let u = url.absoluteString.lowercased()
        sound.live = !(u.contains("starttime=") || u.contains("/replay"))
        let c = RTSPClient(url: url, credentials: creds, queue: q)
        c.wantAudio = listens
        c.onParams = { [weak self] codec, sets in
            guard let self, g == self.gen else { return }
            self.format = LivePlayer.describe(codec, sets)
            self.waitKey = true
        }
        c.onAudioFormat = { [weak self] f in
            guard let self, g == self.gen else { return }
            self.audioFormat = f
            DispatchQueue.main.async { if !self.hasSound { self.hasSound = true } }
        }
        let began = Date()
        c.onAudio = { [weak self] d, _ in
            SoundPlayer.arrived += 1
            guard let self else { return }
            // for the tests: this player's own sound, second by second, and why any of it was not played
            self.heard[Int(Date().timeIntervalSince(began)), default: 0] += 1
            if g != self.gen { self.notPlayed["old connection", default: 0] += 1 }
            else if self.audioFormat == nil { self.notPlayed["no format", default: 0] += 1 }
            else if !(self.soundOn || self.clip != nil) { self.notPlayed["speaker off", default: 0] += 1 }
            guard g == self.gen, let f = self.audioFormat, self.soundOn || self.clip != nil else { SoundPlayer.unwanted += 1; return }
            self.sound.feed(f, d)
        }
        self.pacer.reset()
        c.onFrame = { [weak self] nals, key, ts in
            guard let self, g == self.gen else { return }
            // A recorder that sends a full picture only every twelve seconds leaves a viewer who joins in the middle, or
            // whose picture broke, with nothing to show until the next: it is asked to send one now. This comes before
            // anything that needs the picture's settings: a relay may pass those on only with a full picture, so a
            // viewer who joins in the middle has none yet, and that is the very viewer who must ask.
            if self.keys.arrived(key: key, waiting: self.waitKey, now: CACurrentMediaTime()), let a = self.askKey { a() }
            guard let fmt = self.format else { return }
            self.tally(nals.reduce(0) { $0 + $1.count }, fmt)
            if key, self.keys.gap > 0 {
                let t = KeyWatch.note(gap: self.keys.gap, waited: self.keys.waited, sentence: true)
                DispatchQueue.main.async { if self.trouble != t { self.trouble = t } }
            }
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
            self.keep(nals, key, fmt)
            self.lock.lock(); self.drawnCount += 1; let first = self.drawnCount == 1; self.lock.unlock()
            if first {
                self.recorderRequest = nil
                self.failures = 0; self.say("Live", live: true)
                DispatchQueue.main.async { if self.full { self.full = false } }
                if let u = self.url { LivePlayer.setRefused(LivePlayer.key(u, self.creds), false) }     // this login works
            }
        }
        c.onClose = { [weak self, weak c] why in
            guard let self, g == self.gen else { return }
            let refused = c?.loginRefused == true, noRoom = c?.refusedViewer == true
            DispatchQueue.main.async { if self.full != noRoom { self.full = noRoom } }
            self.say(refused ? "The camera refused its login. The password may have been changed." : "No picture: \(LivePlayer.plain(why)). Trying again…", live: false, halted: refused)
            // a refused login is not tried again by itself (cameras count wrong passwords and lock the account);
            // anything else is retried, less and less often
            if refused { self.refusedLogin = true; if let u = self.url { LivePlayer.setRefused(LivePlayer.key(u, self.creds), true) }; return }
            if c?.initialConnectionFailed == true, let request = self.recorderRequest {
                DispatchQueue.main.async { [weak self] in self?.recorderUnreachable.send(request) }
            }
            self.failures += 1
            let wait = min(3.0 * Double(self.failures), 30)
            self.q.asyncAfter(deadline: .now() + wait) { if g == self.gen { self.connect() } }
        }
        client = c
        c.start()
    }

    /// A demonstration camera: a clip inside the app.
    private func connectDemo(_ url: URL, _ g: Int) {
        let c = DemoStream(url: url, queue: q)
        c.onParams = { [weak self] codec, sets in
            guard let self, g == self.gen else { return }
            self.format = LivePlayer.describe(codec, sets)
            self.waitKey = true
        }
        c.onAU = { [weak self] nals, key in
            guard let self, g == self.gen, let fmt = self.format else { return }
            self.tally(nals.reduce(0) { $0 + $1.count }, fmt)
            // Keep recording independent of display pressure. A suspended renderer can
            // otherwise retain a fresh compressed sample on every timer tick indefinitely.
            self.keep(nals, key, fmt)
            let r = self.layer.sampleBufferRenderer
            if r.status == .failed || r.requiresFlushToResumeDecoding {
                r.flush()
                self.waitKey = true
            }
            guard !self.waitKey || key else { return }
            guard r.isReadyForMoreMediaData else {
                // Once a reference frame is skipped, resume only on an independent picture.
                self.waitKey = true
                return
            }
            guard let sb = LivePlayer.sample(nals, key: key, fmt) else { self.waitKey = true; return }
            self.waitKey = false
            r.enqueue(sb)
            self.lock.lock(); self.drawnCount += 1; let first = self.drawnCount == 1; self.lock.unlock()
            if first { self.say("Live", live: true) }
        }
        c.onClose = { [weak self] why in
            guard let self, g == self.gen else { return }
            self.say("No picture: \(why).", live: false)
        }
        demo = c
        let heard = c.hasSound, f = AudioFormat(kind: .pcmu, rate: 8000, channels: 1)
        audioFormat = heard ? f : nil
        sound.live = true
        c.onSound = { [weak self] d in
            guard let self, g == self.gen, self.soundOn || self.clip != nil else { return }
            self.sound.feed(f, d)
        }
        DispatchQueue.main.async { if self.hasSound != heard { self.hasSound = heard }; if !self.soundNote.isEmpty { self.soundNote = "" } }
        c.start()
    }

    /// The picture comes from a Camdwell server over its web address.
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
        }
        // `at`: for recorded footage, the moment the picture was recorded
        let show: ([Data], Bool, Double?) -> Void = { [weak self] nals, key, at in
            guard let self, g == self.gen, let fmt = self.format else { return }
            self.tally(nals.reduce(0) { $0 + $1.count }, fmt)
            if self.waitKey { if !key { return }; self.waitKey = false }
            guard let sb = LivePlayer.sample(nals, key: key, fmt) else { return }
            let r = self.layer.sampleBufferRenderer
            if r.status == .failed { r.flush(); self.waitKey = true; return }
            r.enqueue(sb)
            self.keep(nals, key, fmt)
            self.lock.lock(); self.drawnCount += 1; let first = self.drawnCount == 1; if let at { self.shownTime = at; if key { self.shownKeyTime = at } }; self.lock.unlock()
            if first { self.failures = 0; self.say("Live", live: true); self.serverSound() }
        }
        c.onAU = { show($0, $1, nil) }
        c.onPicture = show
        if url.path.hasPrefix("/play/"), let from = showFrom {
            c.showFrom = from
            // the pictures before the moment wanted: decoded so that the first one shown can be, and not shown
            c.onLeadIn = { [weak self] nals, key, at in
                guard let self, g == self.gen, let fmt = self.format else { return }
                if key { self.lock.lock(); self.shownKeyTime = at; self.lock.unlock() }
                if self.waitKey { if !key { return }; self.waitKey = false }
                guard let sb = LivePlayer.sample(nals, key: key, fmt, hidden: true) else { return }
                let r = self.layer.sampleBufferRenderer
                if r.status == .failed { r.flush(); self.waitKey = true; return }
                r.enqueue(sb)
                self.keep(nals, key, fmt)
            }
        }
        c.onClose = { [weak self, weak c] why in
            guard let self, g == self.gen else { return }
            let refused = c?.loginRefused == true
            if self.usingFallback, !refused, self.drawn == 0 {
                self.server = nil
                self.say("Remote playback unavailable. \(LivePlayer.plain(why)).", live: false, halted: true)
                return
            }
            // A recording that stops coming is asked for once more from its last picture (see `stopped`): it has
            // played to its end only when nothing further comes.
            if !refused, url.path.hasPrefix("/play/") {
                let broke = c?.cutOff == true
                // (not while a video is being saved from it: that ends with the stream, as it always did)
                if self.drawn > 0, self.clip == nil, let at = self.shownAt, at > (self.stopAt ?? -.infinity) + 1 {
                    self.stopAt = at
                    self.server = nil
                    let ask = self.streamAsk
                    // a link known to have failed is said; otherwise the last picture stays in view while it is asked
                    if broke { self.say("No picture: \(LivePlayer.plain(why)). Trying again…", live: false) }
                    DispatchQueue.main.async {
                        if !broke, !self.keeping { self.keeping = true }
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
                        // the link failed and it is not asked for again (it failed twice at the same picture, or a
                        // video was being saved): said as what it is, and left there
                        self.say("This recording broke off: \(LivePlayer.plain(why)).", live: false, halted: true)
                        return
                    }
                    self.say("This recording has played to its end.", live: false)
                    DispatchQueue.main.async { self.ended = true }
                    return
                }
            }
            self.say(refused && why == ServerStream.refusedNote ? why : "No picture: \(LivePlayer.plain(why))." + (refused ? "" : " Trying again…"), live: false, halted: refused)
            // a refused sign-in is not tried again by itself: a server shuts everyone out after a few wrong passwords
            if refused { self.refusedLogin = true; if let u = self.url { LivePlayer.setRefused(LivePlayer.key(u, self.creds), true) }; return }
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
            if soundOn || clip != nil || pendingClipAudio != nil, drawn > 0 {
                if serverAudio == nil, let t = server.startTime ?? URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "t" })?.value.flatMap({ Double($0) }),
                   let a = ServerSound(play: url, from: t, into: sound) {
                    a.onNote = { [weak self] note in DispatchQueue.main.async { self?.soundNote = note } }
                    serverAudio = a; a.start()
                }
            } else { serverAudio?.stop(); serverAudio = nil }
            return
        }
        guard url.path.hasPrefix("/live/") else { return }
        if soundOn || clip != nil, !serverSoundKind.isEmpty, drawn > 0 {
            if serverAudio == nil, let a = ServerSound(live: url, kind: serverSoundKind, rate: serverSoundRate, into: sound) {
                a.onNote = { [weak self] note in DispatchQueue.main.async { self?.soundNote = note } }
                serverAudio = a; a.start()
            }
        } else {
            serverAudio?.stop(); serverAudio = nil
            DispatchQueue.main.async { if !self.soundNote.isEmpty { self.soundNote = "" } }
        }
    }

    // MARK: snapshots and video clips

    /// Every picture since the last complete one, as the camera sent them: enough to rebuild what is on screen now.
    fileprivate var gop = [([Data], Bool)]()
    fileprivate var gopFormat: CMVideoFormatDescription?
    /// The exact moment a server's recording is to carry on from (see `play`). On the player's queue.
    private var showFrom: Double?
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
    private var clip: ClipWriter?
    private var clipSaid = 0.0
    /// How long the video now being saved is, in seconds; nil when none is being saved.
    @Published var clipSeconds: Double?

    /// Called on the player's queue for every picture put on screen.
    private func keep(_ nals: [Data], _ key: Bool, _ fmt: CMVideoFormatDescription) {
        if key || gopFormat !== fmt { gop.removeAll(keepingCapacity: true); gopFormat = fmt }
        if (key || !gop.isEmpty), gop.count < 900 { gop.append((nals, key)) }
        guard let c = clip else { return }
        if !c.add(nals, key, fmt) { endClip(nil); return }
        if c.seconds - clipSaid >= 0.5 { clipSaid = c.seconds; let t = c.seconds; DispatchQueue.main.async { if self.clipSeconds != nil { self.clipSeconds = t } } }
    }

    /// The picture on screen now, as an image. Answers on the main thread; nil when there is no picture.
    func snapshot(_ done: @escaping (UIImage?) -> Void) {
        q.async {
            let frames = self.gop
            guard let fmt = self.gopFormat, !frames.isEmpty else { DispatchQueue.main.async { done(nil) }; return }
            var session: VTDecompressionSession?
            let attrs: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA]
            guard VTDecompressionSessionCreate(allocator: nil, formatDescription: fmt, decoderSpecification: nil, imageBufferAttributes: attrs as CFDictionary,
                                               outputCallback: nil, decompressionSessionOut: &session) == noErr, let s = session else { DispatchQueue.main.async { done(nil) }; return }
            var last: CVPixelBuffer?
            // every picture from the last complete one is decoded in turn: the newest depends on those before it
            for (nals, key) in frames {
                guard let sb = LivePlayer.sample(nals, key: key, fmt, at: .zero) else { continue }
                VTDecompressionSessionDecodeFrame(s, sampleBuffer: sb, flags: [], infoFlagsOut: nil) { status, _, buf, _, _ in if status == noErr, let buf { last = buf } }
            }
            VTDecompressionSessionWaitForAsynchronousFrames(s)
            VTDecompressionSessionInvalidate(s)
            var cg: CGImage?
            if let last { VTCreateCGImageFromCVPixelBuffer(last, options: nil, imageOut: &cg) }
            let image = cg.map { UIImage(cgImage: FMP4.unsqueezed($0)) }
            DispatchQueue.main.async { done(image) }
        }
    }

    /// Starts saving what is shown, from the next complete picture, exactly as the camera sent it (no re-encoding).
    func startClip() {
        q.async {
            // Recordings carry sound at a separate endpoint, without the live
            // stream's codec hint. The writer must reserve its input up front.
            let has = ClipAudio.needsTrack(directAudio: self.audioFormat != nil,
                                           liveAudio: !self.serverSoundKind.isEmpty,
                                           serverPath: self.server == nil ? nil : self.url?.path)
            guard self.clip == nil, let fmt = self.gopFormat ?? self.format, let c = ClipWriter(format: fmt, sound: has) else { return }
            self.clip = c; self.clipSaid = 0
            if has {
                self.sound.audible = self.soundOn
                self.sound.tap = { [weak self, weak c] buf in
                    guard let self, let c else { return }
                    self.q.async { if self.clip === c { c.addAudio(buf) } }
                }
                #if DEVTOOLS
                DevTest.say("clip audio enabled speaker=\(self.soundOn) fallback=\(self.usingFallback)")
                #endif
                self.serverSound()
            }
            DispatchQueue.main.async { self.clipSeconds = 0 }
        }
    }

    /// Stops and hands over the finished file (nil when nothing was saved). Answers on the main thread.
    func stopClip(_ done: @escaping (URL?) -> Void) { q.async { self.endClip(done) } }

    private func endClip(_ done: ((URL?) -> Void)?) {
        let c = clip; clip = nil
        sound.tap = nil; sound.audible = soundOn
        if !soundOn { sound.stop() }
        serverSound()
        DispatchQueue.main.async { self.clipSeconds = nil }
        guard let c else { DispatchQueue.main.async { done?(nil) }; return }
        c.finish { url in DispatchQueue.main.async { if let done { done(url) } else if let told = LivePlayer.interrupted { told(url) }
            // nobody is there to be told (the view was closed or moved to another camera): the video is still kept
            else if let url { PhotoShelf.save(video: url) { _ in } } } }
    }
    /// Told when a video being saved ended by itself (the picture's format changed, the ten-minute limit, the view closed).
    static var interrupted: ((URL?) -> Void)?
    /// Which capture row set `interrupted` (see `CaptureRow`).
    static var interruptedFor: UUID?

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
    /// With `at`, the frame carries that moment (for writing a video file) and is not marked to be shown at once.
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

/// Stepping through a recording kept by a Camdwell server, one picture forward or back.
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
            guard url.path.hasPrefix("/play/"), by != 0 else { return }
            // Whatever was playing is held, and so is a recording that had run out: with its address still kept, coming
            // back from the background would play it again over the picture stepped to.
            if self.server != nil || self.client != nil || self.demo != nil || self.url != nil {
                self.gen += 1
                self.client?.stop(); self.client = nil; self.server?.stop(); self.server = nil; self.demo?.stop(); self.demo = nil
                self.serverAudio?.stop(); self.serverAudio = nil
                if self.clip != nil { self.endClip(nil) }
                self.sound.stop(); self.url = nil
                DispatchQueue.main.async { self.live = false }
            }
            let base = LivePlayer.stepBase(url)
            if self.stepBase != base {
                self.endStepping()
                self.stepBase = base
                // the player's own word for the picture on screen is exact; the caller's is to the nearest moment it knew
                self.stepFrom = self.shownAt ?? time
            }
            #if DEVTOOLS
            DevTest.say(String(format: "step ask: by=%d owed=%d fetching=%@ window=%@ shownAt=%.3f given=%.3f", by, self.stepsOwed, "\(self.stepStream != nil)", "\(self.window != nil)", self.shownAt ?? 0, time))
            #endif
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
                fetch(.around(time: stepFrom), same: gop.last?.0)
                return
            }
            switch w.step(dir) {
            case .decode(let hidden, let show):
                #if DEVTOOLS
                DevTest.say(String(format: "step put: hidden=%d..<%d show=%d of %d at=%.3f owed=%d", hidden.lowerBound, hidden.upperBound, show, w.pictures.count, w.pictures[show].time, stepsOwed))
                #endif
                guard put(hidden, show, fromKey: false) else { stepsOwed = 0; tellStep(note: "That picture could not be shown."); return }
                stepsOwed -= dir
            case .later(let after): fetch(.later(after: after), same: w.pictures.last?.payload); return
            case .earlier(let before): fetch(.earlier(before: before), same: w.pictures.first?.payload); return
            }
        }
        tellStep(note: "")
    }

    /// Decodes pictures `hidden` of the window without showing them, then shows picture `show`. `fromKey`: whatever
    /// the decoder held is not trusted, and everything since the complete picture is decoded again.
    @discardableResult fileprivate func put(_ hidden: Range<Int>, _ show: Int, fromKey: Bool) -> Bool {
        guard let w = window, let fmt = stepFormat, w.pictures.indices.contains(show) else { return false }
        let r = layer.sampleBufferRenderer
        let keyAt = w.pictures[...show].lastIndex { $0.key } ?? 0
        var from = hidden.lowerBound
        // a decoder the system took away (the app was in the background) starts again from the complete picture
        if fromKey || r.status == .failed || r.requiresFlushToResumeDecoding { r.flush(); from = keyAt }
        for i in from..<show {
            guard let sb = LivePlayer.sample(w.pictures[i].payload, key: w.pictures[i].key, fmt, hidden: true) else { return false }
            r.enqueue(sb)
        }
        let p = w.pictures[show]
        guard let sb = LivePlayer.sample(p.payload, key: p.key, fmt) else { return false }
        r.enqueue(sb)
        window?.shown(show)
        // a snapshot is of the picture on screen: the pictures it is decoded from are those up to it
        gop = w.pictures[keyAt...show].map { ($0.payload, $0.key) }; gopFormat = fmt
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
        DevTest.say(String(format: "step fetch: %@ got=%d added=%d anchor=%@ from=%.3f first=%.3f last=%.3f window=%d index=%d problem=%@", "\(c.want)".prefix(8).description, c.pictures.count, added,
                           "\(c.anchor.map(String.init) ?? "-")", stepFrom, c.pictures.first?.time ?? 0, c.pictures.last?.time ?? 0, window?.pictures.count ?? 0, window?.index ?? -1, problem ?? "-"))
        #endif
        guard added == 0 else { makeSteps(); return }
        stepsOwed = 0
        if !ended, let problem { tellStep(note: "The picture could not be fetched: \(LivePlayer.plain(problem)).") }
        else if first { tellStep(note: "There is no recording at this moment to step through.") }
        else { tellStep(note: forward ? "This is the last picture of this stretch of the recording." : "This is the first picture of this stretch of the recording.") }
    }

    static let stepTooLong = "the server took too long to answer"

    /// Says on the main thread where stepping stands: no longer fetching, why not when a step failed, and the moment
    /// of the picture now on screen.
    fileprivate func tellStep(note: String) {
        let t = window?.time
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

/// The players now running, one per camera tile on screen.
enum Players {
    static var wall = [UUID: LivePlayer]()
    static var enlarged: (() -> LivePlayer?)?
    /// The camera the large view shows, while one is open.
    static var enlargedCamera: UUID?
}

/// Movement detection belongs to the editions that record; the shared camera list tells it when a camera goes.
final class Detection {
    static let shared = Detection()
    func forget(camera: String) {}
}

final class VideoHostView: UIView {
    private(set) var video: AVSampleBufferDisplayLayer
    /// A tile kept on screen can be handed a new player (the old one was let go while the camera was shown large).
    func show(_ v: AVSampleBufferDisplayLayer) {
        if v !== video { if video.superlayer === layer { video.removeFromSuperlayer() }; video = v }
        attach()
    }
    init(_ v: AVSampleBufferDisplayLayer) {
        video = v
        super.init(frame: .zero)
        backgroundColor = .black
        // the layer is taken once this view is on screen (see `didMoveToWindow`), not when it is made
    }
    required init?(coder: NSCoder) { fatalError() }
    /// A video layer can sit in one place at a time: the enlarged view borrows a tile's layer, and the tile takes it back.
    /// Only a view on screen may take it. Turning the phone rebuilds both the enlarged view and the wall behind it
    /// (which is not on screen while the enlarged view covers it); if either of those took the layer, the picture on
    /// screen went black while its sound played on.
    func attach() {
        guard window != nil else { return }
        if video.superlayer !== layer { layer.addSublayer(video); setNeedsLayout() }
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        attach()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        video.frame = bounds
        CATransaction.commit()
    }
}

struct StreamView: UIViewRepresentable {
    let player: LivePlayer
    /// Changes when a borrowed layer may have come back (see `VideoHostView.attach`).
    var tick = 0
    func makeUIView(context: Context) -> VideoHostView { VideoHostView(player.layer) }
    func updateUIView(_ v: VideoHostView, context: Context) { v.show(player.layer) }
}
