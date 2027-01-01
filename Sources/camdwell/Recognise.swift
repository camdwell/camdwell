import Foundation
import CamKit
import CamDetect

/// Recognising people, vehicles, cats and dogs with the server's own detector (a YOLOX model, run by ONNX Runtime).
///
/// It is off unless switched on. It adds no decoder: it is handed the pictures the movement detector already has
/// (about one a second per camera), and only those in which something moved. It looks at a square part of the
/// picture around what moved, at its own size or larger, or at the whole picture when most of it moved; and it
/// remembers what it has seen where (`ThingsSeen`), so that a thing is said once it is sure over several looks,
/// and a thing that stands still is said once. There is ONE worker, which looks at
/// one picture at a time. If pictures arrive faster than it can look, the oldest waiting is passed over, so it can
/// never fall behind or pile pictures up in memory. Nothing here is ever waited for by recording or live viewing.
///
/// What it finds becomes events marked `built-in`, kept apart from detections from outside (`outside`): neither
/// joins the other's events, so the two can be compared.
struct RecogniseSettings {
    var on = false
    var not = Set<String>()                 // cameras left out
    var sizes = [String: Double]()          // camera -> how tall a thing must be, as a share of the picture's height
    static let usualSize = 0.05
    func wants(_ camera: String) -> Bool { on && !not.contains(camera) }
}

final class Recogniser {
    enum State: Equatable { case off, fetching, ready, failed(String) }
    /// One picture to look at: `moved` is where in it the movement was (x, y, width, height as shares of the picture).
    struct Job { let camera: String; let rgb: Data; let width: Int; let height: Int; let at: Double; let moved: [Double] }

    private let folder: URL
    private let lock = NSLock()
    private var state = State.off
    private var gen = 0
    private var waiting = [Job]()
    private var busy = false
    private var figures = RecognitionFigures()
    private var problem = ""
    private var version = ""
    private var model = ""                  // the model in use, as a person would name it; empty until the detector is ready
    /// The one worker. The detector, and what is remembered between pictures, are touched only here.
    private let work = DispatchQueue(label: "recognise", qos: .utility)
    private var detector: BuiltInDetector?
    private var things = [String: ThingsSeen]()         // camera -> what it has seen where
    /// At most two event pictures are being made at once.
    let pictures = DispatchSemaphore(value: 2)
    /// How many pictures may wait for the worker.
    static let room = 4

    var settings: () -> RecogniseSettings = { RecogniseSettings() }
    /// Called on the worker with what is to be announced from a picture.
    var overlay: (Job, [Recognition.Seen]) -> Void = { _, _ in }
    var seen: (Job, [Recognition.Seen]) -> Void = { _, _ in }

    init(folder: URL) { self.folder = folder }

    struct Report { let state: State; let figures: RecognitionFigures; let problem: String; let version: String; let model: String }
    var report: Report { lock.lock(); defer { lock.unlock() }; return Report(state: state, figures: figures, problem: problem, version: version, model: model) }

    func made(_ label: String) { lock.lock(); figures.events[label, default: 0] += 1; lock.unlock() }

    /// Brings the detector into line with the settings: fetched and opened when switched on, let go when switched
    /// off. Returns at once; the fetching is done elsewhere. Switching on again after a failure tries again.
    func sync() {
        let on = settings().on
        lock.lock()
        if !on {
            let was = state
            state = .off; gen += 1; waiting = []
            lock.unlock()
            if was != .off { work.async { [self] in detector = nil; things = [:] } }
            return
        }
        if state == .ready || state == .fetching { lock.unlock(); return }
        state = .fetching; gen += 1
        let g = gen
        lock.unlock()
        DispatchQueue.global(qos: .utility).async { [self] in
            let outcome: Result<BuiltInDetector, BuiltInDetector.Failure>
            switch DetectorFiles.ready(folder: folder) {
            case .failure(let f): outcome = .failure(f)
            case .success(let files):
                do { outcome = .success(try BuiltInDetector(library: files.library, model: files.model, threads: 1)) }
                catch { outcome = .failure(.init("The detector could not be started: \(error)")) }
            }
            work.async { [self] in
                lock.lock()
                guard g == gen else { lock.unlock(); return }           // switched off, or on again, meanwhile
                switch outcome {
                case .success(let d):
                    detector = d; version = d.version; state = .ready; problem = ""
                    model = Recogniser.title(named: ProcessInfo.processInfo.environment[DetectorFiles.modelVariable], width: d.shape.width, height: d.shape.height)
                case .failure(let f): detector = nil; model = ""; state = .failed(f.description)
                }
                let now = state, model = model
                lock.unlock()
                if case .failed(let why) = now { log("Recognition is off: " + why) } else { log("Recognition is ready (ONNX Runtime \(version), \(model))") }
            }
        }
    }

