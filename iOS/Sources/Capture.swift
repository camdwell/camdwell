import SwiftUI
import AVFoundation
import Photos
import CamKit

/// Writes the pictures a camera sends into a video file as they are, without encoding them again.
final class ClipWriter {
    let url: URL
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let format: CMVideoFormatDescription
    private var began: Double?
    private var last = -1.0
    private(set) var seconds = 0.0
    /// Ten minutes, and a little over: a marked stretch of ten minutes is kept from just before its start mark, and must
    /// reach its end mark before the file is closed.
    static let longest = 615.0
    private var audio: AVAssetWriterInput?
    private var audioAt: Double?

    /// `sound` adds a sound track, which is filled by `addAudio` and encoded as AAC whatever the camera sends.
    init?(format: CMVideoFormatDescription, sound: Bool = false) {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        url = FileManager.default.temporaryDirectory.appendingPathComponent("Camdwell \(f.string(from: Date())).mp4")
        try? FileManager.default.removeItem(at: url)
        guard let w = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return nil }
        let i = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
        i.expectsMediaDataInRealTime = true
        guard w.canAdd(i) else { return nil }
        w.add(i)
        if sound {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000])
            a.expectsMediaDataInRealTime = true
            if w.canAdd(a) { w.add(a); audio = a }
        }
        guard w.startWriting() else { return nil }
        writer = w; input = i; self.format = format
    }

    /// False when the file cannot go on (the picture's format changed, the limit was reached, the disk is full).
    func add(_ nals: [Data], _ key: Bool, _ fmt: CMVideoFormatDescription) -> Bool {
        guard fmt === format else { return false }
        let now = CACurrentMediaTime()
        if began == nil {
            guard key else { return true }                      // a file must start with a complete picture
            began = now
            writer.startSession(atSourceTime: .zero)
        }
        // each picture is stamped with when it arrived, never earlier than the one before
        let t = max(now - (began ?? now), last + 0.001)
        guard t < ClipWriter.longest else { return false }
        guard input.isReadyForMoreMediaData, let sb = LivePlayer.sample(nals, key: key, format, at: CMTime(seconds: t, preferredTimescale: 90_000)) else { return true }
        last = t; seconds = t
        return input.append(sb)
    }

    /// One piece of decoded sound. It joins the file where the video now is, and later pieces follow it without gaps.
    func addAudio(_ buf: AVAudioPCMBuffer) {
        guard let a = audio, let began, a.isReadyForMoreMediaData, buf.frameLength > 0 else { return }
        let rate = buf.format.sampleRate
        let at = audioAt ?? max(CACurrentMediaTime() - began, 0)
        var fmt: CMAudioFormatDescription?
        guard CMAudioFormatDescriptionCreate(allocator: nil, asbd: buf.format.streamDescription, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
                                             extensions: nil, formatDescriptionOut: &fmt) == noErr, let fmt else { return }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: CMTimeScale(rate)), presentationTimeStamp: CMTime(seconds: at, preferredTimescale: 90_000), decodeTimeStamp: .invalid)
        var sb: CMSampleBuffer?
        guard CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: fmt,
                                   sampleCount: CMItemCount(buf.frameLength), sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil,
                                   sampleBufferOut: &sb) == noErr, let sb else { return }
        guard CMSampleBufferSetDataBufferFromAudioBufferList(sb, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: buf.audioBufferList) == noErr else { return }
        if a.append(sb) { audioAt = at + Double(buf.frameLength) / rate }
    }

    func finish(_ done: @escaping (URL?) -> Void) {
        guard began != nil, last > 0.2 else { writer.cancelWriting(); try? FileManager.default.removeItem(at: url); done(nil); return }
        input.markAsFinished(); audio?.markAsFinished()
        writer.finishWriting { done(self.writer.status == .completed ? self.url : nil) }
    }
}

