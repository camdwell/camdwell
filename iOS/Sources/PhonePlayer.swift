import SwiftUI
import AVFoundation
import CoreMedia
import QuartzCore
import CamKit

/// Plays one camera stream straight from the camera into a video layer. Reconnects by itself.
/// The phone and tablet app's player: it shows and plays sound, and records nothing.
final class LivePlayer: ObservableObject {
    @Published var live = false
    /// What to tell the user while there is no picture.
    @Published var status = "Connecting…"
    /// Something the user should know about a stream that is playing, in plain words; empty when all is well.
    @Published var trouble = ""
    /// True once the camera has sent sound in a form that can be played.
    @Published var hasSound = false
    let layer = AVSampleBufferDisplayLayer()
    /// Switched on by the enlarged view's speaker button (main thread); read on the player's queue.
    var soundOn = false { didSet { if soundOn { LivePlayer.speakers() } else { sound.stop() }; q.async { self.serverSound() } } }
    /// Present so the shared camera list can set it; nothing is recorded on a phone.
    var recordAs: String?
    /// When the picture was lost, if it is lost now (main thread only).
    private(set) var downSince: Double?
    /// Live pictures put on screen since this player last connected.
    var drawn: Int { lock.lock(); defer { lock.unlock() }; return drawnCount }

    private let sound = SoundPlayer()
    private var audioFormat: AudioFormat?
    private let q = DispatchQueue(label: "player", qos: .userInteractive)
    private var client: RTSPClient?
    /// The same camera reached through a Camdwell server's web address, when that is how it is watched.
    private var server: ServerStream?
    private var serverAudio: ServerSound?
    private var format: CMVideoFormatDescription?
    private var waitKey = true
    private var gen = 0
    private var url: URL?
    private var creds: Credentials?
    private let lock = NSLock()
    private var drawnCount = 0
    private var failures = 0
    private var lastKeyAt = 0.0

    init() {
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = UIColor.black.cgColor
    }

    /// Sound should play even with the ring switch set to silent: the user pressed a speaker button to hear a camera.
    private static func speakers() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    func play(_ url: URL, _ creds: Credentials?) {
        q.async {
            guard url != self.url || self.client == nil else { return }
            self.url = url; self.creds = creds
            self.connect()
        }
    }

    func stop() {
        q.async {
            self.gen += 1
            self.client?.stop(); self.client = nil; self.url = nil
            self.server?.stop(); self.server = nil
            self.serverAudio?.stop(); self.serverAudio = nil
            self.sound.stop()
            DispatchQueue.main.async { self.live = false }
        }
    }

    /// Connects again at once (the app came back to the front: its connections were cut while it was away).
    func wake() {
        q.async { if self.url != nil { self.failures = 0; self.connect() } }
    }

