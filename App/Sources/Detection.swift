import SwiftUI
import VideoToolbox
import CoreMedia
import CoreImage
import Vision
import CamKit

/// Movement and object detection in the Mac app.
///
/// Each camera's complete pictures (about one a second) are decoded by the Mac's own video hardware, shrunk, and
/// compared with how the scene normally looks (see `MotionDetector`). When something moves, Apple's Vision
/// framework is asked whether a person, a cat or a dog is in the picture. Vision runs on the Mac's graphics chip or
/// neural engine by itself; nothing leaves the Mac and no model is downloaded.
final class Detection: ObservableObject {
    static let shared = Detection()

    let events: EventLog
    /// The last three days of events, for the timeline and the Events window. Refreshed when something changes.
    @Published private(set) var recent = [CamEvent]()
    private var watchers = [String: CamWatcher]()
    private let lock = NSLock()
    private var timer: Timer?
    private var refreshQueued = false

    static var on: Bool { UserDefaults.standard.bool(forKey: "detect") }
    static var recognise: Bool { UserDefaults.standard.bool(forKey: "recognise") }
    static var sensitivity: MotionDetector.Sensitivity { MotionDetector.Sensitivity(rawValue: UserDefaults.standard.string(forKey: "sensitivity") ?? "") ?? .medium }
    /// One camera's own setting: "off", "low", "medium", "high", or "" to follow the main one.
    static func level(_ id: String) -> String { UserDefaults.standard.string(forKey: "detect." + id) ?? "" }
    static func setLevel(_ id: String, _ level: String) { if level.isEmpty { UserDefaults.standard.removeObject(forKey: "detect." + id) } else { UserDefaults.standard.set(level, forKey: "detect." + id) } }
    static func sensitivity(_ id: String) -> MotionDetector.Sensitivity { MotionDetector.Sensitivity(rawValue: level(id)) ?? sensitivity }

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Camdwell/Events", isDirectory: true)
        events = EventLog(folder: dir)
        refresh()
        // events point into the recording: when the video they point at has been cleared out, so are they
        timer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in self?.tidy() }
    }

    private func tidy() {
        let days = max(UserDefaults.standard.double(forKey: "recDays"), 1)
        events.drop(before: max(Recorder.shared.start(), Date().timeIntervalSince1970 - days * 86_400))
        refresh()
    }

    /// Called by a wall player for every complete picture its camera sends.
    func keyframe(_ id: String, codec: RTSPClient.Codec, sets: [Data], nals: [Data]) {
        guard Detection.on, Detection.level(id) != "off" else { return }
        lock.lock()
        let w = watchers[id] ?? { let n = CamWatcher(camera: id, owner: self); watchers[id] = n; return n }()
        lock.unlock()
        w.keyframe(codec: codec, sets: sets, nals: nals)
    }

    func forget(camera id: String) {
        lock.lock(); let w = watchers.removeValue(forKey: id); lock.unlock()
        w?.stop()
        events.drop(camera: id)
        refresh()
    }

    func wipe() { events.wipe(); refresh() }

    /// Tells the windows that the list changed (at most a few times a second).
    func refresh() {
        lock.lock(); let queued = refreshQueued; refreshQueued = true; lock.unlock()
        guard !queued else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in
            lock.lock(); refreshQueued = false; lock.unlock()
            let now = Date().timeIntervalSince1970
            recent = events.list(from: now - 3 * 86_400, to: now + 60, limit: 2000)
        }
    }
}

/// Watches one camera.
private final class CamWatcher {
    private let camera: String
    private unowned let owner: Detection
    private let q: DispatchQueue
    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private var paramsKey = 0
    private var size = (0, 0)
    private var motion: MotionDetector?
    private let tracker: EventTracker
    private var lastFed = 0.0
    private var looks = 0
    private var lastLook = 0.0
    private var busy = false
    private static let ci = CIContext(options: [.cacheIntermediates: false])

    init(camera: String, owner: Detection) {
        self.camera = camera; self.owner = owner
        q = DispatchQueue(label: "watch." + camera, qos: .utility)
        tracker = EventTracker(camera: camera)
    }

    func keyframe(codec: RTSPClient.Codec, sets: [Data], nals: [Data]) {
        let now = Date().timeIntervalSince1970
        q.async { [self] in
            guard now - lastFed >= 0.9, !busy else { return }           // one picture a second is plenty
            lastFed = now
            var h = Hasher(); h.combine(codec.rawValue); h.combine(sets)
            let key = h.finalize()
            if session == nil || key != paramsKey { guard open(codec, sets, key) else { return } }
            guard let session, let format, let sb = LivePlayer.sample(nals, key: true, format) else { return }
            var image: CVPixelBuffer?
            VTDecompressionSessionDecodeFrame(session, sampleBuffer: sb, flags: [], infoFlagsOut: nil) { status, _, buf, _, _ in if status == noErr { image = buf } }
            VTDecompressionSessionWaitForAsynchronousFrames(session)
            guard let pb = image else { return }
            look(pb, at: now)
        }
    }

