import AVFoundation
import SwiftUI
import CamKit

/// Plays a camera's sound through the Mac's speakers. G.711 is decoded here; AAC is handed to the system's decoder.
/// Used by the enlarged view only, and only while the user has the speaker switched on.
final class SoundPlayer {
    private let q = DispatchQueue(label: "sound", qos: .userInitiated)
    private var engine: AVAudioEngine?
    private var node: AVAudioPlayerNode?
    private var format: AudioFormat?
    private var pcm: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var aac: AVAudioFormat?
    private var enhancer: Enhancer?            // the sound enhancer, while the user has it switched on
    private var cameraID: String?
    /// The camera whose sound this is, so that the enhancer uses that camera's own amounts where it has some.
    var camera: String? {
        get { lock.lock(); defer { lock.unlock() }; return cameraID }
        set { lock.lock(); cameraID = newValue; lock.unlock() }
    }
    private var backlog = SoundBacklog()       // what is waiting for the speakers, and the catch-up rule (under `lock`)
    /// Sample frames that have finished playing since launch, over every player (for the tests).
    static var played = 0
    /// For the tests: packets handed in, packets that would not decode, and sample frames let go for being late.
    static var packets = 0, undecoded = 0, late = 0, lastFormat = "", arrived = 0, unwanted = 0, starts = 0, startFails = 0
    /// Set by the tests: everything is decoded and played as usual, at no volume.
    static var silent = false
    private let lock = NSLock()
    /// Handed every piece of sound once it is decoded, whether or not it is played (for saving it into a video).
    var tap: ((AVAudioPCMBuffer) -> Void)?
    /// False while the sound is wanted for saving only: it is decoded and handed on, and the speakers stay silent.
    var audible = true
    /// True for a live camera. The picture is shown the moment it arrives, so live sound is kept close behind it:
    /// whatever piles up (the speakers starting, a pause on the network made up in a burst, a camera whose clock runs
    /// a little fast) would otherwise be heard that much late for as long as the camera is watched. Recorded footage
    /// comes in larger helpings and is only ever held to a second.
    var live: Bool {
        get { lock.lock(); defer { lock.unlock() }; return backlog.live }
        set { lock.lock(); backlog.live = newValue; lock.unlock() }
    }

    /// Whether a piece of `n` sample frames may join what is waiting for the speakers; counted as waiting if so.
    private func admit(_ n: Int, rate: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let ok = backlog.admit(n, rate: rate)
        if !ok { SoundPlayer.late += n }
        return ok
    }

    /// One packet of sound as the camera sent it.
    func feed(_ f: AudioFormat, _ d: Data) {
        q.async { [self] in
            if f != format || engine == nil { SoundPlayer.starts += 1; guard start(f) else { SoundPlayer.startFails += 1; return } }
            guard let node, let pcm else { return }
            SoundPlayer.packets += 1; SoundPlayer.lastFormat = "\(f.kind) \(f.rate) Hz x\(f.channels), \(d.count) bytes"
            guard let buf = f.kind == .aac ? decodeAAC(d) : decodeG711(f, d, pcm), buf.frameLength > 0 else { SoundPlayer.undecoded += 1; return }
            enhance(buf)
            tap?(buf)
            guard audible else { return }
            // sound that has fallen too far behind is dropped rather than played late
            let n = Int(buf.frameLength)
            guard admit(n, rate: f.rate) else { return }
            node.scheduleBuffer(buf) { [weak self] in
                guard let self else { return }
                self.lock.lock(); self.backlog.played(n); SoundPlayer.played += n; self.lock.unlock()
            }
            // A phone call, Siri or a change of headphones stops the sound engine under us. Playing into a stopped
            // engine ends the app, so it is started again first, and this packet is let go if it will not start.
            if let engine, !engine.isRunning { try? engine.start() }
            guard engine?.isRunning == true else { return }
            if !node.isPlaying { node.play() }
        }
    }

