import Foundation

/// How much of each kind of help a camera's sound is given. Every amount runs from 0 (none) to 1 (as much as there is).
public struct EnhancerSettings: Equatable {
    /// Off: sound is played exactly as the camera sent it.
    public var on: Bool
    /// Hiss, hum and the steady rush of a fan or traffic are turned down, and what changes (voices, a door) is kept.
    public var noise: Double
    /// Lifts the part of a voice that carries the words.
    public var voice: Double
    /// Quiet sound is brought up towards a comfortable level, and loud sound is held back from distorting.
    public var boost: Double
    /// Cuts rumble and wind below the range of speech.
    public var rumble: Double
    /// Turns down the ring of the room that follows every sound, which is what makes a far-off voice sound hollow.
    public var echo: Double

    // The starting amounts are the ones found by ear on real cameras: a light hand with the noise, which is where
    // too much does the most harm.
    public init(on: Bool = false, noise: Double = 0.15, voice: Double = 0.7, boost: Double = 0.45, rumble: Double = 0.5, echo: Double = 0.25) {
        self.on = on; self.noise = noise; self.voice = voice; self.boost = boost; self.rumble = rumble; self.echo = echo
    }

    /// The keys the apps keep these under.
    public static let keys = (on: "enhanceOn", noise: "enhanceNoise", voice: "enhanceVoice", boost: "enhanceBoost", rumble: "enhanceRumble", echo: "enhanceEcho")

    /// What the user last chose, or the starting amounts where nothing has been chosen.
    public static func saved(_ d: UserDefaults = .standard) -> EnhancerSettings {
        var s = EnhancerSettings()
        s.on = d.bool(forKey: keys.on)
        func amount(_ k: String, _ v: inout Double) { if let n = d.object(forKey: k) as? Double { v = min(max(n, 0), 1) } }
        amount(keys.noise, &s.noise); amount(keys.voice, &s.voice); amount(keys.boost, &s.boost); amount(keys.rumble, &s.rumble); amount(keys.echo, &s.echo)
        return s
    }

    // Cameras differ: one hisses, another is in a room that rings. So each camera can have amounts of its own, kept
    // under its id. A camera without any uses the usual amounts above. Each camera has its own switch too: one
    // camera's sound may need the enhancer and another's may be better left alone. A camera whose switch was never
    // touched follows the usual one (`keys.on`, the one switch there was before cameras had their own).
    static let camerasKey = "enhanceCameras"
    public static let switchesKey = "enhanceOnCameras"

    /// Whether the enhancer is on for this camera.
    public static func isOn(for camera: String?, _ d: UserDefaults = .standard) -> Bool {
        if let camera, let own = d.dictionary(forKey: switchesKey)?[camera] as? Bool { return own }
        return d.bool(forKey: keys.on)
    }

    /// Switches the enhancer on or off for this camera alone.
    public static func setOn(_ on: Bool, for camera: String, _ d: UserDefaults = .standard) {
        var all = d.dictionary(forKey: switchesKey) ?? [:]
        guard all[camera] as? Bool != on else { return }
        all[camera] = on
        d.set(all, forKey: switchesKey)
    }

    /// The settings for one camera: its own switch and amounts where it has them, the usual ones where not.
    public static func saved(for camera: String?, _ d: UserDefaults = .standard) -> EnhancerSettings {
        var s = saved(d)
        s.on = isOn(for: camera, d)
        guard let camera, let own = d.dictionary(forKey: camerasKey)?[camera] as? [String: Any] else { return s }
        func amount(_ k: String, _ v: inout Double) { if let n = own[k] as? Double { v = min(max(n, 0), 1) } }
        amount("noise", &s.noise); amount("voice", &s.voice); amount("boost", &s.boost); amount("rumble", &s.rumble); amount("echo", &s.echo)
        return s
    }

    /// Whether this camera has amounts of its own.
    public static func hasOwn(_ camera: String, _ d: UserDefaults = .standard) -> Bool { d.dictionary(forKey: camerasKey)?[camera] != nil }

