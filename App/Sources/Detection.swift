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
/// One row of the Events window: movement this Mac noticed, or an event a paired Camdwell server keeps.
struct EventRow: Identifiable {
    let id: String
    /// The camera on this Mac; nil for one that has been removed.
    let camera: UUID?
    let start: Double
    let end: Double
    let labels: [String: Double]
    let hasPicture: Bool
    /// This Mac's own event; nil for a server's.
    var mac: CamEvent? = nil
    /// The server that keeps the event, and the event's name there; nil for this Mac's own.
    var server: String? = nil
    var serverEvent = ""
}

/// What the cameras saw in the last three days: movement this Mac noticed in what it records, and the events kept
/// by a Camdwell server it is paired with (as in Recent Events on the iPhone). A click plays the moment.
struct EventsView: View {
    @EnvironmentObject var lib: Library
    @ObservedObject private var det = Detection.shared
    @AppStorage("detect") private var detect = true
    @State private var camera = ""
    @State private var knownOnly = false
    /// The paired servers' events, whether they are being asked for, and what to say when a server did not answer.
    @State private var kept = [EventRow]()
    @State private var loading = false
    @State private var note = ""
    @State private var request = 0
    var open: (SavedCamera, CamEvent) -> Void
    /// Shows a camera playing its server's recording from a moment.
    var openServer: (SavedCamera, Date) -> Void = { _, _ in }
    var close: () -> Void

    /// The cameras whose recording a paired Camdwell server keeps, with the server and their name there.
    private var paired: [(camera: SavedCamera, base: String, id: String)] {
        lib.cameras.filter { !lib.locked($0) }.compactMap { cam in lib.lookBackServer(cam).map { (cam, $0.base, $0.id) } }
    }

    private var shown: [EventRow] {
        let mine = det.recent.map { e in
            EventRow(id: "mac " + e.id, camera: UUID(uuidString: e.camera), start: e.start, end: e.end, labels: e.labels, hasPicture: e.hasPicture, mac: e)
        }
        return (mine + kept).filter { (camera.isEmpty || $0.camera?.uuidString == camera) && (!knownOnly || !$0.labels.isEmpty) }
            .sorted { $0.start > $1.start }.prefix(300).map { $0 }
    }

    private var words: String {
        if paired.isEmpty {
            return detect ? "Movement your cameras saw in the last three days. Click one to watch it." : "Noticing movement is switched off. Turn it on in Settings, under Detection."
        }
        return detect ? "Movement your cameras saw in the last three days, on this Mac and on your Camdwell server. Click one to watch it."
            : "Movement your Camdwell server saw in the last three days. Click one to watch it. Noticing movement on this Mac is switched off in Settings, under Detection."
    }