    /// Sound that is already plain 16-bit samples (what a Camdwell server sends for cameras that use G.711).
    func feedPCM16(rate: Int, _ d: Data) {
        let f = AudioFormat(kind: .pcmu, rate: rate, channels: 1)            // only the rate matters to the speakers
        q.async { [self] in
            if f != format || engine == nil { guard start(f) else { return } }
            guard let node, let pcm else { return }
            let n = d.count / 2
            guard n > 0, let buf = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: AVAudioFrameCount(n)), let ch = buf.floatChannelData else { return }
            buf.frameLength = AVAudioFrameCount(n)
            d.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
                for i in 0..<n {
                    let v = Float(Int16(bitPattern: UInt16(p[i * 2]) | UInt16(p[i * 2 + 1]) << 8)) / 32768
                    for c in 0..<Int(pcm.channelCount) { ch[c][i] = v }
                }
            }
            enhance(buf)
            tap?(buf)
            guard audible else { return }
            guard admit(n, rate: rate) else { return }
            node.scheduleBuffer(buf) { [weak self] in
                guard let self else { return }
                self.lock.lock(); self.backlog.played(n); SoundPlayer.played += n; self.lock.unlock()
            }
            // A phone call, Siri or a change of headphones stops the sound engine under us. Playing into a stopped
            // engine ends the app, so it is started again first, and this packet is let go if it will not start.
            if let engine, !engine.isRunning { try? engine.start() }
            guard engine?.isRunning == true else { return }
            if !node.isPlaying { node.play() }
        }
    }

    /// Silence at once (a seek, the speaker switched off, the view closed).
    func stop() {
        q.async { [self] in
            node?.stop(); engine?.stop()
            node = nil; engine = nil; format = nil; converter = nil; enhancer = nil
            lock.lock(); backlog.clear(); lock.unlock()
        }
    }

    /// Drops whatever is queued but keeps the speakers ready.
    func flush() {
        q.async { [self] in
            node?.stop(); enhancer = nil                                    // or a moment of the sound from before a seek would follow it
            lock.lock(); backlog.clear(); lock.unlock()
        }
    }

    /// The user's sound enhancer, applied to one decoded piece where it stands. What is saved into a video is the
    /// sound as it was heard, so this comes before the tap. Cameras send one microphone, so two channels are treated as one.
    private func enhance(_ buf: AVAudioPCMBuffer) {
        let s = EnhancerSettings.saved(for: camera)
        guard s.on else { enhancer = nil; return }
        guard let ch = buf.floatChannelData else { return }
        let rate = Int(buf.format.sampleRate), n = Int(buf.frameLength), chans = Int(buf.format.channelCount)
        if enhancer?.rate != max(rate, 4000) { enhancer = Enhancer(rate: rate, settings: s) }
        guard let e = enhancer, n > 0, chans > 0 else { return }
        e.settings = s
        var x = [Float](repeating: 0, count: n)
        for c in 0..<chans { for i in 0..<n { x[i] += ch[c][i] / Float(chans) } }
        e.process(&x)
        for c in 0..<chans { for i in 0..<n { ch[c][i] = x[i] } }
    }

    private func start(_ f: AudioFormat) -> Bool {
        node?.stop(); engine?.stop()
        enhancer = nil
        guard let out = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(f.rate), channels: AVAudioChannelCount(max(1, min(f.channels, 2))), interleaved: false) else { return false }
        let e = AVAudioEngine(), n = AVAudioPlayerNode()
        e.attach(n)
        e.connect(n, to: e.mainMixerNode, format: out)
        if SoundPlayer.silent { e.mainMixerNode.outputVolume = 0 }
        do { try e.start() } catch { return false }
        engine = e; node = n; format = f; pcm = out; converter = nil; aac = nil
        lock.lock(); backlog.emptied(); lock.unlock()
        if f.kind == .aac {
            var asbd = AudioStreamBasicDescription(mSampleRate: Double(f.rate), mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0, mBytesPerPacket: 0, mFramesPerPacket: 1024,
                                                   mBytesPerFrame: 0, mChannelsPerFrame: UInt32(max(1, min(f.channels, 2))), mBitsPerChannel: 0, mReserved: 0)
            guard let a = AVAudioFormat(streamDescription: &asbd), let c = AVAudioConverter(from: a, to: out) else { return false }
            aac = a; converter = c
        }
        return true
    }

    private func decodeG711(_ f: AudioFormat, _ d: Data, _ out: AVAudioFormat) -> AVAudioPCMBuffer? {
        let samples = G711.pcm(d, alaw: f.kind == .pcma)
        let n = samples.count / 2
        guard n > 0, let buf = AVAudioPCMBuffer(pcmFormat: out, frameCapacity: AVAudioFrameCount(n)), let ch = buf.floatChannelData else { return nil }
        buf.frameLength = AVAudioFrameCount(n)
        samples.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            for i in 0..<n {
                let v = Float(Int16(bitPattern: UInt16(p[i * 2]) | UInt16(p[i * 2 + 1]) << 8)) / 32768
                for c in 0..<Int(out.channelCount) { ch[c][i] = v }
            }
        }
        return buf
    }

    private func decodeAAC(_ d: Data) -> AVAudioPCMBuffer? {
        guard let converter, let aac, let pcm, !d.isEmpty else { return nil }
        let inBuf = AVAudioCompressedBuffer(format: aac, packetCapacity: 1, maximumPacketSize: d.count)
        d.copyBytes(to: inBuf.data.assumingMemoryBound(to: UInt8.self), count: d.count)
        inBuf.byteLength = UInt32(d.count); inBuf.packetCount = 1
        inBuf.packetDescriptions?.pointee = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(d.count))
        guard let out = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: 2048) else { return nil }
        var given = false
        var err: NSError?
        let status = converter.convert(to: out, error: &err) { _, outStatus in
            if given { outStatus.pointee = .noDataNow; return nil }
            given = true; outStatus.pointee = .haveData
            return inBuf
        }
        return status == .error ? nil : out
    }
}