    /// Keeps these amounts as this camera's own.
    public func save(for camera: String, _ d: UserDefaults = .standard) {
        var all = d.dictionary(forKey: EnhancerSettings.camerasKey) ?? [:]
        all[camera] = ["noise": noise, "voice": voice, "boost": boost, "rumble": rumble, "echo": echo]
        d.set(all, forKey: EnhancerSettings.camerasKey)
    }

    /// Lets go of this camera's own amounts: it uses the usual ones again.
    public static func forget(_ camera: String, _ d: UserDefaults = .standard) {
        guard var all = d.dictionary(forKey: camerasKey), all[camera] != nil else { return }
        all[camera] = nil
        d.set(all, forKey: camerasKey)
    }

    /// Makes these amounts the usual ones, for every camera that has none of its own.
    public func saveAsUsual(_ d: UserDefaults = .standard) {
        let k = EnhancerSettings.keys
        d.set(noise, forKey: k.noise); d.set(voice, forKey: k.voice); d.set(boost, forKey: k.boost); d.set(rumble, forKey: k.rumble); d.set(echo, forKey: k.echo)
    }
}

/// Makes a camera's sound easier to listen to. Camera microphones are small, far from whoever is speaking, and hiss;
/// this cuts the rumble, turns down whatever noise is steady, lifts the part of a voice that carries the words, and
/// evens out the loudness. One of these serves one stream of sound at one sample rate, a piece at a time, and gives
/// back exactly as many samples as it is given (about a twentieth of a second behind, while it is switched on).
public final class Enhancer {
    public let rate: Int
    public var settings: EnhancerSettings { didSet { if settings != oldValue { tune(was: oldValue) } } }

    // rumble cut and voice lift: two ordinary two-pole filters
    private var cut = Biquad(), lift = Biquad(), box = Biquad()
    // noise: the sound is taken apart into `n/2 + 1` pitches, `hop` samples at a time
    private let n: Int, hop: Int
    private let window: [Float]
    private let fft: FFT
    private var pending: [Float] = []                 // samples waiting to make up the next frame
    private var last: [Float]                         // the frame before, for the half that overlaps
    private var tail: [Float]                         // the second half of the last frame put back together
    private var ready: [Float] = []                   // finished samples not yet handed back
    private var noise: [Float], smooth: [Float], gain: [Float], before: [Float]
    private var earlier: [[Float]]                    // each pitch's strength in the last few frames, for the room's ring
    private var ring: [Float]
    private var applied: [Float]                      // how far each pitch was let through in the last frame
    private var frames = 0
    private var presence: Float = 1                   // how much of the last frame was kept as sound rather than turned down as noise
    private var readyKept: [Float] = []               // the same, for each finished sample
    private var kept: [Float] = []                    // and for each sample of the piece being worked on
    // loudness
    private var level: Float = 0, quiet: Float = 0, lifted: Float = 1, held: Float = 1
    private var warm = 0
    private let warmUp: Int

    public init(rate: Int, settings: EnhancerSettings = EnhancerSettings()) {
        self.rate = max(rate, 4000)
        self.settings = settings
        var size = 128
        while Double(size) < Double(self.rate) * 0.03 { size *= 2 }          // about a thirtieth of a second
        n = size; hop = size / 2
        warmUp = size + self.rate / 5
        window = (0..<size).map { Float(sin(Double.pi * (Double($0) + 0.5) / Double(size))) }
        fft = FFT(size)
        last = [Float](repeating: 0, count: hop); tail = [Float](repeating: 0, count: hop)
        let bins = size / 2 + 1
        noise = [Float](repeating: 0, count: bins); smooth = noise; before = noise
        gain = [Float](repeating: 1, count: bins)
        earlier = [[Float]](repeating: noise, count: 3); ring = noise; applied = gain
        ready = [Float](repeating: 0, count: hop)                             // the delay: one half-frame of silence first
        readyKept = [Float](repeating: 1, count: hop)
        tune(was: nil)
    }