    func stop() {
        q.async { [self] in
            if let s = session { VTDecompressionSessionInvalidate(s) }
            session = nil
            if let e = tracker.finish(at: Date().timeIntervalSince1970) { owner.events.put(e); owner.refresh() }
        }
    }

    private func open(_ codec: RTSPClient.Codec, _ sets: [Data], _ key: Int) -> Bool {
        if let s = session { VTDecompressionSessionInvalidate(s) }
        session = nil
        guard let fmt = LivePlayer.describe(codec, sets) else { return false }
        let d = CMVideoFormatDescriptionGetDimensions(fmt)
        guard d.width > 0, d.height > 0 else { return false }
        // the decoder hands back a picture already shrunk to 640 wide, brightness and colour in separate planes
        let w = 640, h = max(2, Int((Double(d.height) / Double(d.width) * 640 / 2).rounded()) * 2)
        let attrs: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelBufferWidthKey: w, kCVPixelBufferHeightKey: h]
        var s: VTDecompressionSession?
        guard VTDecompressionSessionCreate(allocator: nil, formatDescription: fmt, decoderSpecification: nil, imageBufferAttributes: attrs as CFDictionary,
                                           outputCallback: nil, decompressionSessionOut: &s) == noErr, let s else { return false }
        session = s; format = fmt; paramsKey = key; size = (w, h)
        motion = MotionDetector(width: w / 4, height: h / 4, sensitivity: Detection.sensitivity(camera))
        return true
    }

    private func look(_ pb: CVPixelBuffer, at now: Double) {
        guard let motion else { return }
        motion.sensitivity = Detection.sensitivity(camera)
        let gw = motion.width, gh = motion.height
        var grey = [UInt8](repeating: 0, count: gw * gh)
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        if let base = CVPixelBufferGetBaseAddressOfPlane(pb, 0) {
            let stride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0), pw = CVPixelBufferGetWidthOfPlane(pb, 0), ph = CVPixelBufferGetHeightOfPlane(pb, 0)
            let p = base.assumingMemoryBound(to: UInt8.self)
            for y in 0..<gh {
                let sy = min(y * 4 + 1, ph - 1)
                for x in 0..<gw { grey[y * gw + x] = p[sy * stride + min(x * 4 + 1, pw - 1)] }
            }
        }
        CVPixelBufferUnlockBaseAddress(pb, .readOnly)
        let reading = grey.withUnsafeBufferPointer { motion.feed($0) }
        switch tracker.feed(reading, at: now) {
        case .began(var e):
            looks = 0
            if let j = jpeg(pb), owner.events.picture(e.id, j) { e.hasPicture = true }
            keep(e)
            recognise(e.id, pb, now)
        case .grew(let e):
            keep(e)
            if looks < 4, now - lastLook > 2.5 { recognise(e.id, pb, now) }          // a clearer look as the thing comes further into view
        case .ended(let e): keep(e)
        case .none: break
        }
    }

    private func keep(_ e: CamEvent) {
        var e = e
        if let old = owner.events.list(from: e.start - 1, to: e.end + 1, camera: camera).last(where: { $0.id == e.id }) {
            e.hasPicture = e.hasPicture || old.hasPicture
            for (k, v) in old.labels { e.labels[k] = max(e.labels[k] ?? 0, v) }
        }
        owner.events.put(e)
        owner.refresh()
    }

    private func jpeg(_ pb: CVPixelBuffer) -> Data? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CamWatcher.ci.jpegRepresentation(of: CIImage(cvPixelBuffer: pb), colorSpace: space, options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.7])
    }

    /// Asks Vision what is in the picture. People, cats and dogs are what it can name without any model being added.
    private func recognise(_ id: String, _ pb: CVPixelBuffer, _ now: Double) {
        guard Detection.recognise else { return }
        looks += 1; lastLook = now; busy = true
        defer { busy = false }
        let people = VNDetectHumanRectanglesRequest(), animals = VNRecognizeAnimalsRequest()
        guard (try? VNImageRequestHandler(cvPixelBuffer: pb, options: [:]).perform([people, animals])) != nil else { return }
        var found = [String: Double]()
        for o in people.results ?? [] where o.confidence >= 0.5 { found["person"] = max(found["person"] ?? 0, Double(o.confidence)) }
        for o in animals.results ?? [] {
            for l in o.labels where l.confidence >= 0.5 { let n = l.identifier.lowercased(); found[n] = max(found[n] ?? 0, Double(l.confidence)) }
        }
        guard !found.isEmpty, var e = owner.events.list(from: 0, to: .greatestFiniteMagnitude, camera: camera).last(where: { $0.id == id }) else { return }
        for (k, v) in found { e.labels[k] = max(e.labels[k] ?? 0, v) }
        owner.events.put(e)
        owner.refresh()
    }
}

