import Foundation

/// Whether a Camdwell server is doing its job, judged on plain values so that each fault can be tested by itself.
/// The server gathers the facts and does the telling (camdwell/Health.swift).

/// One signed-in browser or app. It ends thirty days after it began, whether or not it was used.
public struct Login: Codable, Equatable {
    public var token: String
    public var made: Double
    public var viewer: Bool? = nil             // nil = the owner
    public init(token: String, made: Double, viewer: Bool? = nil) { self.token = token; self.made = made; self.viewer = viewer }

    public static let life = 30.0 * 86_400
    /// A sign-in made "in the future" (the clock was set back since) is not kept alive by that.
    public func alive(at now: Double) -> Bool { now - made < Login.life && made < now + 86_400 }

    /// The list with one more: the ended ones gone, and no more than forty of either kind, so that someone holding
    /// only the watching password cannot push the owner's sign-ins out by signing in again and again.
    public static func adding(_ new: Login, to list: [Login], at now: Double) -> [Login] {
        var out = list.filter { $0.alive(at: now) } + [new]
        for viewer in [false, true] {
            let mine = out.indices.filter { (out[$0].viewer ?? false) == viewer }
            if mine.count > 40 { let drop = Set(mine.prefix(mine.count - 40)); out = out.indices.filter { !drop.contains($0) }.map { out[$0] } }
        }
        return out
    }
}

/// What the server knows of itself at one moment.
public struct HealthFacts {
    public struct Cam {
        public var id: String, name: String
        public var live: Bool                  // its picture is arriving
        public var status: String
        public var expectsContinuous = true
        public var recLastWrite = 0.0          // when a picture of it last reached the recording
        public var recDropped = 0, recErrors = 0
        public var full = false                // chosen for full-quality recording
        public var fullStatus = ""
        public var fullLastWrite = 0.0
        public var recPauses = 0, fullPauses = 0, sourceJumps = 0, hevcBreaks = 0, shortFiles = 0
        public var fullDropped = 0, fullErrors = 0
        public init(id: String, name: String, live: Bool, status: String) { self.id = id; self.name = name; self.live = live; self.status = status }
    }
    public struct Disk {
        public var on = false                  // this kind of recording is switched on
        public var available = false           // and its folder is there to write to
        public var notice = ""
        public var free: Int64 = 0, total: Int64 = 0, reserve: Int64 = 0
        public init(on: Bool = false, available: Bool = false, notice: String = "", free: Int64 = 0, total: Int64 = 0, reserve: Int64 = 0) {
            self.on = on; self.available = available; self.notice = notice; self.free = free; self.total = total; self.reserve = reserve
        }
    }
    public var now: Double
    public var started: Double
    public var cams = [Cam]()                  // the cameras the server watches all the time (not the view-only ones)
    public var rec = Disk()
    public var full = Disk()
    public var recognition: RecognitionFigures? = nil      // the server's own detector, while it is switched on
    public init(now: Double, started: Double) { self.now = now; self.started = started }
}

/// One thing that is wrong.
public struct Problem: Equatable, Codable {
    public enum Kind: String, Codable { case cameraOffline = "camera-offline", recordingStopped = "recording-stopped", diskFull = "disk-full", shareMissing = "share-missing" }
    public let key: String                     // the same fault has the same key for as long as it lasts
    public let kind: Kind
    public let camera: String                  // its name, or "" when the fault is not one camera's
    public let text: String
    public init(key: String, kind: Kind, camera: String, text: String) { self.key = key; self.kind = kind; self.camera = camera; self.text = text }
    /// How long it must last before anyone is told: a camera that reconnects, or a share away for a moment, is not news.
    public var grace: Double {
        switch kind {
        case .cameraOffline: return 180
        case .recordingStopped: return 60       // on top of the two minutes without a write that make it one
        case .shareMissing: return 60
        case .diskFull: return 300
        }
    }
    public var json: [String: Any] { ["kind": kind.rawValue, "camera": camera, "text": text] }
}

public enum HealthJudge {
    /// How long without a write, while pictures should be arriving, means the recording has stopped.
    public static let quiet = 120.0