    private func tune(was: EnhancerSettings?) {
        let r = Double(rate)
        cut = settings.rumble > 0.01 ? .highPass(60 + 340 * settings.rumble, rate: r, keeping: cut) : Biquad()
        let centre = min(2600, r * 0.32)
        lift = .peak(centre, gainDB: 7 * settings.voice, q: 0.8, rate: r, keeping: lift)       // at 0 dB this changes nothing
        // a small room piles sound up around 350 Hz, which is heard as a boxy, hollow voice; some of it is taken out
        box = .peak(350, gainDB: -6 * settings.voice, q: 1.0, rate: r, keeping: box)
    }

    /// Improves `x` where it stands. With the enhancer off nothing is touched.
    public func process(_ x: inout [Float]) {
        guard settings.on, !x.isEmpty else { return }
        // a sample that is not a number, or is far past full volume, would stay in the filters for good
        for i in x.indices { let v = x[i]; x[i] = cut.run(v.isFinite ? min(max(v, -4), 4) : 0) }
        denoise(&x)
        for i in x.indices { x[i] = lift.run(box.run(x[i])) }
        loudness(&x)
    }

    // MARK: noise

    private func denoise(_ x: inout [Float]) {
        pending.append(contentsOf: x)
        var at = 0
        while pending.count - at >= hop {
            frame(Array(pending[at..<(at + hop)])); at += hop
        }
        pending.removeFirst(at)
        let c = x.count
        for i in 0..<c { x[i] = ready[i] }                                   // `ready` always holds at least as many as came in
        kept = Array(readyKept[0..<c])
        ready.removeFirst(c); readyKept.removeFirst(c)
    }