/// Makes a clip handed over by a Camdwell server into an ordinary video file: the pictures exactly as they are, the
/// sound as AAC, and everything laid out the way Photos and other apps expect. (The server sends its recording as it
/// keeps it: in pieces, and with a camera's own sound, which may be a kind few players know.)
enum ClipTidy {
    /// Returns false when the file could not be made; the one the server sent is then still there to use.
    static func ordinary(_ src: URL, to dest: URL) async -> Bool {
        let asset = AVURLAsset(url: src)
        guard let tracks = try? await asset.load(.tracks), let video = tracks.first(where: { $0.mediaType == .video }),
              let vf = try? await video.load(.formatDescriptions).first, let reader = try? AVAssetReader(asset: asset) else { return false }
        try? FileManager.default.removeItem(at: dest)
        guard let writer = try? AVAssetWriter(outputURL: dest, fileType: .mp4) else { return false }
        writer.shouldOptimizeForNetworkUse = true
        var pairs = [(AVAssetReaderTrackOutput, AVAssetWriterInput)]()
        let vo = AVAssetReaderTrackOutput(track: video, outputSettings: nil)
        vo.alwaysCopiesSampleData = false
        let vi = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: vf)
        guard reader.canAdd(vo), writer.canAdd(vi) else { return false }
        reader.add(vo); writer.add(vi); pairs.append((vo, vi))
        if let sound = tracks.first(where: { $0.mediaType == .audio }), let af = try? await sound.load(.formatDescriptions).first {
            // sound that is AAC already goes across untouched; anything else is made AAC, as a saved live video's is
            let aac = CMFormatDescriptionGetMediaSubType(af) == kAudioFormatMPEG4AAC
            let ao = AVAssetReaderTrackOutput(track: sound, outputSettings: aac ? nil : [AVFormatIDKey: kAudioFormatLinearPCM])
            let ai = aac ? AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: af)
                : AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000])
            if reader.canAdd(ao), writer.canAdd(ai) { reader.add(ao); writer.add(ai); pairs.append((ao, ai)) }
        }
        guard reader.startReading(), writer.startWriting() else { return false }
        writer.startSession(atSourceTime: .zero)
        await withTaskGroup(of: Void.self) { group in
            for (i, pair) in pairs.enumerated() {
                group.addTask {
                    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                        let (out, input) = pair
                        input.requestMediaDataWhenReady(on: DispatchQueue(label: "clip tidy \(i)")) {
                            while input.isReadyForMoreMediaData {
                                guard reader.status == .reading, let sb = out.copyNextSampleBuffer(), input.append(sb) else { input.markAsFinished(); done.resume(); return }
                            }
                        }
                    }
                }
            }
        }
        guard reader.status == .completed else { writer.cancelWriting(); try? FileManager.default.removeItem(at: dest); return false }
        await writer.finishWriting()
        if writer.status != .completed { try? FileManager.default.removeItem(at: dest) }
        return writer.status == .completed
    }
}

/// Saving into the Photos library. Only permission to add is asked for: Camdwell never reads the library.
enum PhotoShelf {
    /// When a snapshot or a video was last being saved: the rating request keeps away for a while after it. Kept, so
    /// that it holds when the app is opened again within that while.
    @MainActor static var savedAt: Date? {
        get { UserDefaults.standard.object(forKey: "lastSaved") as? Date }
        set { UserDefaults.standard.set(newValue, forKey: "lastSaved") }
    }
    static func save(image: UIImage? = nil, video: URL? = nil, _ done: @escaping (String) -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async { done("Camdwell is not allowed to add to Photos. Allow it in Settings, Privacy & Security, Photos.") }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                if let image { PHAssetChangeRequest.creationRequestForAsset(from: image) }
                if let video { PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: video) }
            }) { ok, error in
                DispatchQueue.main.async { if ok { savedAt = Date() }; done(ok ? "Saved to Photos." : "Photos would not take it: \(error?.localizedDescription ?? "unknown reason").") }
            }
        }
    }
}

/// The system's share sheet, for sending a picture or a video anywhere the device can send one.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ c: UIActivityViewController, context: Context) {}
}

/// What is being shared, wrapped so a sheet can be opened for it.
struct Shared: Identifiable { let id = UUID(); let items: [Any] }

/// Snapshot, save a video, share: the row under a camera's large picture.
struct CaptureRow: View {
    let cam: SavedCamera
    @ObservedObject var player: LivePlayer
    /// A recording held still: its picture can still be taken as a snapshot.
    var paused = false
    /// How fast a recording is playing. A video is saved as it plays, so only at plain speed.
    var speed = 1.0
    /// Tells this row's claim on `LivePlayer.interrupted` from the next camera's, which appears before this one goes.
    @State private var mine = UUID()
    @State private var note = ""
    @State private var sharing: Shared?
    @State private var lastClip: URL?
    @State private var busy = false