    /// What the model in use is called, for the log and for Settings: the usual one by its name, a choice by its name and the size
    /// of picture it takes, and a file the person named by the file's name and that size.
    static func title(named: String?, width: Int, height: Int) -> String {
        let key = (named ?? "").trimmingCharacters(in: .whitespaces)
        if key.isEmpty { return "YOLOX-Tiny" }
        let known = ["yolox-tiny": "YOLOX-Tiny", "yolox-s": "YOLOX-S"]
        return "\(known[key.lowercased()] ?? URL(fileURLWithPath: key).lastPathComponent), \(width) x \(height)"
    }

    /// Hands over one picture in which something moved. Returns at once, whatever the detector is doing.
    func offer(camera: String, rgb: Data, width: Int, height: Int, at: Double, moved: [Double]) {
        guard settings().wants(camera) else { return }
        lock.lock(); defer { lock.unlock() }
        guard state == .ready else { return }
        waiting.append(Job(camera: camera, rgb: rgb, width: width, height: height, at: at, moved: moved))
        if waiting.count > Recogniser.room { waiting.removeFirst(waiting.count - Recogniser.room); figures.dropped += 1 }
        if !busy { busy = true; work.async { [self] in drain() } }
    }

    private func drain() {
        while true {
            lock.lock()
            guard state == .ready, !waiting.isEmpty else { busy = false; lock.unlock(); return }
            let job = waiting.removeFirst()
            lock.unlock()
            let began = DispatchTime.now().uptimeNanoseconds
            look(job)
            // as long a rest as the look took: recognising never has more than half of one core, however much moves
            usleep(UInt32(min(max((DispatchTime.now().uptimeNanoseconds - began) / 1000, 5_000), 500_000)))
        }
    }

    private func look(_ job: Job) {
        let s = settings()
        guard s.wants(job.camera), let detector else { return }
        let began = DispatchTime.now().uptimeNanoseconds
        // a square around what moved, at its own size or larger; the whole picture when too much of it moved
        let region = Recognition.region(moved: job.moved, width: job.width, height: job.height)
        let view = region?.shares(width: job.width, height: job.height) ?? [0, 0, 1, 1]
        var seenHere = things[job.camera] ?? ThingsSeen()
        let boxes: [Recognition.Thing]
        do { boxes = try detector.look(rgb: job.rgb, width: job.width, height: job.height, region: region, minScore: seenHere.rules.floor) }
        catch { lock.lock(); problem = "\(error)"; lock.unlock(); return }
        let ms = Double(DispatchTime.now().uptimeNanoseconds - began) / 1e6
        let found = Recognition.found(boxes, minScore: seenHere.rules.floor, minHeight: s.sizes[job.camera] ?? RecogniseSettings.usualSize, width: job.width, height: job.height, view: view)
        overlay(job, found.filter { $0.score >= 0.5 })
        // what is news, and what is the same thing still standing where it stood
        let outcome = seenHere.look(found, view: view, at: job.at, aspect: Double(job.width) / Double(job.height))
        if things.count > 2000 { things = [:] }                         // cameras long gone are not remembered for ever
        things[job.camera] = seenHere
        lock.lock(); figures.looked += 1; figures.ms += ms; figures.still += outcome.still; problem = ""; lock.unlock()
        if !outcome.new.isEmpty { seen(job, outcome.new) }
    }
}

extension Server {
    var recognition: RecogniseSettings {
        let s = store.current()
        return RecogniseSettings(on: s.recognise ?? false, not: Set(s.recogniseNot ?? []), sizes: s.recogniseSize ?? [:])
    }