    /// One more half-frame of sound: it is joined to the half before, cleaned, and the half that is now complete handed on.
    private func frame(_ fresh: [Float]) {
        var re = [Float](repeating: 0, count: n), im = [Float](repeating: 0, count: n)
        for i in 0..<hop { re[i] = last[i] * window[i]; re[hop + i] = fresh[i] * window[hop + i] }
        last = fresh
        let strength = Float(settings.noise), echo = Float(settings.echo)
        if strength > 0.01 || echo > 0.01 {
            fft.forward(&re, &im)
            // The least each pitch can be turned down to. Never to nothing: a little of the room left in sounds natural,
            // and silence between words does not.
            let floor = powf(10, -(38 * strength + 8 * echo) / 20), over = 1 + 0.5 * strength
            let start = frames <= 6                                           // the first tenth of a second of sound is taken to be noise
            // What a room adds to a sound is the same sound again a moment later, dying away. So what each pitch held
            // a twentieth of a second ago, faded, is taken to be the room and not the voice.
            let old = earlier.removeFirst()
            // A word starting shows at once as the whole frame being louder than the noise, before any one pitch can be
            // trusted. Taking that as the sign keeps the starts of words from being clipped.
            var whole: Float = 0, usual: Float = 0
            for k in 0...(n / 2) { whole += re[k] * re[k] + im[k] * im[k]; usual += noise[k] }
            // Nothing at all (a muted microphone, a gap the camera fills with zeros) says nothing about the noise, so
            // what is known is kept as it is. Counted as noise, it would take a minute of hiss to learn it again.
            let silent = whole < 1e-9
            if !silent { frames += 1 }
            let sudden = start || silent || usual <= 0 ? 0 : min(max((whole / (usual * 2.5) - 1.6) / 1.2, 0), 1)
            let trust = 0.94 - 0.3 * sudden
            for k in 0...(n / 2) {
                let p = re[k] * re[k] + im[k] * im[k]
                if !silent { smooth[k] = start ? p : 0.7 * smooth[k] + 0.3 * p }
                // The noise is whatever each pitch keeps falling back to: followed down quickly, and up only slowly,
                // so that a voice passing through does not get counted as noise.
                if silent { }
                else if start { noise[k] = max(noise[k], smooth[k]) }
                else if smooth[k] < noise[k] { noise[k] = 0.8 * noise[k] + 0.2 * smooth[k] }
                else { noise[k] = max(noise[k] * 1.01, smooth[k] * 1e-3, 1e-10) }      // never so low that it cannot climb back
                ring[k] = max(old[k], ring[k] * 0.72)                         // the ring dies away by 60 dB in about two thirds of a second
                let nz = max((strength > 0.01 ? noise[k] * 2.5 * over : 0) + 0.45 * echo * ring[k], 1e-12)
                let post = p / nz
                let prior = trust * gain[k] * gain[k] * before[k] + (1 - trust) * max(post - 1, 0)
                before[k] = post
                var g = prior / (1 + prior)
                if g < floor { g = floor }
                gain[k] = g
            }
            earlier.append(silent ? old : smooth)
            // Odd pitches let through for a moment between quiet neighbours are heard as tinny chirps. So each pitch is
            // held near its neighbours, may open only so fast (a voice lasts longer than a chirp), and in a frame that
            // is nearly all noise is not let through at all.
            let bins = n / 2 + 1
            var heard: Float = 0, raw: Float = 0
            for k in 0..<bins { let p = re[k] * re[k] + im[k] * im[k]; heard += p; raw += gain[k] * gain[k] * p }
            // 0 in a frame that is all noise, 1 once an eighth of it is sound
            // how much of the frame came through beyond the least that everything gets, whatever that least is set to
            let f2 = floor * floor
            let beyond = heard > 0 ? (raw / heard - f2) / max(1 - f2, 1e-6) : 0
            let open = heard > 0 ? max(min(max((beyond - 0.04) / 0.08, 0), 1), sudden) : 0
            // While someone is speaking, the top of the voice is weaker than the noise around it, and turning that part
            // right down is what makes a voice sound muffled. So during speech nothing is turned down very far: the
            // little noise that is let through is hidden by the voice.
            let least = floor + (max(floor, powf(10, -(6 + 4 * strength) / 20)) - floor) * open
            let quick = 0.35 + 0.6 * open                                     // word starts are let through at once
            var through: Float = 0
            for k in 0..<bins {
                var g = 0.25 * gain[max(k - 1, 0)] + 0.5 * gain[k] + 0.25 * gain[min(k + 1, bins - 1)]
                g = g > applied[k] ? (1 - quick) * applied[k] + quick * g : 0.3 * applied[k] + 0.7 * g
                applied[k] = g
                g = max(floor + (g - floor) * open, least)
                let p = re[k] * re[k] + im[k] * im[k]
                through += g * g * p
                re[k] *= g; im[k] *= g
                if k > 0, k < n / 2 { re[n - k] = re[k]; im[n - k] = -im[k] }
            }
            let some = heard > 0 ? min(max((through / heard - f2) / max(1 - f2, 1e-6), 0), 1) : 0
            fft.inverse(&re, &im)
            presence = some
        } else { presence = 1 }
        for i in 0..<hop { ready.append(tail[i] + re[i] * window[i]); tail[i] = re[hop + i] * window[hop + i] }
        readyKept.append(contentsOf: [Float](repeating: presence, count: hop))
    }

    // MARK: loudness

    private func loudness(_ x: inout [Float]) {
        let boost = Float(settings.boost)
        let r = Float(rate)
        let most = powf(10, 30 * boost / 20)                                  // up to 30 dB of lift
        let target: Float = 0.1                                               // about -20 dB: a clear speaking level
        let follow = 1 - expf(-1 / (0.05 * r)), up = 1 - expf(-1 / (1.5 * r)), down = 1 - expf(-1 / (0.04 * r))
        let rise = powf(2, 1 / (20 * r)), recover = 1 - expf(-1 / (0.25 * r))
        for i in x.indices {
            let v = x[i]
            level += follow * (v * v - level)
            let rms = level.squareRoot()
            // how quiet this microphone gets when nothing is happening: nothing that close to it is lifted,
            // or the gaps between words would fill up with hiss
            // (learned from real sound only: not from the silence the enhancer starts with, nor from a muted microphone)
            if warm < warmUp { warm += 1 }
            else if rms > 1e-5 { if quiet == 0 || rms < quiet { quiet = rms } else { quiet *= rise } }
            if boost > 0.01 {
                if quiet > 0, rms > quiet * 4, kept[i] > 0.3 {
                    let want = min(max(target / max(rms, 1e-5), 1), most)
                    lifted += (want < lifted ? down : up) * (want - lifted)
                } else if lifted > most { lifted += down * (most - lifted) }          // the amount was turned down meanwhile
            } else { lifted += down * (1 - lifted) }                                  // eased back, not dropped: a drop is a click
            var y = v * lifted
            // nothing is ever allowed past full volume: it is turned down for a moment instead of being clipped
            held += recover * (1 - held)
            let a = abs(y) * held
            if a > 0.95 { held *= 0.95 / a }
            y *= held
            x[i] = y
        }
    }
}