    var body: some View {
        VStack(spacing: 8) {
            // with very large text the words give way to the pictures alone, and are still read out
            ViewThatFits(in: .horizontal) {
                row(words: true)
                row(words: false)
            }
            // a video being saved can always be stopped, also when the picture has just dropped
            .buttonStyle(.bordered).font(.footnote).disabled(busy || (player.clipSeconds == nil && !(paused || player.live || Players.wall[cam.id]?.live == true)))
            if !note.isEmpty { Text(note).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
        }
        .padding(12).background(.white.opacity(0.07), in: .rect(cornerRadius: 14))
        .sheet(item: $sharing) { s in ShareSheet(items: s.items) }
        .onAppear {
            // a video that ends by itself (ten minutes, or the picture changed) is still saved
            LivePlayer.interruptedFor = mine
            LivePlayer.interrupted = { url in
                guard let url else { note = "The video ended before anything was saved."; return }
                lastClip = url
                PhotoShelf.save(video: url) { note = "The video ended by itself. " + $0 }
            }
        }
        // a swipe to the next camera shows its row before this one goes: only this row's own claim is given up
        .onDisappear { if LivePlayer.interruptedFor == mine { LivePlayer.interrupted = nil; LivePlayer.interruptedFor = nil } }
    }

    @ViewBuilder private func mark(_ title: String, _ icon: String, _ words: Bool) -> some View {
        if words { Label(title, systemImage: icon).lineLimit(1).fixedSize().frame(maxWidth: .infinity, minHeight: 34) }
        else { Image(systemName: icon).font(.body).frame(maxWidth: .infinity, minHeight: 34).accessibilityLabel(title) }
    }

    private func row(words: Bool) -> some View {
        HStack(spacing: 8) {
            Button { snap(share: false) } label: { mark("Snapshot", "camera", words) }
                .accessibilityHint("Saves the picture on screen to Photos")
            if let t = player.clipSeconds {
                Button { stop() } label: { mark(String(format: "Stop %d:%02d", Int(t) / 60, Int(t) % 60), "stop.circle.fill", words) }
                    .tint(.red).accessibilityLabel("Stop and save the video to Photos")
            } else {
                Button {
                    if speed != 1 { note = "A video is saved at 1× only. Set the speed back to 1× first."; return }
                    note = "Saving video… Press Stop when you have what you want."; Haptic.tap(); player.startClip()
                } label: { mark("Video", "record.circle", words) }
                    .disabled(!(player.live))
                    .accessibilityLabel("Start saving a video of this camera")
            }
            Menu {
                Button { snap(share: true) } label: { Label("Share a Snapshot", systemImage: "camera") }
                if let u = lastClip { Button { sharing = Shared(items: [u]) } label: { Label("Share the Last Video", systemImage: "film") } }
            } label: { mark("Share", "square.and.arrow.up", words) }
        }
    }

    private func snap(share: Bool) {
        busy = true
        // while the full-quality picture is still on its way, the lighter one the wall tile is showing is taken
        let from = player.live || paused ? player : (Players.wall[cam.id] ?? player)
        from.snapshot { image in
            busy = false
            guard let image else { note = "There is no picture to take yet."; return }
            if share {
                // shared as a file with the camera's name, so it arrives named and as a JPEG
                let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH.mm.ss"
                let name = cam.name.replacingOccurrences(of: "/", with: "-")
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name) \(f.string(from: Date())).jpg")
                if let d = image.jpegData(compressionQuality: 0.9), (try? d.write(to: url)) != nil { sharing = Shared(items: [url]) } else { sharing = Shared(items: [image]) }
            } else {
                Haptic.tap()
                PhotoShelf.save(image: image) { note = $0 }
            }
        }
    }

    private func stop() {
        busy = true; Haptic.tap()
        player.stopClip { url in
            busy = false
            guard let url else { note = "Nothing was saved: the video was stopped before a complete picture arrived."; return }
            lastClip = url
            PhotoShelf.save(video: url) { note = $0 + " Share has it too." }
        }
    }
}

/// A small tap in the hand when something was done: a picture taken, a camera told to move, a purchase made.
enum Haptic {
    static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
}