// MARK: windows

/// Marks on the timeline where something moved: amber for movement, blue where something was recognised.
struct EventMarks: View {
    @ObservedObject private var det = Detection.shared
    let start: Double
    let span: Double

    var body: some View {
        Canvas { ctx, size in
            for e in det.recent where e.end >= start {
                let x = size.width * CGFloat((e.start - start) / span), w = max(size.width * CGFloat((e.end - e.start) / span), 2)
                ctx.fill(Path(roundedRect: CGRect(x: x, y: 0, width: w, height: size.height), cornerRadius: 1), with: .color(e.labels.isEmpty ? .orange : .blue))
            }
        }
        .allowsHitTesting(false)
    }
}

/// What the cameras saw, newest first. Choosing one shows that camera at that moment.
struct EventsView: View {
    @EnvironmentObject var lib: Library
    @ObservedObject private var det = Detection.shared
    @AppStorage("detect") private var detect = true
    @State private var camera = ""
    @State private var knownOnly = false
    var open: (SavedCamera, CamEvent) -> Void
    var close: () -> Void

    private var shown: [CamEvent] {
        det.recent.reversed().filter { (camera.isEmpty || $0.camera == camera) && (!knownOnly || !$0.labels.isEmpty) }.prefix(300).map { $0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Events").font(.title2.weight(.semibold))
                Spacer()
                Picker("", selection: $camera) {
                    Text("Every camera").tag("")
                    ForEach(lib.cameras) { Text($0.name).tag($0.id.uuidString) }
                }.labelsHidden().frame(width: 190)
                Toggle("Only people and animals", isOn: $knownOnly).toggleStyle(.checkbox)
            }
            Text(detect ? "Movement your cameras saw in the last three days. Click one to watch it." : "Noticing movement is switched off. Turn it on in Settings, under Detection.")
                .font(.callout).foregroundStyle(.secondary)
            List(shown, id: \.id) { e in
                let cam = lib.cameras.first { $0.id.uuidString == e.camera }
                HStack(spacing: 12) {
                    EventPicture(event: e).frame(width: 128, height: 72).clipShape(.rect(cornerRadius: 6))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(cam?.name ?? "A camera that was removed").font(.headline)
                        Text(Date(timeIntervalSince1970: e.start), format: .dateTime.weekday().hour().minute().second()).monospacedDigit().foregroundStyle(.secondary)
                            + Text(" · \(max(1, Int(e.end - e.start))) s").foregroundStyle(.secondary)
                        HStack(spacing: 4) {
                            if e.labels.isEmpty { EventTag(text: "movement", color: .orange) }
                            ForEach(e.labels.sorted { $0.value > $1.value }, id: \.key) { EventTag(text: $0.key, color: .blue) }
                        }
                    }
                    Spacer()
                }
                .contentShape(.rect)
                .onTapGesture { if let cam { open(cam, e) } }
            }
            .overlay { if shown.isEmpty { Text("Nothing yet.").foregroundStyle(.secondary) } }
            HStack { Spacer(); Button("Close") { close() }.keyboardShortcut(.cancelAction) }
        }
        .padding(16)
        .frame(width: 640, height: 560)
    }
}

private struct EventTag: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text).font(.caption.weight(.semibold)).padding(.horizontal, 8).padding(.vertical, 1).background(color, in: .capsule).foregroundStyle(.black)
    }
}

private struct EventPicture: View {
    let event: CamEvent
    var body: some View {
        if event.hasPicture, let img = NSImage(contentsOf: Detection.shared.events.pictureURL(event.id)) {
            Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
        } else { Color.black }
    }
}

struct DetectionSettings: View {
    @AppStorage("detect") private var detect = true
    @AppStorage("recognise") private var recognise = true
    @AppStorage("sensitivity") private var sensitivity = "medium"

    var body: some View {
        Form {
            Section {
                Toggle("Notice movement", isOn: $detect)
                Picker("How easily", selection: $sensitivity) {
                    Text("Only large movement").tag("low"); Text("Normal").tag("medium"); Text("Small movement too").tag("high")
                }.disabled(!detect)
                Text("Each camera is checked about once a second. Movement shows as marks on the timeline and in the Events window, so you do not have to search the recording. Parts of a picture that never keep still (a clock printed on the picture, water, a flag) are learned and ignored.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Toggle("Recognise people, cats and dogs", isOn: $recognise).disabled(!detect)
                Text("When something moves, your Mac looks at the picture and marks the event if it sees a person, a cat or a dog. This is done on this Mac by macOS itself, using its graphics chip. No picture leaves your Mac. It works best where people are seen from the front or the side: a camera looking steeply down on them may not recognise them. Cars and other objects are not recognised yet.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
    }
}
