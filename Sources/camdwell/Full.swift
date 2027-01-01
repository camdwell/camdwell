import Foundation
import CamKit

/// What is kept of one camera's full-quality recording, where that differs from the standard.
struct FullRule: Codable, Equatable {
    var days: Double?
    var gb: Double?
}

/// One camera's full-quality stream, connected for the sole purpose of being recorded. It is a second connection
/// to the camera beside the small stream the wall shows; what arrives goes straight to the vault, untouched.
final class FullFeed {
    let cam: Camera
    private let vault: Vault
    private let q: DispatchQueue
    private var jpegInput: MotionJPEGInput?
    private var client: RTSPClient?
    private var gen = 0
    private var failures = 0
    private var stopped = false
    private var waiting = false
    private var connectedAt = 0.0
    private var watchdog: DispatchSourceTimer?
    private let lock = NSLock()
    private var lastDataAt = 0.0
    private var slowest = 0.0                      // the longest recent wait between pictures (the camera's queue only)
    private var codec = RTSPClient.Codec.h264
    private var sets = [Data]()
    private var keyNals = [Data]()
    private var keyAt = 0.0
    /// The newest complete full-quality picture, for a still of the moment; nil when none has come in half a minute.
    var lastKeyframe: (codec: RTSPClient.Codec, sets: [Data], nals: [Data])? {
        lock.lock(); defer { lock.unlock() }
        let now = Date().timeIntervalSince1970
        return keyNals.isEmpty || sets.isEmpty || now - keyAt > 30 || now < keyAt ? nil : (codec, sets, keyNals)
    }
    private var theStatus = "Connecting…"
    var status: String { lock.lock(); defer { lock.unlock() }; return theStatus }
    private func say(_ s: String) { lock.lock(); theStatus = s; lock.unlock() }

    private let gate: RecordingGate
    init(_ cam: Camera, vault: Vault, signals: RecordingSignals = RecordingSignals()) {
        gate = RecordingGate(cam.id, signals)
        self.cam = cam
        self.vault = vault
        q = DispatchQueue(label: "full." + cam.id)
    }

    func start() {
        q.async { self.connect() }
        // as for the small stream: a camera that keeps its connection open and sends nothing is reconnected
        let w = DispatchSource.makeTimerSource(queue: q)
        w.schedule(deadline: .now() + 5, repeating: 1)
        w.setEventHandler { [weak self] in
            guard let self, !self.stopped, self.client != nil, !self.waiting else { return }
            self.lock.lock(); let last = self.lastDataAt; self.lock.unlock()
            // Recover stalled established streams promptly. Allow slow handshakes and
            // the first keyframe the original startup allowance.
            // A camera that really sends this seldom is given longer from then on.
            let timeout: TimeInterval = last > self.connectedAt ? min(30, max(7, 4 * self.slowest)) : 30
            let silent = Date().timeIntervalSince1970 - max(last, self.connectedAt)
            guard silent > timeout else { return }
            self.slowest = max(self.slowest, silent)
            self.say("The camera stopped sending. Trying again…")
            self.connect()
        }
        w.resume()
        q.async { if self.stopped { w.cancel() } else { self.watchdog = w } }
    }

    func stop() {
        q.async { self.stopped = true; self.gen += 1; self.jpegInput?.stop(); self.jpegInput = nil; self.client?.stop(); self.client = nil; self.watchdog?.cancel(); self.watchdog = nil }
    }

    private func connect() {
        guard !stopped, let url = URL(string: cam.mainURL) else { return }
        gen += 1
        let g = gen, id = cam.id
        connectedAt = Date().timeIntervalSince1970
        waiting = false
        jpegInput?.stop(); jpegInput = nil
        client?.stop()
        vault.sound(id, nil)                       // until this connection says otherwise
        let c = RTSPClient(url: url, credentials: cam.user.isEmpty ? nil : Credentials(user: cam.user, password: cam.password, allowPlain: cam.allowBasic == true), queue: q)
        gate.reset { vault.endSegment(id) }
        c.onParams = { [weak self] codec, sets in
            guard let self, g == self.gen else { return }
            let vault = self.vault
            self.gate.settings(ends: !FMP4.sameShape((self.codec, self.sets), (codec, sets)), finish: { vault.endSegment(id) }) {
                vault.params(id, codec, sets)
            }
            self.lock.lock()
            if self.sets != sets || self.codec != codec { self.keyNals = [] }
            self.codec = codec; self.sets = sets
            self.lock.unlock()
        }
        c.onAudioFormat = { [weak self] f in
            guard let self, g == self.gen else { return }
            self.vault.sound(id, f)
        }
        c.onHEVCLoss = { [weak self] in
            guard let self, g == self.gen else { return }
            let vault = self.vault
            self.gate.loss { vault.hevcLoss(id) }
        }
        c.onFrame = { [weak self] nals, key, rtp in
            guard let self, g == self.gen else { return }
            let vault = self.vault
            self.gate.push(key: key, bytes: nals.reduce(0) { $0 + $1.count + 4 }, finish: { vault.endSegment(id) }) {
                vault.append(id, nals, key: key, rtp: rtp, at: $0)
            }
            let arrived = Date().timeIntervalSince1970
            if self.lastDataAt > self.connectedAt { self.slowest = max(arrived - self.lastDataAt, self.slowest * 0.98) }
            self.lock.lock(); self.lastDataAt = arrived; self.theStatus = self.gate.status; self.lock.unlock()
            if self.failures != 0 { self.failures = 0 }
            if key { self.lock.lock(); self.keyNals = nals; self.keyAt = Date().timeIntervalSince1970; self.lock.unlock() }

        }
        c.onAudio = { [weak self] d, _ in
            guard let self, g == self.gen else { return }
            let vault = self.vault
            self.gate.push(key: false, bytes: d.count, finish: { vault.endSegment(id) }) { _ in vault.appendAudio(id, d) }
        }
        c.onClose = { [weak self, weak c] why in
            guard let self, g == self.gen else { return }
            let refused = c?.loginRefused == true
            self.say(refused ? "The camera refused the login." : "No full-quality picture: \(why). Trying again…")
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
}