/// The sound enhancer's switch and its five amounts, for the camera that is playing. The same panel serves the Mac
/// and the iPhone, and what is chosen here is heard at once. Moving a slider gives the camera amounts of its own;
/// until then it uses the usual ones.
/// Keeps a view's Enhance switch the same as what is saved for its camera, both ways: each camera has a switch of
/// its own, and the button over the picture and the one in the panel show the same thing.
struct EnhanceSwitch: ViewModifier {
    let camera: String
    @Binding var on: Bool
    func body(content: Content) -> some View {
        content
            .onAppear { on = EnhancerSettings.isOn(for: camera) }
            .onChange(of: on) { _, now in if EnhancerSettings.isOn(for: camera) != now { EnhancerSettings.setOn(now, for: camera) } }
            .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: RunLoop.main)) { _ in
                let saved = EnhancerSettings.isOn(for: camera)
                if saved != on { on = saved }
            }
    }
}

struct EnhancerPanel: View {
    let camera: String
    let name: String
    @State private var on = false
    @State private var s = EnhancerSettings()
    @State private var own = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle(isOn: $on) { Text("Enhance Sound").font(.headline) }.accessibilityLabel("Enhance the sound of \(name)")
            Text("Camera microphones are small and far from whoever is speaking. Adjust these while the camera is playing until it sounds right.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Group {
                amount("Noise Reduction", "Turns down hiss, hum, fans and steady traffic. Too much muffles voices.", \.noise)
                amount("Room Echo", "Turns down the ring of the room that makes a voice sound hollow.", \.echo)
                amount("Voice Clarity", "Brings out the words and takes out boxiness.", \.voice)
                amount("Loudness", "Brings quiet sound up, and holds loud sound back.", \.boost)
                amount("Rumble Cut", "Removes wind and low rumble.", \.rumble)
            }
            .disabled(!on).opacity(on ? 1 : 0.5)
            Text(own ? "These amounts are for \(name) only." : "\(name) uses the usual amounts. Move a slider to give it its own.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Use the Usual") { EnhancerSettings.forget(camera); load() }
                    .disabled(!own).accessibilityLabel("Use the usual amounts for this camera")
                Spacer()
                Button("Make These the Usual") { s.saveAsUsual(); EnhancerSettings.forget(camera); load() }
                    .disabled(!own).accessibilityLabel("Make these amounts the usual ones for every camera without its own")
            }
        }
        .padding(18)
        .onAppear { load() }
        .modifier(EnhanceSwitch(camera: camera, on: $on))
    }

    private func load() { s = EnhancerSettings.saved(for: camera); own = EnhancerSettings.hasOwn(camera) }

    private func amount(_ title: String, _ what: String, _ path: WritableKeyPath<EnhancerSettings, Double>) -> some View {
        let v = Binding<Double>(get: { s[keyPath: path] }, set: { s[keyPath: path] = $0; s.save(for: camera); own = true })
        return VStack(alignment: .leading, spacing: 2) {
            HStack { Text(title).fixedSize(horizontal: false, vertical: true); Spacer(); Text("\(Int((v.wrappedValue * 100).rounded()))%").monospacedDigit().foregroundStyle(.secondary) }
            Slider(value: v, in: 0...1).accessibilityLabel(title).accessibilityValue("\(Int((v.wrappedValue * 100).rounded())) percent")
            Text(what).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