    private func say(_ s: String, live: Bool) {
        DispatchQueue.main.async {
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
        format = nil; waitKey = true; lastKeyAt = 0
        lock.lock(); drawnCount = 0; lock.unlock()
        guard let url else { return }
        say("Connecting…", live: false)
        if url.scheme?.hasPrefix("http") == true { connectServer(url, g); return }
        let c = RTSPClient(url: url, credentials: creds, queue: q)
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
        c.onAudio = { [weak self] d, _ in
            guard let self, g == self.gen, let f = self.audioFormat, self.soundOn else { return }
            self.sound.feed(f, d)
        }
        c.onAU = { [weak self] nals, key in
            guard let self, g == self.gen, let fmt = self.format else { return }
            if key {
                // a camera that sends a full picture only every ten seconds takes that long to start and to recover
                let now = CACurrentMediaTime()
                let gap = self.lastKeyAt > 0 ? now - self.lastKeyAt : 0
                self.lastKeyAt = now
                let t = gap > 8 ? String(format: "slow to start: full pictures %.0f s apart", gap) : ""
                if gap > 0 { DispatchQueue.main.async { if self.trouble != t { self.trouble = t } } }
            }
            if self.waitKey { if !key { return }; self.waitKey = false }
            guard let sb = LivePlayer.sample(nals, key: key, fmt) else { return }
            let r = self.layer.sampleBufferRenderer
            if r.status == .failed { r.flush(); self.waitKey = true; return }
            r.enqueue(sb)
            self.lock.lock(); self.drawnCount += 1; let first = self.drawnCount == 1; self.lock.unlock()
            if first { self.failures = 0; self.say("Live", live: true) }
        }
        c.onClose = { [weak self, weak c] why in
            guard let self, g == self.gen else { return }
            let refused = c?.loginRefused == true
            self.say(refused ? "The camera refused the login" : "No picture: \(why). Trying again…", live: false)
            // a refused login is not hammered (cameras lock the account); anything else is retried, less and less often
            self.failures += 1
            let wait = refused ? 60.0 : min(3.0 * Double(self.failures), 30)
            self.q.asyncAfter(deadline: .now() + wait) { if g == self.gen { self.connect() } }
        }
        client = c
        c.start()
    }

    /// The picture comes from a Camdwell server over its web address.
    private func connectServer(_ url: URL, _ g: Int) {
        let c = ServerStream(url: url, queue: q)
        c.onParams = { [weak self] codec, sets in
            guard let self, g == self.gen else { return }
            self.format = LivePlayer.describe(codec, sets)
            self.waitKey = true
        }
        c.onAU = { [weak self] nals, key in
            guard let self, g == self.gen, let fmt = self.format else { return }
            if self.waitKey { if !key { return }; self.waitKey = false }
            guard let sb = LivePlayer.sample(nals, key: key, fmt) else { return }
            let r = self.layer.sampleBufferRenderer
            if r.status == .failed { r.flush(); self.waitKey = true; return }
            r.enqueue(sb)
            self.lock.lock(); self.drawnCount += 1; let first = self.drawnCount == 1; self.lock.unlock()
            if first { self.failures = 0; self.say("Live", live: true); self.serverSound() }
        }
        c.onClose = { [weak self, weak c] why in
            guard let self, g == self.gen else { return }
            let refused = c?.loginRefused == true
            self.say("No picture: \(why)." + (refused ? "" : " Trying again…"), live: false)
            self.failures += 1
            // recorded footage that has run out is not asked for again and again
            if url.path.hasPrefix("/play/"), self.drawn > 0 { return }
            let wait = refused ? 60.0 : min(3.0 * Double(self.failures), 30)
            self.q.asyncAfter(deadline: .now() + wait) { if g == self.gen { self.connect() } }
        }
        server = c
        // the address says whether the camera sends sound (see Library.syncServer)
        let has = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == "a" && !($0.value ?? "").isEmpty } == true
        DispatchQueue.main.async { if self.hasSound != has { self.hasSound = has } }
        c.start()
    }

    /// Starts or stops the server's sound for this camera, to match the speaker button. On the player's queue.
    private func serverSound() {
        guard let url, server != nil, url.path.hasPrefix("/live/") else { return }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let kind = items.first { $0.name == "a" }?.value ?? "", rate = Int(items.first { $0.name == "r" }?.value ?? "") ?? 8000
        if soundOn, !kind.isEmpty, drawn > 0 {
            if serverAudio == nil, let a = ServerSound(live: url, kind: kind, rate: rate, into: sound) { serverAudio = a; a.start() }
        } else { serverAudio?.stop(); serverAudio = nil }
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
        return fmt
    }

    /// One compressed frame wrapped for the video layer, marked to be shown as soon as it is decoded.
    static func sample(_ nals: [Data], key: Bool, _ fmt: CMVideoFormatDescription) -> CMSampleBuffer? {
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
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: bb, formatDescription: fmt, sampleCount: 1, sampleTimingEntryCount: 1,
                                        sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sb) == noErr, let sb else { return nil }
        if let arr = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true), CFArrayGetCount(arr) > 0 {
            let d = unsafeBitCast(CFArrayGetValueAtIndex(arr, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(d, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
            if !key { CFDictionarySetValue(d, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()) }
        }
        return sb
    }
}

/// The players now running, one per camera tile on screen.
enum Players {
    static var wall = [UUID: LivePlayer]()
    static var enlarged: (() -> LivePlayer?)?
}

/// Movement detection belongs to the editions that record; the shared camera list tells it when a camera goes.
final class Detection {
    static let shared = Detection()
    func forget(camera: String) {}
}

final class VideoHostView: UIView {
    let video: AVSampleBufferDisplayLayer
    init(_ v: AVSampleBufferDisplayLayer) {
        video = v
        super.init(frame: .zero)
        backgroundColor = .black
        attach()
    }
    required init?(coder: NSCoder) { fatalError() }
    /// A video layer can sit in one place at a time: the enlarged view borrows a tile's layer, and the tile takes it back here.
    func attach() {
        if video.superlayer !== layer { layer.addSublayer(video); setNeedsLayout() }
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
    func updateUIView(_ v: VideoHostView, context: Context) { v.attach() }
}