    /// What the detector announces from one picture becomes events: an event of the detector's own already going on
    /// that camera (it ended within the last 15 seconds, and began less than ten minutes ago) gains the label and
    /// goes on; otherwise one begins. Whether a thing is news at all was decided before this (`ThingsSeen`): a
    /// thing that stands still is announced once, a thing on the move again at each look, which is what keeps its
    /// event going. Events from outside and plain movement are never joined.
    /// Runs on the detector's worker. No other address is told and nothing else is set off.
    func builtInSeen(_ job: Recogniser.Job, _ seen: [Recognition.Seen]) {
        let now = job.at, camera = job.camera
        // a camera removed, or made view-only, a moment ago makes no more events
        guard store.all().contains(where: { $0.id == camera && !($0.liveOnly ?? false) }) else { return }
        var pictured = Set<String>()
        for s in seen {
            var e: CamEvent
            if let going = events.list(from: now - 15, to: now + 1, camera: camera).last(where: { $0.source == CamEvent.builtIn && $0.end >= now - 15 && now - $0.start < 600 }),
               let joined = events.update(going.id, { e in e.end = max(e.end, now); e.labels[s.label] = max(e.labels[s.label] ?? 0, s.score) }) {
                e = joined
            } else {
                e = CamEvent(id: randomHex(8), camera: camera, start: now, end: now, peak: 0, labels: [s.label: s.score], source: CamEvent.builtIn, box: s.box)
                events.merge(e)
                recogniser.made(s.label)                                  // counted when an event begins, not each time one grows
            }
            if !e.hasPicture, pictured.insert(e.id).inserted { builtInPicture(e.id, job, seen) }      // also an event that went without one when it began
        }
    }

    /// The picture the detector looked at, with the edge of each thing drawn on it, kept as the event's picture.
    private func builtInPicture(_ id: String, _ job: Recogniser.Job, _ seen: [Recognition.Seen]) {
        guard recogniser.pictures.wait(timeout: .now()) == .success else { return }      // already two being made: this one goes without
        let desk = recogniser, log = events
        DispatchQueue.global(qos: .utility).async {
            defer { desk.pictures.signal() }
            var rgb = [UInt8](job.rgb)
            for s in seen { Recognition.outline(&rgb, width: job.width, height: job.height, box: s.box) }
            guard let j = FFmpeg.jpeg(rgb: Data(rgb), width: job.width, height: job.height), log.picture(id, j) else { return }
            // the event may have aged out meanwhile: then its picture goes too, rather than lie about on disk
            if log.update(id, { $0.hasPicture = true }) == nil { try? FileManager.default.removeItem(at: log.pictureURL(id)) }
        }
    }

    /// For the settings page: whether it is on, what state it is in, and each camera's part in it.
    func recogniseJSON() -> [String: Any] {
        let s = recognition, r = recogniser.report
        var state = "off", reason = ""
        switch r.state {
        case .off: break
        case .fetching: state = "fetching"
        case .ready: state = "ready"
        case .failed(let why): state = "failed"; reason = why
        }
        return ["on": s.on, "state": state, "reason": reason, "problem": r.problem, "library": r.version, "model": r.model,
                "looked": r.figures.looked, "dropped": r.figures.dropped, "still": r.figures.still, "ms": (r.figures.average * 10).rounded() / 10, "events": r.figures.events,
                "cameras": store.all().filter { !($0.liveOnly ?? false) }.map { c in
                    ["id": c.id, "name": c.name, "on": !s.not.contains(c.id), "size": s.sizes[c.id] ?? RecogniseSettings.usualSize] as [String: Any] }]
    }

    /// Changes from the settings page: {"recognise": true or false}, {"recogniseCamera": id, "look": true or false}
    /// and {"recogniseCamera": id, "size": 0.01...0.9}. Returns what is wrong with the request, if anything.
    func recognisePOST(_ b: [String: Any]) -> String? {
        if let v = b["recognise"] { guard v is Bool else { return "Recognising is switched on or off." } }
        if let id = b["recogniseCamera"] as? String {
            guard store.all().contains(where: { $0.id == id && !($0.liveOnly ?? false) }) else { return "That camera is not here, or is only watched." }
            if let v = b["look"] { guard v is Bool else { return "A camera is looked at or it is not." } }
            if let v = b["size"] { guard let n = v as? Double, (0.01...0.9).contains(n) else { return "The smallest size is between 1 and 90 percent of the picture's height." } }
            store.updateSettings { s in
                if let on = b["look"] as? Bool { var not = Set(s.recogniseNot ?? []); if on { not.remove(id) } else { not.insert(id) }; s.recogniseNot = not.isEmpty ? nil : not.sorted() }
                if let n = b["size"] as? Double { var z = s.recogniseSize ?? [:]; z[id] = n == RecogniseSettings.usualSize ? nil : n; s.recogniseSize = z.isEmpty ? nil : z }
            }
        }
        if let on = b["recognise"] as? Bool {
            store.updateSettings { $0.recognise = on ? true : nil }
            recogniser.sync()
        }
        return nil
    }
}