    var body: some View {
        // (worked out once each time the window is drawn: both go through every camera or event)
        let rows = shown, servers = !paired.isEmpty
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Events").font(.title2.weight(.semibold))
                Spacer()
                if servers {
                    if loading { ProgressView().controlSize(.small) }
                    Button { load() } label: { Image(systemName: "arrow.clockwise") }.disabled(loading)
                        .help("Ask your Camdwell server for its events again").accessibilityLabel("Refresh the server's events")
                }
                Picker("", selection: $camera) {
                    Text("Every camera").tag("")
                    ForEach(lib.cameras) { Text($0.name).tag($0.id.uuidString) }
                }.labelsHidden().frame(width: 190).accessibilityLabel("Show events of")
                Toggle("Only people and animals", isOn: $knownOnly).toggleStyle(.checkbox)
            }
            Text(words).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !note.isEmpty { Label(note, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.yellow).fixedSize(horizontal: false, vertical: true) }
            List(rows) { e in
                let cam = lib.cameras.first { $0.id == e.camera }
                // where it was seen is said once a server is paired: until then there is only this Mac
                let place = !servers ? "" : e.server == nil ? "on this Mac" : "on your Camdwell server"
                let length = max(1, Int(e.end - e.start))
                Button {
                    guard let cam else { return }
                    if let m = e.mac { open(cam, m) } else { openServer(cam, Date(timeIntervalSince1970: e.start)) }
                } label: {
                    HStack(spacing: 12) {
                        Group {
                            if let m = e.mac, m.hasPicture { EventPicture(event: m) }
                            else if e.mac == nil, e.hasPicture, let base = e.server { ServerEventPicture(base: base, id: e.serverEvent) }
                            else { ZStack { Color(white: 0.16); Image(systemName: "photo").font(.title2).foregroundStyle(.white.opacity(0.35)) } }      // no picture was kept
                        }
                        .frame(width: 128, height: 72).clipShape(.rect(cornerRadius: 6)).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(cam?.name ?? "A camera that was removed").font(.headline)
                            Text(Date(timeIntervalSince1970: e.start), format: .dateTime.weekday().hour().minute().second()).monospacedDigit().foregroundStyle(.secondary)
                                + Text(" · \(length) s").foregroundStyle(.secondary)
                                + Text(place.isEmpty ? "" : " · " + place).foregroundStyle(.secondary)
                            HStack(spacing: 4) {
                                if e.labels.isEmpty { EventTag(text: "movement", color: .orange) }
                                ForEach(e.labels.sorted { $0.value > $1.value }, id: \.key) { EventTag(text: $0.key, color: .blue) }
                            }
                        }
                        Spacer()
                        if cam != nil { Image(systemName: "play.circle").font(.title2).foregroundStyle(.secondary).accessibilityHidden(true) }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain).disabled(cam == nil)
                .help(cam == nil ? "This camera is no longer in Camdwell" : "Watch this event")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(EventsView.spoken(camera: cam?.name, start: e.start, seconds: length, labels: e.labels, place: place))
                .accessibilityHint(cam == nil ? "" : "Plays the event.")
            }
            .overlay { if rows.isEmpty { Text(loading ? "Asking your Camdwell server…" : !note.isEmpty ? "" : servers ? "No events were found in the last three days." : "Nothing yet.").foregroundStyle(.secondary) } }
            HStack { Spacer(); Button("Close") { close() }.keyboardShortcut(.cancelAction) }
        }
        .padding(16)
        .frame(width: 640, height: 560)
        .task { load() }
    }

    /// Asks every paired server for the events of the last three days. Off the main thread: it waits on the network.
    private func load() {
        let cameras = paired
        guard !loading, !cameras.isEmpty else { return }
        request += 1
        let mine = request
        loading = true; note = ""
        let from = Int(Date().addingTimeInterval(-3 * 86_400).timeIntervalSince1970), to = Int(Date().timeIntervalSince1970 + 60)
        DispatchQueue.global(qos: .userInitiated).async {
            var rows = [EventRow](), failed = [String]()
            for (base, members) in Dictionary(grouping: cameras, by: \.base) {
                let r = ServerLink.shared.call(base, "/api/events?from=\(from)&to=\(to)")
                guard r.status == 200 else { failed.append(URL(string: base)?.host ?? base); continue }
                let local = Dictionary(members.map { ($0.id, $0.camera.id) }, uniquingKeysWith: { first, _ in first })
                rows += EventsView.rows(r.json, server: base, cameras: local)
            }
            rows.sort { $0.start > $1.start }
            rows = Array(rows.prefix(300))
            let said = failed.isEmpty ? "" : "Could not get events from your Camdwell server (" + failed.sorted().joined(separator: ", ") + "). Check that it can be reached, or update it."
            DispatchQueue.main.async {
                guard request == mine else { return }
                kept = rows; note = said; loading = false
                #if DEVTOOLS
                print("dev: events mac=\(det.recent.count) server=\(rows.count) pictures=\(rows.filter(\.hasPicture).count) labelled=\(rows.filter { !$0.labels.isEmpty }.count) note=\(said)"); fflush(stdout)
                if CommandLine.arguments.contains("--dev-events-open"), let e = rows.first, let cam = lib.cameras.first(where: { $0.id == e.camera }) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4) { print("dev: events open \(cam.name) at \(Int(e.start))"); fflush(stdout); openServer(cam, Date(timeIntervalSince1970: e.start)) }
                }
                #endif
            }
        }
    }

    /// A row as VoiceOver says it: "Yard, Thursday 14:32:05, 12 seconds, person, on your Camdwell server".
    static func spoken(camera: String?, start: Double, seconds: Int, labels: [String: Double], place: String) -> String {
        let when = Date(timeIntervalSince1970: start).formatted(.dateTime.weekday(.wide).hour().minute().second())
        let what = labels.isEmpty ? "movement" : labels.sorted { $0.value > $1.value }.map(\.key).joined(separator: ", ")
        return [camera ?? "A camera that was removed", when, "\(seconds) second\(seconds == 1 ? "" : "s")", what, place].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// A server's answer to `/api/events` as rows. `cameras`: the camera on this Mac for each of the server's names.
    /// An event of a camera this Mac does not have, or one whose name is not the sixteen hex digits a server gives
    /// (it goes into the address its picture is asked from), is left out.
    static func rows(_ json: [String: Any], server base: String, cameras: [String: UUID]) -> [EventRow] {
        (json["events"] as? [[String: Any]] ?? []).compactMap { raw in
            guard let id = raw["id"] as? String, id.count == 16, id.allSatisfy(\.isHexDigit),
                  let cam = (raw["camera"] as? String).flatMap({ cameras[$0] }),
                  let start = (raw["start"] as? NSNumber)?.doubleValue, let end = (raw["end"] as? NSNumber)?.doubleValue, end >= start else { return nil }
            let labels = (raw["labels"] as? [String: NSNumber] ?? [:]).mapValues(\.doubleValue)
            return EventRow(id: base + " " + id, camera: cam, start: start, end: end, labels: labels, hasPicture: raw["picture"] as? Bool == true, server: base, serverEvent: id)
        }
    }
}

