import AVFoundation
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
            node = nil; engine = nil; format = nil; converter = nil
            lock.lock(); backlog.clear(); lock.unlock()
        }
    }

    /// Drops whatever is queued but keeps the speakers ready.
    func flush() {
        q.async { [self] in
            node?.stop()
            lock.lock(); backlog.clear(); lock.unlock()
        }
    }

    private func start(_ f: AudioFormat) -> Bool {
        node?.stop(); engine?.stop()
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