/// A two-pole filter.
struct Biquad {
    var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0
    var z1: Float = 0, z2: Float = 0

    mutating func run(_ x: Float) -> Float {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }

    /// Lets through what is above `f` Hz.
    static func highPass(_ f: Double, rate: Double, keeping old: Biquad) -> Biquad {
        let w = 2 * Double.pi * min(f, rate * 0.45) / rate, c = cos(w), alpha = sin(w) / (2 * 0.7071)
        let a0 = 1 + alpha
        var q = Biquad(b0: Float((1 + c) / 2 / a0), b1: Float(-(1 + c) / a0), b2: Float((1 + c) / 2 / a0), a1: Float(-2 * c / a0), a2: Float((1 - alpha) / a0))
        q.z1 = old.z1; q.z2 = old.z2
        return q
    }

    /// Raises what is around `f` Hz by `gainDB`.
    static func peak(_ f: Double, gainDB: Double, q: Double, rate: Double, keeping old: Biquad) -> Biquad {
        let a = pow(10, gainDB / 40), w = 2 * Double.pi * min(f, rate * 0.45) / rate, c = cos(w), alpha = sin(w) / (2 * q)
        let a0 = 1 + alpha / a
        var r = Biquad(b0: Float((1 + alpha * a) / a0), b1: Float(-2 * c / a0), b2: Float((1 - alpha * a) / a0), a1: Float(-2 * c / a0), a2: Float((1 - alpha / a) / a0))
        r.z1 = old.z1; r.z2 = old.z2
        return r
    }
}

/// Takes a short piece of sound apart into its pitches and puts it back together. The length is a power of two.
struct FFT {
    let n: Int
    private let cosT: [Float], sinT: [Float], rev: [Int]

    init(_ n: Int) {
        self.n = n
        cosT = (0..<(n / 2)).map { Float(cos(2 * Double.pi * Double($0) / Double(n))) }
        sinT = (0..<(n / 2)).map { Float(sin(2 * Double.pi * Double($0) / Double(n))) }
        var bits = 0
        while (1 << bits) < n { bits += 1 }
        rev = (0..<n).map { i in
            var r = 0
            for b in 0..<bits where i & (1 << b) != 0 { r |= 1 << (bits - 1 - b) }
            return r
        }
    }

    func forward(_ re: inout [Float], _ im: inout [Float]) { run(&re, &im, sign: -1) }

    func inverse(_ re: inout [Float], _ im: inout [Float]) {
        run(&re, &im, sign: 1)
        let s = 1 / Float(n)
        for i in 0..<n { re[i] *= s; im[i] *= s }
    }

    private func run(_ re: inout [Float], _ im: inout [Float], sign: Float) {
        for i in 0..<n where rev[i] > i { re.swapAt(i, rev[i]); im.swapAt(i, rev[i]) }
        var len = 2
        while len <= n {
            let half = len / 2, step = n / len
            var i = 0
            while i < n {
                for j in 0..<half {
                    let wr = cosT[j * step], wi = sign * sinT[j * step]
                    let a = i + j, b = a + half
                    let tr = re[b] * wr - im[b] * wi, ti = re[b] * wi + im[b] * wr
                    re[b] = re[a] - tr; im[b] = im[a] - ti
                    re[a] += tr; im[a] += ti
                }
                i += len
            }
            len *= 2
        }
    }
}