/// The pictures of a server's events already fetched, and the few requests for more that run at a time.
private enum ServerEventPictures {
    /// Small pictures, a bounded number of them: the list is scrolled through, not kept.
    static let cache: NSCache<NSString, NSImage> = { let c = NSCache<NSString, NSImage>(); c.countLimit = 200; return c }()
    private static let work: OperationQueue = { let q = OperationQueue(); q.maxConcurrentOperationCount = 4; q.qualityOfService = .utility; return q }()
    private final class Gone: @unchecked Sendable {
        private let lock = NSLock(); private var gone = false
        var yes: Bool { get { lock.lock(); defer { lock.unlock() }; return gone } set { lock.lock(); gone = newValue; lock.unlock() } }
    }

    /// One event's picture. The request waits for the network, so it runs on a queue of its own (four at a time), and
    /// one whose row has scrolled away before its turn is not sent at all.
    static func fetch(_ base: String, _ id: String) async -> Data? {
        let gone = Gone()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<Data?, Never>) in
                work.addOperation { done.resume(returning: gone.yes ? nil : ServerLink.shared.image(base, "/event/\(id).jpg")) }
            }
        } onCancel: { gone.yes = true }
    }
}

private struct ServerEventPicture: View {
    let base: String
    let id: String
    @State private var image: NSImage?
    var body: some View {
        ZStack {
            Color.black
            if let image { Image(nsImage: image).resizable().aspectRatio(contentMode: .fill) }
        }
        .task(id: base + " " + id) {
            let key = "\(base) \(id)" as NSString
            if let had = ServerEventPictures.cache.object(forKey: key) { image = had; return }
            image = nil
            guard let d = await ServerEventPictures.fetch(base, id), let got = NSImage(data: d) else { return }
            ServerEventPictures.cache.setObject(got, forKey: key)
            if !Task.isCancelled { image = got }
        }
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