    public static func problems(_ f: HealthFacts) -> [Problem] {
        var out = [Problem]()
        func gb(_ b: Int64) -> String { String(format: "%.1f GB", Double(b) / 1e9) }
        // The folders first: a recording that cannot be written is one fault, not one per camera.
        for (name, key, d) in [("recording", "rec", f.rec), ("full-quality recording", "full", f.full)] where d.on {
            if !d.available {
                out.append(Problem(key: "share:" + key, kind: .shareMissing, camera: "",
                                   text: "The \(name) folder is not there" + (d.notice.isEmpty ? "." : ": " + d.notice)))
            } else if d.total > 0, d.free < d.reserve / 2 {
                // Old footage is cleared to keep `reserve` free. Half of that left means the clearing is not keeping
                // up, or something else is filling the disk.
                out.append(Problem(key: "disk:" + key, kind: .diskFull, camera: "",
                                   text: "The disk of the \(name) is nearly full: \(gb(d.free)) free of \(gb(d.total))."))
            }
        }
        for c in f.cams {
            if !c.live {
                out.append(Problem(key: "offline:" + c.id, kind: .cameraOffline, camera: c.name,
                                   text: "\(c.name) is offline" + (c.status.isEmpty ? "." : ": " + c.status)))
                continue                // its recording has stopped too, which the line above already says
            }
            if c.expectsContinuous, f.rec.on, f.rec.available, f.now - max(c.recLastWrite, f.started) > quiet {
                out.append(Problem(key: "rec-stopped:" + c.id, kind: .recordingStopped, camera: c.name,
                                   text: "\(c.name) is not being recorded: its picture arrives, and nothing has been written for \(Int(f.now - max(c.recLastWrite, f.started))) seconds."))
            }
            if c.expectsContinuous, c.full, f.full.on, f.full.available, f.now - max(c.fullLastWrite, f.started) > quiet {
                out.append(Problem(key: "full-stopped:" + c.id, kind: .recordingStopped, camera: c.name,
                                   text: "\(c.name) is not being recorded in full quality" + (c.fullStatus.isEmpty || c.fullStatus == "Recording" ? "." : ": " + c.fullStatus)))
            }
        }
        return out
    }

    /// The answer for a monitor: `ok`, and what is wrong in words.
    public static func json(_ f: HealthFacts, problems: [Problem], version: String) -> [String: Any] {
        ["ok": problems.isEmpty, "problems": problems.map { $0.text }, "cameras": f.cams.count, "live": f.cams.filter { $0.live }.count,
         "uptime": Int(max(0, f.now - f.started)), "version": version]
    }

    /// The same as figures, in the form Prometheus reads.
    public static func metrics(_ f: HealthFacts, problems: [Problem], version: String) -> String {
        func label(_ s: String) -> String {
            var o = ""
            for ch in s { switch ch { case "\\": o += "\\\\"; case "\"": o += "\\\""; case "\n", "\r": o += " "; default: o.append(ch) } }
            return o
        }
        var out = ""
        func family(_ name: String, _ kind: String, _ help: String, _ rows: [(String, Double)]) {
            guard !rows.isEmpty else { return }
            out += "# HELP \(name) \(help)\n# TYPE \(name) \(kind)\n"
            for (labels, v) in rows { out += name + (labels.isEmpty ? "" : "{\(labels)}") + " " + (v == v.rounded() && abs(v) < 1e15 ? String(Int64(v)) : String(v)) + "\n" }
        }
        // the id as well as the name: two cameras may be called the same, and a series must be one camera's
        func cam(_ c: HealthFacts.Cam, _ more: String = "") -> String { "camera=\"\(label(c.name))\",id=\"\(label(c.id))\"" + (more.isEmpty ? "" : "," + more) }
        func age(_ t: Double) -> Double { t > 0 ? max(0, (f.now - t).rounded()) : -1 }
        family("camdwell_info", "gauge", "The version that is running.", [("version=\"\(label(version))\"", 1)])
        family("camdwell_uptime_seconds", "gauge", "Seconds since Camdwell started.", [("", max(0, f.now - f.started).rounded())])
        family("camdwell_problems", "gauge", "Things that are wrong now, by kind.",
               [Problem.Kind.cameraOffline, .recordingStopped, .diskFull, .shareMissing].map { k in ("kind=\"\(k.rawValue)\"", Double(problems.filter { $0.kind == k }.count)) })
        family("camdwell_camera_live", "gauge", "1 while the camera's picture is arriving.", f.cams.map { (cam($0), $0.live ? 1 : 0) })
        var pauses = [(String, Double)]()
        var ages = [(String, Double)](), dropped = [(String, Double)](), errors = [(String, Double)]()
        for c in f.cams {
            if f.rec.on { pauses.append((cam(c, "quality=\"wall\""), Double(c.recPauses))); ages.append((cam(c, "quality=\"wall\""), age(c.recLastWrite))); dropped.append((cam(c, "quality=\"wall\""), Double(c.recDropped))); errors.append((cam(c, "quality=\"wall\""), Double(c.recErrors))) }
            if f.full.on, c.full { pauses.append((cam(c, "quality=\"full\""), Double(c.fullPauses))); ages.append((cam(c, "quality=\"full\""), age(c.fullLastWrite))); dropped.append((cam(c, "quality=\"full\""), Double(c.fullDropped))); errors.append((cam(c, "quality=\"full\""), Double(c.fullErrors))) }
        }
        family("camdwell_recording_arrival_pauses_total", "counter", "Picture arrivals more than one second apart.", pauses)
        let fullCams = f.cams.filter { f.full.on && $0.full }
        family("camdwell_recording_source_jumps_total", "counter", "Full stream forward RTP jumps over one second.", fullCams.map { (cam($0), Double($0.sourceJumps)) })
        family("camdwell_recording_hevc_breaks_total", "counter", "Full HEVC interruptions requiring an independent picture.", fullCams.map { (cam($0), Double($0.hevcBreaks)) })
        family("camdwell_recording_short_files_total", "counter", "Full recordings shorter than one second.", fullCams.map { (cam($0), Double($0.shortFiles)) })
        family("camdwell_recording_last_write_age_seconds", "gauge", "Seconds since a picture last reached the recording; -1 if none has since the start.", ages)
        family("camdwell_recording_dropped_frames_total", "counter", "Pictures not kept because the disk was too slow.", dropped)
        family("camdwell_recording_write_errors_total", "counter", "Writes the disk refused.", errors)
        let disks = [("wall", f.rec), ("full", f.full)].filter { $0.1.on }
        family("camdwell_recording_folder_available", "gauge", "1 while the recording folder can be written to.", disks.map { ("quality=\"\($0.0)\"", $0.1.available ? 1 : 0) })
        family("camdwell_recording_disk_free_bytes", "gauge", "Free space on the recording's disk.", disks.filter { $0.1.available }.map { ("quality=\"\($0.0)\"", Double($0.1.free)) })
        family("camdwell_recording_disk_size_bytes", "gauge", "Size of the recording's disk.", disks.filter { $0.1.available }.map { ("quality=\"\($0.0)\"", Double($0.1.total)) })
        if let g = f.recognition {
            family("camdwell_recognition_pictures_total", "counter", "Pictures the built-in detector has looked at.", [("", Double(g.looked))])
            family("camdwell_recognition_dropped_total", "counter", "Pictures the built-in detector passed over because it was busy.", [("", Double(g.dropped))])
            family("camdwell_recognition_events_total", "counter", "Events the built-in detector has made, by label.",
                   g.events.sorted { $0.key < $1.key }.map { ("label=\"\(label($0.key))\"", Double($0.value)) })
            family("camdwell_recognition_still_total", "counter", "Things the built-in detector found and held back because they were still where they were.", [("", Double(g.still))])
            family("camdwell_recognition_milliseconds_average", "gauge", "Average time the built-in detector takes over one picture.", [("", (g.average * 10).rounded() / 10)])
        }
        return out
    }
}

/// Which problems have lasted long enough to be told, and which of those have ended since.
public final class AlertDesk {
    private let lock = NSLock()
    private var seen = [String: (since: Double, told: Bool, problem: Problem)]()
    private(set) var history = [[String: Any]]()
    public init() {}
    /// A desk that begins knowing what had been told before a restart, so that the end of those faults is told too.
    public init(told: [Problem], at now: Double) { for p in told { seen[p.key] = (since: now, told: true, problem: p) } }

    /// One look at what is wrong now. Returns what has become news: faults that have outlasted their grace, and
    /// told faults that are over.
    /// `hurry` divides the waiting (tests only: nobody wants to wait three minutes for a camera to count as offline).
    /// `clearing: false` is for the first minutes after a start, when cameras are still connecting and nothing can be
    /// said to be over yet.
    public func step(_ problems: [Problem], at now: Double, hurry: Double = 1, clearing: Bool = true) -> (raised: [Problem], cleared: [Problem]) {
        lock.lock(); defer { lock.unlock() }
        var raised = [Problem](), cleared = [Problem]()
        let keys = Set(problems.map { $0.key })
        for (k, e) in seen where !keys.contains(k) && (clearing || !e.told) {
            if e.told { cleared.append(e.problem) }
            seen[k] = nil
        }
        for p in problems {
            var e = seen[p.key] ?? (since: now, told: false, problem: p)
            e.problem = p                                   // the words may have changed (seconds, free space)
            if !e.told, now - e.since >= p.grace / max(hurry, 1) { e.told = true; raised.append(p) }
            seen[p.key] = e
        }
        for p in raised { note(p, "raised", at: now) }
        for p in cleared { note(p, "cleared", at: now) }
        return (raised.sorted { $0.key < $1.key }, cleared.sorted { $0.key < $1.key })
    }

    /// The faults that have been told and are still there.
    public var current: [Problem] {
        lock.lock(); defer { lock.unlock() }
        return seen.values.filter { $0.told }.map { $0.problem }.sorted { $0.key < $1.key }
    }

    private func note(_ p: Problem, _ what: String, at t: Double) {
        var o = p.json; o["what"] = what; o["at"] = t
        history.append(o)
        if history.count > 200 { history.removeFirst(history.count - 200) }
    }
    public func said(_ text: String, at t: Double) {
        lock.lock(); defer { lock.unlock() }
        history.append(["kind": "note", "camera": "", "text": text, "what": "note", "at": t])
        if history.count > 200 { history.removeFirst(history.count - 200) }
    }
    public var recent: [[String: Any]] { lock.lock(); defer { lock.unlock() }; return Array(history.suffix(100).reversed()) }
}

